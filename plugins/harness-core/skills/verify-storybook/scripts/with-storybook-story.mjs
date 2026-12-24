import { readFile } from "node:fs/promises";
import { join, resolve } from "node:path";
import { errorMessage } from "./error-message.mjs";
import { FailureKinds } from "./failure-kinds.mjs";
import { resolveStory } from "./resolve-story.mjs";
import { Result } from "./result.mjs";
import { withStaticFiles } from "./with-static-files.mjs";

/**
 * 静的 Storybook の `index.json` から story を選び、ディレクトリを配信している間に `inspect` を走らせる。
 *
 * @param source `directory`（静的 Storybook のディレクトリ）と `selector`（`{ id }` か `{ title, name }`）
 * @param inspect `{ origin, story }` を受け取り結果を返す処理
 * @returns `inspect` の成功の値に選んだ story の ID（`story`）を足したもの。`index.json` が読めない（ディレクトリが
 *          無い場合も）・オブジェクトの `entries` を持たなければ `index-unreadable`、story を選べなければ `resolveStory` の失敗。
 *          `inspect` の失敗と、配信と `inspect` が投げた例外（`runtime-error`）には `story` を足す
 */
export async function withStorybookStory({ directory, selector }, inspect) {
  const root = resolve(directory);
  const indexPath = join(root, "index.json");
  const index = await readFile(indexPath, "utf8")
    .then(JSON.parse)
    .then(Result.ok, (error) => Result.err({
      kind: FailureKinds.IndexUnreadable,
      message: `${indexPath} を読めません: ${errorMessage(error)}`,
    }));
  if (!Result.isOk(index)) {
    return index;
  }
  const entries = index.value?.entries;
  const hasEntries = typeof entries === "object" && entries !== null && !Array.isArray(entries);
  if (!hasEntries) {
    return Result.err({ kind: FailureKinds.IndexUnreadable, message: `${indexPath} に entries がありません` });
  }

  const story = resolveStory(index.value, selector);
  if (!Result.isOk(story)) {
    return story;
  }

  const result = await withStaticFiles(root, (origin) => inspect({ origin, story: story.value }))
    .catch((error) => Result.err({ kind: FailureKinds.RuntimeError, message: errorMessage(error) }));
  if (!Result.isOk(result)) {
    return Result.err({ ...result.error, story: story.value.id });
  }
  return Result.ok({ story: story.value.id, ...result.value });
}

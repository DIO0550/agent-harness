import { FailureKinds } from "./failure-kinds.mjs";
import { Result } from "./result.mjs";

/**
 * Storybook の index から、完全一致する story を 1 つ選ぶ。docs は選ばない。
 *
 * @param index 静的 Storybook の `index.json` の中身。オブジェクトの `entries` を持つもの
 * @param selector `{ id }` または `{ title, name }`
 * @returns 選んだ story。当たらなければ `not-found`、2 つ以上に当たれば候補の `ids` を持つ `ambiguous` の失敗
 */
export function resolveStory(index, selector) {
  const stories = Object.values(index.entries).filter((entry) => entry?.type === "story");
  const matches = "id" in selector
    ? stories.filter(({ id }) => id === selector.id)
    : stories.filter(({ title, name }) => title === selector.title && name === selector.name);
  if (matches.length === 0) {
    return Result.err({ kind: FailureKinds.NotFound, selector });
  }
  if (matches.length > 1) {
    return Result.err({ kind: FailureKinds.Ambiguous, selector, ids: matches.map(({ id }) => id) });
  }
  return Result.ok(matches[0]);
}

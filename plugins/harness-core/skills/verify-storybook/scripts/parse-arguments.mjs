import { invalidInput } from "./invalid-input.mjs";
import { Result } from "./result.mjs";

const AllowedFlags = ["--story", "--title", "--name", "--steps", "--storybook-dir", "--out"];

/**
 * CLI の引数を、選ぶ story と入出力の場所へ読む。
 *
 * @param args `node verify-storybook.mjs` に続く引数
 * @returns `{ selector, storybookDir, steps, out }`（`steps` と `out` は省略されたら `undefined`）。知らないフラグ・
 *          値の無いフラグ・同じフラグの重複・`--storybook-dir` の欠け・`--story` と `--title` / `--name` の両方か
 *          どちらでもない指定は `invalid-input` の失敗
 */
export function parseArguments(args) {
  const optionPairs = () => {
    const options = new Map();
    for (let index = 0; index < args.length; index += 2) {
      const flag = args[index];
      const value = args[index + 1];
      const hasOptionValue = typeof value === "string" && value.trim().length > 0 && !value.startsWith("--");
      const isValidOption = AllowedFlags.includes(flag) && !options.has(flag) && hasOptionValue;
      if (!isValidOption) {
        return invalidInput(`不正な引数: ${flag}`);
      }
      options.set(flag, value);
    }
    return Result.ok(options);
  };
  const parsed = optionPairs();
  if (!Result.isOk(parsed)) {
    return parsed;
  }
  const options = parsed.value;
  const storybookDir = options.get("--storybook-dir");
  if (!storybookDir) {
    return invalidInput("--storybook-dir に静的 Storybook のディレクトリを指定してください");
  }
  const id = options.get("--story");
  const title = options.get("--title");
  const name = options.get("--name");
  const hasValidStorySelector = id ? !title && !name : Boolean(title) && Boolean(name);
  if (!hasValidStorySelector) {
    return invalidInput("--story または --title と --name を指定してください");
  }
  return Result.ok({
    selector: id ? { id } : { title, name },
    storybookDir,
    steps: options.get("--steps"),
    out: options.get("--out"),
  });
}

import { mkdir, mkdtemp, open, readFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { errorMessage } from "./error-message.mjs";
import { FailureKinds } from "./failure-kinds.mjs";
import { invalidInput } from "./invalid-input.mjs";
import { parseArguments } from "./parse-arguments.mjs";
import { parseSteps } from "./parse-steps.mjs";
import { Result } from "./result.mjs";
import { verifyStory } from "./verify-story.mjs";

const Usage = "node verify-storybook.mjs --storybook-dir DIR (--story ID | --title TITLE --name NAME) [--steps FILE] [--out DIR]";

/**
 * CLI の入口。静的 Storybook の story を専用の Chrome で開いて手順を走らせ、`<out>/report.json` と撮影した PNG を残す。
 *
 * @param args `node verify-storybook.mjs` に続く引数
 * @returns 終了コード。`--help` だけなら使い方を標準出力に出して 0、引数の誤りは報告を書かず使い方を標準エラーに
 *          出して 1。それ以外は報告を書き、全手順が期待どおりなら 0、そうでなければ 1
 * @throws `<out>/report.json` が既にある・作れないとき
 */
export async function verifyStorybook(args) {
  const requestsHelp = args.length === 1 && args[0] === "--help";
  if (requestsHelp) {
    console.log(Usage);
    return 0;
  }

  const parsed = parseArguments(args);
  if (!Result.isOk(parsed)) {
    console.error(`${parsed.error.message}\n${Usage}`);
    return 1;
  }
  const config = parsed.value;
  const readSteps = async () => {
    if (!config.steps) {
      return parseSteps([]);
    }
    return readFile(config.steps, "utf8")
      .then((contents) => parseSteps(JSON.parse(contents)))
      .catch((error) => invalidInput(`操作ファイルを読めません: ${errorMessage(error)}`));
  };

  const out = config.out ? resolve(config.out) : await mkdtemp(join(tmpdir(), "verify-storybook-proof-"));
  await mkdir(out, { recursive: true });
  const reportPath = join(out, "report.json");
  const reportFile = await open(reportPath, "wx");

  try {
    const steps = await readSteps();
    const result = Result.isOk(steps)
      ? await verifyStory(config, steps.value, out)
        .catch((error) => Result.err({ kind: FailureKinds.RuntimeError, message: errorMessage(error) }))
      : steps;

    const report = Result.isOk(result)
      ? { status: "passed", ...result.value, reportPath }
      : { status: "failed", selector: config.selector, ...result.error, reportPath };
    const json = JSON.stringify(report, null, 2);
    await reportFile.writeFile(`${json}\n`);
    console.log(json);
    return Result.isOk(result) ? 0 : 1;
  } finally {
    await reportFile.close();
  }
}

process.exitCode = await verifyStorybook(process.argv.slice(2)).catch((error) => {
  console.error(errorMessage(error));
  return 1;
});

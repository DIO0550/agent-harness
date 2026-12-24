import { hasCoordinates } from "./has-coordinates.mjs";
import { invalidInput } from "./invalid-input.mjs";
import { Keys } from "./keys.mjs";
import { Result } from "./result.mjs";

const CaptureName = /^[a-z0-9][a-z0-9_-]*$/i;

/**
 * 操作ファイルの中身を、走らせる手順の並びへ読む。
 *
 * @param steps 操作ファイルを JSON として読んだ値
 * @returns 手順の並び。`capture` が 1 つも無ければ、最後に `final` の撮影を足したもの。配列でない・未対応の操作か
 *          欠けた引数の手順がある・撮影名が重なるときは `invalid-input` の失敗
 */
export function parseSteps(steps) {
  const nonempty = (value) => typeof value === "string" && value.trim().length > 0;
  const StepValidators = {
    click: (step) => nonempty(step.selector),
    "double-click": (step) => nonempty(step.selector),
    fill: (step) => nonempty(step.selector) && typeof step.value === "string",
    press: (step) => typeof step.key === "string" && Object.hasOwn(Keys, step.key),
    "pointer-down": (step) => hasCoordinates(step) || nonempty(step.selector),
    "pointer-move": (step) => hasCoordinates(step) || (Number.isFinite(step.dx) && Number.isFinite(step.dy)),
    "pointer-up": (step) => hasCoordinates(step) || (!("x" in step) && !("y" in step)),
    "expect-visible": (step) => nonempty(step.selector) && nonempty(step.description),
    "expect-text": (step) => nonempty(step.selector) && typeof step.expected === "string" && nonempty(step.description),
    capture: (step) => nonempty(step.name) && CaptureName.test(step.name) && nonempty(step.description),
  };
  if (!Array.isArray(steps)) {
    return invalidInput("操作ファイルは手順の JSON 配列にしてください");
  }
  const captures = new Set();
  for (const [index, step] of steps.entries()) {
    const isValidStep = typeof step?.kind === "string"
      && Object.hasOwn(StepValidators, step.kind) && StepValidators[step.kind](step);
    if (!isValidStep) {
      return invalidInput(`手順 ${index + 1} に未対応の操作か不正な引数があります`);
    }
    if (step.kind !== "capture") {
      continue;
    }
    if (captures.has(step.name)) {
      return invalidInput(`撮影名が重複しています: ${step.name}`);
    }
    captures.add(step.name);
  }
  if (captures.size > 0) {
    return Result.ok(steps);
  }
  return Result.ok([...steps, { kind: "capture", name: "final", description: "全手順を終えた画面" }]);
}

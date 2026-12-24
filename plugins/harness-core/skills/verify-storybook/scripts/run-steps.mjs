import { FailureKinds } from "./failure-kinds.mjs";
import { Result } from "./result.mjs";

/**
 * 手順を順に走らせ、期待の観測と途中の撮影を記録する。失敗した手順の後は走らせない。
 *
 * @param steps 走らせる手順
 * @param driver `perform(step)`・`observe(step, expected)`・`capture(name)` を持つ操作先
 * @returns 撮影と確認の記録。期待と違った・操作や撮影ができなかったときは、何番目の手順か・期待・観測値と、
 *          それまでの記録を持つ `step-failed` の失敗
 */
export async function runSteps(steps, driver) {
  const screenshots = [];
  const checks = [];
  for (const [index, step] of steps.entries()) {
    const description = step.description ?? step.kind;
    const failure = (expected, observed) => Result.err({
      kind: FailureKinds.StepFailed, step: index + 1, description, expected, observed, screenshots, checks,
    });
    if (step.kind === "capture") {
      const capture = await driver.capture(step.name);
      if (!Result.isOk(capture)) {
        return failure("PNG を保存できる", capture.error);
      }
      screenshots.push({ path: capture.value, description });
      continue;
    }
    const isExpectation = step.kind === "expect-text" || step.kind === "expect-visible";
    if (isExpectation) {
      const expected = step.kind === "expect-visible" ? true : step.expected;
      const observation = await driver.observe(step, expected);
      if (!Result.isOk(observation)) {
        return failure(expected, observation.error);
      }
      if (observation.value !== expected) {
        return failure(expected, observation.value);
      }
      checks.push({ step: index + 1, description, expected, observed: observation.value });
      continue;
    }
    const performed = await driver.perform(step);
    if (!Result.isOk(performed)) {
      return failure("操作が成功する", performed.error);
    }
  }
  return Result.ok({ screenshots, checks });
}

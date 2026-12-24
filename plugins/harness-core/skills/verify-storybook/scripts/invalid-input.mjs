import { FailureKinds } from "./failure-kinds.mjs";
import { Result } from "./result.mjs";

/**
 * 引数か操作ファイルの誤りを表す失敗を作る。
 *
 * @param message 何が誤っているか
 * @returns `kind` が `invalid-input` の失敗
 */
export function invalidInput(message) {
  return Result.err({ kind: FailureKinds.InvalidInput, message });
}

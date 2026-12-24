/**
 * ページの外の変数を参照しない関数をページの中で走らせ、戻り値を読む。
 *
 * @param cdp `openCdp` の接続
 * @param probe ページの中で走らせる関数（`toString` で送るので、外の変数・import を参照しない）
 * @param args `probe` へ渡す JSON の引数
 * @returns `probe` の戻り値（Promise なら解決した値）
 * @throws ページの中で例外が出たとき
 */
export async function evaluateInPage(cdp, probe, args = []) {
  const { result, exceptionDetails } = await cdp.send("Runtime.evaluate", {
    expression: `(${probe.toString()})(...${JSON.stringify(args)})`,
    returnByValue: true,
    awaitPromise: true,
  });
  if (exceptionDetails) {
    throw new Error(`${probe.name}: ${exceptionDetails.exception?.description ?? exceptionDetails.text}`);
  }
  return result.value;
}

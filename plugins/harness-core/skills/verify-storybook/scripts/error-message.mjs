/**
 * 投げられた値を、報告に載せる 1 つの文にする。
 *
 * @param error 投げられた値
 * @returns `Error` ならその `message`、それ以外は文字列にしたもの
 */
export function errorMessage(error) {
  return error instanceof Error ? error.message : String(error);
}

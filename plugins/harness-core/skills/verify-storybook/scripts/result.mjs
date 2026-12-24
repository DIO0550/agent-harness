/** 成功の値か失敗の理由のどちらかを持つ結果の作り方（`ok` / `err`）と見分け方（`isOk`）。 */
export const Result = {
  ok: (value) => ({ ok: true, value }),
  err: (error) => ({ ok: false, error }),
  isOk: (result) => result.ok === true,
};

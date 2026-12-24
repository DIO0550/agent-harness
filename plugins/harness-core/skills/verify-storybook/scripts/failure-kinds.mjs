/**
 * `report.json` の `kind`（止まった理由）の語彙。読み方は SKILL.md「結果の読み方」の表。
 *
 * ページの中で走らせる関数はこれを参照できないので別の綴りを返し、ページの外の関数がここへ直す。
 */
export const FailureKinds = {
  InvalidInput: "invalid-input",
  IndexUnreadable: "index-unreadable",
  NotFound: "not-found",
  Ambiguous: "ambiguous",
  WebsocketUnavailable: "websocket-unavailable",
  ChromeNotFound: "chrome-not-found",
  BrowserStart: "browser-start",
  RenderError: "render-error",
  RenderTimeout: "render-timeout",
  StepFailed: "step-failed",
  RuntimeError: "runtime-error",
};

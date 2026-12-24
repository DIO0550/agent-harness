import { CdpTimeoutMs } from "./cdp-timeout-ms.mjs";
import { FailureKinds } from "./failure-kinds.mjs";
import { openCdp } from "./open-cdp.mjs";
import { Result } from "./result.mjs";

/**
 * 起動した Chrome に新しいタブを開いて前面へ出し、その CDP 接続を渡す。終わったら接続を閉じる。
 *
 * @param debuggerOrigin `withChrome` が渡した CDP の origin
 * @param useTab タブの CDP 接続を受け取る処理
 * @returns `useTab` の戻り値。起動した Chrome とは別の接続先が返ったときは `browser-start` の失敗
 * @throws タブを開けない・接続できないとき
 */
export async function withChromeTab(debuggerOrigin, useTab) {
  const requestJson = async (url, options) => {
    const response = await fetch(url, options);
    if (!response.ok) {
      throw new Error(`${options?.method ?? "GET"} ${url} failed: ${response.status}`);
    }
    return response.json();
  };

  const target = await requestJson(`${debuggerOrigin}/json/new?about:blank`, {
    method: "PUT", signal: AbortSignal.timeout(CdpTimeoutMs),
  });

  const webSocket = new URL(target.webSocketDebuggerUrl);
  const debuggerPort = new URL(debuggerOrigin).port;
  const isOwnDebugEndpoint = webSocket.protocol === "ws:"
    && webSocket.hostname === "127.0.0.1" && webSocket.port === debuggerPort;
  if (!isOwnDebugEndpoint) {
    return Result.err({ kind: FailureKinds.BrowserStart, message: "起動した Chrome とは異なる接続先が返りました" });
  }

  const cdp = await openCdp(webSocket);
  try {
    await cdp.send("Page.bringToFront");
    return await useTab(cdp);
  } finally {
    cdp.close();
  }
}

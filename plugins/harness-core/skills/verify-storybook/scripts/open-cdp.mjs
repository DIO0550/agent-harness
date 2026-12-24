import { CdpTimeoutMs } from "./cdp-timeout-ms.mjs";

/**
 * タブの CDP 接続を開き、各コマンドの応答をそのコマンドへ対応づける。
 *
 * @param wsUrl タブの `webSocketDebuggerUrl`
 * @returns `send(method, params)`（応答の `result` で解決し、CDP のエラー・時間切れ・切断で拒否する）と `close()`
 * @throws 接続が時間内に開かない・開けないとき
 */
export async function openCdp(wsUrl) {
  const socket = new WebSocket(wsUrl);
  await new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      socket.close();
      reject(new Error("CDP 接続が時間内に開きませんでした"));
    }, CdpTimeoutMs);
    socket.addEventListener("open", () => {
      clearTimeout(timer);
      resolve();
    }, { once: true });
    socket.addEventListener("error", () => {
      clearTimeout(timer);
      reject(new Error("CDP に接続できませんでした"));
    }, { once: true });
  });

  let id = 0;
  const pending = new Map();
  socket.addEventListener("close", () => {
    for (const { method, timer, reject } of pending.values()) {
      clearTimeout(timer);
      reject(new Error(`CDP 接続が閉じました (${method})`));
    }
    pending.clear();
  });
  socket.addEventListener("message", ({ data }) => {
    const message = JSON.parse(data.toString());
    const callbacks = pending.get(message.id);
    if (!callbacks) {
      return;
    }
    pending.delete(message.id);
    clearTimeout(callbacks.timer);
    if (message.error) {
      callbacks.reject(new Error(message.error.message));
      return;
    }
    callbacks.resolve(message.result ?? {});
  });
  const send = (method, params = {}) => new Promise((resolve, reject) => {
    if (socket.readyState !== WebSocket.OPEN) {
      reject(new Error(`CDP 接続が開いていません (${method})`));
      return;
    }
    id += 1;
    const messageId = id;
    const timer = setTimeout(() => {
      pending.delete(messageId);
      reject(new Error(`CDP コマンドが時間切れになりました (${method})`));
    }, CdpTimeoutMs);
    pending.set(messageId, { method, timer, resolve, reject });
    socket.send(JSON.stringify({ id: messageId, method, params }));
  });
  return { send, close: () => socket.close() };
}

import { spawn, spawnSync } from "node:child_process";
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { CdpTimeoutMs } from "./cdp-timeout-ms.mjs";
import { errorMessage } from "./error-message.mjs";
import { FailureKinds } from "./failure-kinds.mjs";
import { Result } from "./result.mjs";

/**
 * 専用のプロファイルで headless の Chrome / Chromium を起動し、CDP の origin を渡す。終わったら Chrome を止めて
 * プロファイルを消す。Chrome は `CHROME_BIN`・`google-chrome`・`google-chrome-stable`・`chromium`・`chromium-browser` の順に
 * `--version` が通るものを使う。`--no-sandbox` を足さないことは SKILL.md「前提」。
 *
 * @param verify CDP の origin（`http://127.0.0.1:<port>`）を受け取る処理
 * @returns `verify` の戻り値。node に `WebSocket` が無ければ Chrome を探す前に `websocket-unavailable`、Chrome が
 *          見つからなければ `chrome-not-found`、CDP のポートが開かなければ Chrome の標準エラーの末尾（`stderr`）を持つ
 *          `browser-start` の失敗
 */
export async function withChrome(verify) {
  if (typeof WebSocket === "undefined") {
    return Result.err({
      kind: FailureKinds.WebsocketUnavailable,
      message: "この node には WebSocket がありません。Node 22 以降で走らせてください",
    });
  }
  const findChrome = () => {
    const candidates = [process.env.CHROME_BIN, "google-chrome", "google-chrome-stable", "chromium", "chromium-browser"]
      .filter(Boolean);
    return candidates.find((candidate) => spawnSync(candidate, ["--version"], { stdio: "ignore" }).status === 0);
  };
  const waitForDebugOrigin = async (profile, browserExited) => {
    const deadline = Date.now() + CdpTimeoutMs;
    while (!browserExited() && Date.now() < deadline) {
      const portText = await readFile(join(profile, "DevToolsActivePort"), "utf8").catch((error) => {
        if (error.code === "ENOENT") {
          return "";
        }
        return Promise.reject(error);
      });
      const port = Number(portText.match(/^(\d+)\r?\n/)?.[1]);
      const isValidPort = Number.isInteger(port) && port > 0 && port <= 65535;
      if (isValidPort) {
        return Result.ok(`http://127.0.0.1:${port}`);
      }
      await sleep(50);
    }
    return Result.err({ kind: FailureKinds.BrowserStart, message: "Chrome の CDP ポートが開きませんでした" });
  };
  const binary = findChrome();
  if (!binary) {
    return Result.err({
      kind: FailureKinds.ChromeNotFound,
      message: "Chrome / Chromium が見つかりません。入れるか CHROME_BIN で指定してください",
    });
  }
  const profile = await mkdtemp(join(tmpdir(), "verify-storybook-chrome-"));
  try {
    const chrome = spawn(binary, [
      "--headless=new", "--disable-gpu", "--disable-background-networking", "--disable-component-update",
      "--remote-debugging-port=0",
      `--user-data-dir=${profile}`, "about:blank",
    ], { stdio: ["ignore", "ignore", "pipe"] });
    let stderr = "";
    chrome.stderr.setEncoding("utf8").on("data", (chunk) => {
      stderr = (stderr + chunk).slice(-2000);
    });
    let ended = false;
    const stopped = new Promise((resolve) => {
      chrome.once("exit", () => {
        ended = true;
        resolve();
      });
      chrome.once("error", (error) => {
        ended = true;
        stderr = errorMessage(error);
        resolve();
      });
    });

    try {
      const debuggerOrigin = await waitForDebugOrigin(profile, () => ended);
      if (!Result.isOk(debuggerOrigin)) {
        return Result.err({ ...debuggerOrigin.error, stderr: stderr.trim() });
      }
      return await verify(debuggerOrigin.value);
    } finally {
      if (!ended) {
        chrome.kill("SIGTERM");
        const force = setTimeout(() => chrome.kill("SIGKILL"), 2000);
        await stopped;
        clearTimeout(force);
      }
    }
  } finally {
    await rm(profile, { recursive: true, force: true, maxRetries: 3, retryDelay: 100 });
  }
}

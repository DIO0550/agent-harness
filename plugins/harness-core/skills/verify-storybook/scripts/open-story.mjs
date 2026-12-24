import { setTimeout as sleep } from "node:timers/promises";
import { evaluateInPage } from "./evaluate-in-page.mjs";
import { FailureKinds } from "./failure-kinds.mjs";
import { Result } from "./result.mjs";

const Viewport = { width: 1280, height: 720 };
const RenderTimeoutMs = 10_000;

/**
 * タブのビューポートを 1280×720 にし、story の `iframe.html` を開いて描画が終わるまで待つ。
 *
 * @param cdp タブの CDP 接続
 * @param story `resolveStory` が選んだ story
 * @param origin 静的 Storybook を配信している origin
 * @returns 描画が終われば成功。Storybook が描画エラーを出した・ページを開けなかったときは `render-error`、
 *          10 秒以内に描画が終わらなければ `render-timeout` の失敗
 */
export async function openStory(cdp, story, origin) {
  function renderState(id) {
    const body = document.body;
    const showsRenderError = body?.classList.contains("sb-show-errordisplay")
      || body?.classList.contains("sb-show-nopreview");
    if (showsRenderError) {
      return { kind: "error-display", message: document.querySelector("#error-message")?.textContent?.trim() || document.title };
    }
    const render = globalThis.__STORYBOOK_PREVIEW__?.currentRender;
    const root = document.querySelector("#storybook-root");
    // Storybook は sb-show-main を描画前にも付けるため、選択した story の完了まで待つ。
    const isSelectedStoryReady = body?.classList.contains("sb-show-main") && root && !root.hidden
      && render?.id === id && render.phase === "finished";
    if (isSelectedStoryReady) {
      return { kind: "ready" };
    }
    return { kind: "pending" };
  }
  const waitForStory = async () => {
    const deadline = Date.now() + RenderTimeoutMs;
    while (Date.now() < deadline) {
      const state = await evaluateInPage(cdp, renderState, [story.id]);
      if (state.kind === "error-display") {
        return Result.err({ kind: FailureKinds.RenderError, message: state.message });
      }
      if (state.kind === "ready") {
        return Result.ok(undefined);
      }
      await sleep(50);
    }
    return Result.err({
      kind: FailureKinds.RenderTimeout,
      message: `${RenderTimeoutMs} ms 以内に ${story.id} が描画されませんでした`,
    });
  };
  await cdp.send("Emulation.setDeviceMetricsOverride", { ...Viewport, deviceScaleFactor: 1, mobile: false });
  const iframe = new URL("/iframe.html", origin);
  iframe.search = new URLSearchParams({ id: story.id, viewMode: "story" });
  const navigation = await cdp.send("Page.navigate", { url: iframe.href });
  if (navigation.errorText) {
    return Result.err({ kind: FailureKinds.RenderError, message: navigation.errorText });
  }
  return waitForStory();
}

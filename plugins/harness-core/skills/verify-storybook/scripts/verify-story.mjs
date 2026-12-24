import { createBrowserDriver } from "./create-browser-driver.mjs";
import { openStory } from "./open-story.mjs";
import { Result } from "./result.mjs";
import { runSteps } from "./run-steps.mjs";
import { withChrome } from "./with-chrome.mjs";
import { withChromeTab } from "./with-chrome-tab.mjs";
import { withStorybookStory } from "./with-storybook-story.mjs";

/**
 * 選んだ story を専用の Chrome で開き、手順を走らせる。
 *
 * @param config `parseArguments` が読んだ `selector` と `storybookDir`
 * @param steps `parseSteps` が読んだ手順
 * @param out 撮影した PNG を置くディレクトリ
 * @returns 選んだ story の ID と撮影・確認の記録。失敗は `withStorybookStory`・`withChrome`・`withChromeTab`・`openStory`・
 *          `runSteps` のどれかが返したものか、選んだ後に投げられた例外の `runtime-error`（選んだ後なら `story` 付き）
 */
export function verifyStory(config, steps, out) {
  return withStorybookStory({ directory: config.storybookDir, selector: config.selector }, ({ origin, story }) =>
    withChrome((debuggerOrigin) => withChromeTab(debuggerOrigin, async (cdp) => {
      const opened = await openStory(cdp, story, origin);
      if (!Result.isOk(opened)) {
        return opened;
      }
      return runSteps(steps, createBrowserDriver(cdp, out));
    })),
  );
}

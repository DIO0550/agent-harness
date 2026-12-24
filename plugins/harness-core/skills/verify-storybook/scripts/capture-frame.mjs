import { writeFile } from "node:fs/promises";
import { evaluateInPage } from "./evaluate-in-page.mjs";

/**
 * 描画が進むのを 2 フレーム待ち、ビューポートを PNG に保存する。
 *
 * @param cdp `openCdp` の接続
 * @param path 保存先（既にあれば上書きせず失敗する）
 * @returns 保存先
 * @throws 保存先に既にファイルがある・書けないとき
 */
export async function captureFrame(cdp, path) {
  await evaluateInPage(cdp, () => new Promise((resolve) => {
    requestAnimationFrame(() => requestAnimationFrame(() => resolve(true)));
  }));
  const { data } = await cdp.send("Page.captureScreenshot", { format: "png", captureBeyondViewport: false });
  await writeFile(path, Buffer.from(data, "base64"), { flag: "wx" });
  return path;
}

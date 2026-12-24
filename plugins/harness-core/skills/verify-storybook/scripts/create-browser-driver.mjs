import { join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { captureFrame } from "./capture-frame.mjs";
import { errorMessage } from "./error-message.mjs";
import { evaluateInPage } from "./evaluate-in-page.mjs";
import { hasCoordinates } from "./has-coordinates.mjs";
import { Keys } from "./keys.mjs";
import { Result } from "./result.mjs";

const ObservationTimeoutMs = 5_000;

/**
 * 開いたタブを、`runSteps` が手順を走らせる操作先にする。
 *
 * @param cdp story を開いたタブの CDP 接続
 * @param out 撮影した PNG を置くディレクトリ
 * @returns `perform(step)`（操作）・`observe(step)`（`expect-*` の観測値を期待に合うまで 5 秒待って読む）・
 *          `capture(name)`（`<out>/<name>.png` に撮る）。どれも失敗は理由の文を持つ失敗で返す
 */
export function createBrowserDriver(cdp, out) {
  async function inspectElement(selector, action, pressedAt = null) {
    const matches = document.querySelectorAll(selector);
    if (matches.length > 1) {
      return { kind: "multiple", count: matches.length };
    }
    const element = matches[0];
    if (!element?.checkVisibility({ opacityProperty: true, visibilityProperty: true })) {
      return { kind: "hidden" };
    }
    const shouldScrollIntoView = action === "point" || action === "fill";
    if (shouldScrollIntoView) {
      element.scrollIntoView({ block: "nearest", inline: "nearest" });
    }
    if (action === "fill") {
      const isTextInput = element instanceof HTMLInputElement || element instanceof HTMLTextAreaElement;
      const isEditable = isTextInput && !element.matches(":disabled") && !element.readOnly;
      if (!isEditable) {
        return { kind: "not-editable" };
      }
      element.focus();
      element.select();
      // focus のハンドラーがマイクロタスクで入力先を変えることがある。
      await new Promise((resolve) => requestAnimationFrame(resolve));
      if (document.activeElement !== element) {
        return { kind: "not-focused" };
      }
      return { kind: "visible" };
    }
    if (action === "observe") {
      // 要素自身の矩形ではなく、スクロール枠やビューポートでクリップされた後の矩形を使う。
      const hasVisibleArea = await new Promise((resolve) => {
        const observer = new IntersectionObserver(([entry]) => {
          observer.disconnect();
          const { width, height } = entry.intersectionRect;
          resolve(width > 0 && height > 0);
        });
        observer.observe(element);
      });
      if (!hasVisibleArea) {
        return { kind: "outside-visible-area" };
      }
      return { kind: "visible", text: (element.innerText ?? element.textContent ?? "").trim() };
    }
    const rect = element.getBoundingClientRect();
    const left = Math.max(rect.left, 0);
    const top = Math.max(rect.top, 0);
    const right = Math.min(rect.right, window.innerWidth);
    const bottom = Math.min(rect.bottom, window.innerHeight);
    const intersectsViewport = left < right && top < bottom;
    const x = pressedAt?.x ?? (left + right) / 2;
    const y = pressedAt?.y ?? (top + bottom) / 2;
    const isDisabled = element.matches(":disabled") || element.closest('[aria-disabled="true"]') !== null;
    if (isDisabled) {
      return { kind: "disabled" };
    }
    const hitsElement = intersectsViewport && element.contains(document.elementFromPoint(x, y));
    if (!hitsElement) {
      return { kind: "not-hittable" };
    }
    return { kind: "visible", x, y };
  }

  let pointer = { x: 0, y: 0, pressed: false };

  const elementState = (selector, action, pressedAt = null) =>
    evaluateInPage(cdp, inspectElement, [selector, action, pressedAt]);
  const dispatch = async (type, point, { button, pressed, clickCount = 1 }) => {
    await cdp.send("Input.dispatchMouseEvent", {
      type, x: point.x, y: point.y, button, buttons: pressed ? 1 : 0, clickCount,
    });
    pointer = { x: point.x, y: point.y, pressed };
  };
  const press = async (key) => {
    await cdp.send("Input.dispatchKeyEvent", { type: "keyDown", ...Keys[key] });
    await cdp.send("Input.dispatchKeyEvent", { type: "keyUp", ...Keys[key] });
  };
  const selectorPoint = async (selector, pressedAt = null) => {
    const action = pressedAt ? "press-point" : "point";
    const element = await elementState(selector, action, pressedAt);
    if (element.kind !== "visible") {
      return Result.err(`要素を一意に操作できません: ${selector} (${element.kind})`);
    }
    return Result.ok(element);
  };
  const pointFor = async (step) => {
    const usesSelector = step.selector && ["click", "double-click", "pointer-down"].includes(step.kind);
    if (usesSelector) {
      return selectorPoint(step.selector);
    }
    if (hasCoordinates(step)) {
      return Result.ok({ x: step.x, y: step.y });
    }
    return Result.ok({ x: pointer.x + (step.dx ?? 0), y: pointer.y + (step.dy ?? 0) });
  };
  const pressAt = async (step, point, clickCount = 1) => {
    // hover や直前のクリックで押下先が変わり得るため、現在の座標で押下のたびに確認する。
    if (step.selector) {
      const reachable = await selectorPoint(step.selector, point);
      if (!Result.isOk(reachable)) {
        return reachable;
      }
    }
    await dispatch("mousePressed", point, { button: "left", pressed: true, clickCount });
    return Result.ok(undefined);
  };
  const fill = async (step) => {
    const element = await elementState(step.selector, "fill");
    if (element.kind !== "visible") {
      return Result.err(`入力できません: ${step.selector} (${element.kind})`);
    }
    if (step.value === "") {
      await press("Backspace");
      return Result.ok(undefined);
    }
    await cdp.send("Input.insertText", { text: step.value });
    return Result.ok(undefined);
  };
  const perform = async (step) => {
    if (step.kind === "press") {
      await press(step.key);
      return Result.ok(undefined);
    }
    if (step.kind === "fill") {
      return fill(step);
    }
    const releasesWithoutPress = step.kind === "pointer-up" && !pointer.pressed;
    if (releasesWithoutPress) {
      return Result.err("押下していないポインターは解放できません");
    }
    const interruptsPointerPress = pointer.pressed && step.kind !== "pointer-move" && step.kind !== "pointer-up";
    if (interruptsPointerPress) {
      return Result.err("ポインターを押したまま別のクリックはできません");
    }
    const position = await pointFor(step);
    if (!Result.isOk(position)) {
      return position;
    }
    const point = position.value;
    switch (step.kind) {
      case "pointer-down":
        await dispatch("mouseMoved", point, { button: "none", pressed: false });
        return pressAt(step, point);
      case "pointer-move":
        await dispatch("mouseMoved", point, { button: pointer.pressed ? "left" : "none", pressed: pointer.pressed });
        break;
      case "pointer-up":
        await dispatch("mouseReleased", point, { button: "left", pressed: false });
        break;
      case "click":
      case "double-click": {
        const count = step.kind === "double-click" ? 2 : 1;
        await dispatch("mouseMoved", point, { button: "none", pressed: false });
        for (let clickCount = 1; clickCount <= count; clickCount += 1) {
          const pressed = await pressAt(step, point, clickCount);
          if (!Result.isOk(pressed)) {
            return pressed;
          }
          await dispatch("mouseReleased", point, { button: "left", pressed: false, clickCount });
        }
        break;
      }
    }
    return Result.ok(undefined);
  };
  const observe = async (step) => {
    const deadline = Date.now() + ObservationTimeoutMs;
    const checksVisibility = step.kind === "expect-visible";
    const expected = checksVisibility ? true : step.expected;
    let observed;
    do {
      const element = await elementState(step.selector, "observe");
      if (element.kind === "multiple") {
        return Result.err(`${step.selector} に ${element.count} 要素が一致しました`);
      }
      observed = checksVisibility ? element.kind === "visible" : element.text ?? null;
      if (observed === expected) {
        break;
      }
      await sleep(50);
    } while (Date.now() < deadline);
    return Result.ok(observed);
  };
  return {
    perform: (step) => perform(step).catch((error) => Result.err(errorMessage(error))),
    observe: (step) => observe(step).catch((error) => Result.err(errorMessage(error))),
    capture: (name) => captureFrame(cdp, join(out, `${name}.png`))
      .then(Result.ok, (error) => Result.err(errorMessage(error))),
  };
}

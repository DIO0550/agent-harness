# 判例: テスト

以下は harness-core が名指す節を agent-harness の判例から写したもの。別のリポジトリで起きた実例なので形だけを取る。

## `test-default-input` — 確かめた入力が既定値と一致していた

規則そのものを壊すミューテーションでも、既定値のほうで結果が変わらず通ってしまう。

| 起きたこと |
|---|
| 「保存済みに戻る」の通しテストが、開いた直後の既定状態だけを見ていた |
| 通しのテストがすべて時計の開始時刻（既定値）を起点にしていた |
| 「複数選んでいる間は部品化できない」の対照を単一側だけ既定値と違えたが、複数側は既定値（インスタンス 2 つ）のままだった |
| 「凍結中でなくても `none` を返す」`removeNode` / `undo` / `redo` / `pasteNode` を、前提（選択・履歴・クリップボード）を用意せずに凍結だけで確かめようとしていた（計画検証で発覚） |

```typescript
// NG: 「ノードから artboard を辿る」規則を確かめたいのに、選んだのが先頭の artboard 配下。
// 辿る側が常に none を返すよう壊しても「選択なしは先頭」の既定で同じ答えになる
EditorState.select(state, "home-title"); // home は 1 枚目
expect(currentName(state)).toBe("home");

// OK: 既定値（先頭 = home）と違う答えになる 2 枚目の配下を選ぶ
EditorState.select(state, "settings-title");
expect(currentName(state)).toBe("settings");
```

## assert が落ちない形

```typescript
// NG: props が名前と回数しか持たないので、実装によらず常に null（絶対に落ちない）
render(<ComponentList refCounts={[{ name: "divider", count: 0 }]} />);
expect(screen.queryByText("Box")).toBeNull();

// OK: 出る側を確かめる（実装が壊れれば落ちる）
expect(screen.getByText("◆")).toBeDefined();
```

```typescript
// NG: gray-900 を指すものが 1 つも無いので、常に空を返す実装でも通る
const document = setupDocument({ title: { color: "gray-500" } });
expect(collect(document, Gray900)).toEqual([]);

// OK: 同じドキュメントに gray-900 を指すノードを 1 件置く
const document = setupDocument({
  plain: {},                      // color 未設定（既定で gray-900 に解決される）
  title: { color: "gray-900" },   // 対照
});
expect(collect(document, Gray900).map(toText)).toEqual(["title.color"]);
```

| NG | OK |
|---|---|
| `expect(queryByRole("combobox", { name: "Shadow", description: "8" })).toBeNull()` — `Shadow` の欄ごと消えても通る | `expect(getByRole("combobox", { name: "Shadow" }).getAttribute("aria-describedby")).toBeNull()` |
| `expect(rows.map((row) => row.textContent)).toEqual(["◆card×0挿入", ...])` — 並び・アイコン・使用数・ボタン文言の 4 つを同時に固定している | 行を一意に指せるラベル（`aria-label` 等）の並びだけを比べる |

「0 件なら枠を出さない」を守りたいなら、行の数ではなく**枠そのもの**を見る
（`queryAllByRole("listitem")` が空 → `queryByRole("list")` が `null`）。

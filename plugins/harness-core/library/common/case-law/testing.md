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

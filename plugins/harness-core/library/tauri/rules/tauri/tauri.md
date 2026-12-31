---
paths:
  - "src-tauri/**"
  - "**/*.{ts,tsx,js,jsx}"
---
# Tauri の規約

Tauri の規範。共通の規範（`rules/coding/coding.md` ほか）に足すもの。

## 共通の規範の読み替え

無い。

## 規範

- Tauri の API（`@tauri-apps/api`・プラグイン・`invoke`）は外部との境界のモジュールに閉じ、ドメインと UI から直接呼ばない
- フロントエンドの `@tauri-apps/api` と Rust の `tauri` crate は、major・minor を揃えて更新する
- 開く導線が Tauri に依存する画面は、境界にフェイクを差してブラウザで開くか、UI カタログ（Storybook 等）で表示を確かめる

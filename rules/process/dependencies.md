---
paths:
  - "**/package.json"
  - "**/pnpm-workspace.yaml"
  - "**/.npmrc"
  - "**/.yarnrc.yml"
  - "**/bunfig.toml"
  - "**/Cargo.toml"
  - "**/.cargo/config.toml"
  - "**/.cargo/config"
  - "**/rust-toolchain.toml"
  - "**/rust-toolchain"
  - "**/pom.xml"
  - "**/*.gradle"
  - "**/*.gradle.kts"
  - "**/libs.versions.toml"
  - "**/Package.swift"
  - "**/.github/dependabot.yml"
---
# 依存の取り込みの規約

## 公開から期間を置いた版だけを取り込む

**依存の追加・更新で取り込むのは、公開から 7 日以上たった版だけにする。** 依存の依存にも当てる。悪意のある版が見つかって取り下げられるまでの時間を稼ぐためで、版が安全なことの確認にはならない。

- 期間は、依存を解決する道具(パッケージマネージャ)の設定で効かせる。設定を黙って無視する古い版では、止まるようにする
- 期間の設定を入れた・変えたときは、リポジトリの外の一時フォルダで、公開から 7 日たっていない版の取り込みが失敗することを確かめる(手順は下の `release-age.md`)
- 検査と CI では lockfile のとおりに入れ、解決し直さない
- 待てない修正(脆弱性の修正など)は、その道具で書ける最も狭い例外にする。理由を PR に書き、期間が過ぎたら外す
- 設定の仕組みが無い道具では、版を範囲で書かず、取り込む人が公開日を確かめる

道具ごとの設定・例外・確かめ方は、harness-core プラグインの `skills/harness-init/release-age.md` が持つ。

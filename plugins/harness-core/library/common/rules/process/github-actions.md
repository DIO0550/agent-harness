---
paths:
  - "**/.github/workflows/**"
  - "**/action.yml"
  - "**/action.yaml"
---
# GitHub Actions の規約

## 公式の action だけを、commit SHA で固定して使う

**`uses:` に書く action は GitHub 公式(`actions/*`・`github/*`)だけにし、commit SHA(40 桁)で固定して、隣に版をコメントする**(`# v4.1.1`)。タグは後から別の中身へ動かせる。

- action を足す前に、CLI を `run:` で直接叩いてできないかを確かめる
- 公式以外は、やむを得ないときだけの例外にする。リポジトリの設定の許可の一覧に載せ、理由を PR に書く。例外も SHA で固定する。非公開リポジトリでは許可の一覧が効かないので、公式か CLI に替える

GitHub の設定で止める手順は、harness-core プラグインの `skills/harness-init/actions-policy.md` が持つ。

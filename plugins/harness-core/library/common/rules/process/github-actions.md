---
paths:
  - "**/.github/workflows/**"
  - "**/action.yml"
  - "**/action.yaml"
---
# GitHub Actions の規約

## 公式の action だけを、commit SHA で固定して使う

**`uses:` に書く action は GitHub 公式(`actions/*`・`github/*`)だけにし、commit SHA(40 桁)で固定して、隣に版をコメントする**(`# v4.1.1`)。タグは後から別の中身へ動かせる。

- リポジトリ内の action(`./`)と同じ持ち主の action は使ってよい。同じ持ち主のものも SHA で固定する(`./` は固定しない)
- action を足す前に、CLI を `run:` で直接叩いてできないかを確かめる
- ほかの持ち主の、公式以外の action は、やむを得ないときだけの例外にする。リポジトリの設定の許可の一覧に載せ、理由を PR に書く。例外も SHA で固定する。非公開リポジトリでは許可の一覧が効かない。公式か CLI に替えられなければ、SHA の固定だけを設定で縛って使う
- `harness-init` が `stack-checks.yml` に書き出す `pnpm/action-setup` と `oven-sh/setup-bun` は、この例外に当たる

GitHub の設定で止める手順は、harness-core プラグインの `skills/harness-init/actions-policy.md` が持つ。

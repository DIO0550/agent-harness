# `implementation-flow` に足す・置き換える手順（agent-harness）

決まりは [`plugins/harness-core/README.md`](../../plugins/harness-core/README.md)「リポジトリ固有の手順（`harness/flow/`）」。

`planner`・`plan-reviewer`・`implementer` を呼ぶときは、渡すプロンプトに「先に `harness/flow/implementation-flow.md` を読む」と書く。

## フェーズ 1: 仕様の拠り所

`docs/` は無いので、仕様の拠り所は `rules/`。

## フェーズ 3・5: テストは判定表

`feature.md`・`bugfix.md` のテストは判定表（`*-cases.sh`）。プラグイン・`.github/scripts/`・`harness/githooks/` の表は、
`harness/githooks/pre-push` が呼ぶ `harness/githooks/run-case-tables.sh` の、合うまとまりの枝へ足す。
新しいまとまりを足すなら、`.github/workflows/case-tables.yml` にそのジョブも足す。

## `refactor.md`「書き換えない範囲」の 2 つのコマンド

次の 2 つに置き換える。`feature.md` が同じコマンドを使うところも同じ。
書き換えない範囲には、判定表の走行部（`plugins/harness-core/hooks/lib/case-table.sh`）が入る。

```bash
git diff <第 1 工程のコミット> HEAD -- \
  ':(glob)**/__tests__/**' ':(glob)**/*-cases.sh' plugins/harness-core/hooks/lib/case-table.sh
git diff -U0 <第 1 工程のコミット> HEAD -- harness/githooks/pre-push harness/githooks/run-case-tables.sh .github/workflows \
  | grep -E '^-.*-cases\.sh'
```

## フェーズ 7: push 前検査

走らせるものと、無い検査は
[`harness/githooks/README.md`](../githooks/README.md)「何が走るか」。

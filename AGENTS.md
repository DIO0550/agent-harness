# AGENTS.md — 実装規約

このリポジトリで実装を行う AI エージェントは、以下の規約に従う。規約は `rules/` にあり、`paths:` の無いものは下の `@` import で常に、
あるものは合うファイルを触ったときに `.claude/rules`（`rules/` への symlink）から読み込まれる（`CLAUDE.md` はこのファイルへの symlink）。

## 何を作るか

AI エージェントに実装させるためのハーネスと、それを配るマーケットプレイス

- スタック: （検出したスタックは無い）

## 規約一覧（常時ロード）

- @rules/coding/coding.md
- @rules/comments/comments.md
- @rules/naming/naming.md
- @rules/process/process.md

実例は規範と同じ観点フォルダの `case-law.md` に置いて常時ロードしない。分け方と常時ロードの上限は `rules/process/rule-upkeep.md`。

## 進め方

実装・計画・記録は harness-core プラグインのスキルで進める（`.claude/settings.json` が有効にする）。
入口は `implementation-flow` スキル、マージ後の記録は `harness-record` スキル。

## Common Commands

```bash
# 検査コマンドは無い（harness-init で検出・指定されなかった）
bash harness/githooks/set-hooks-path.sh   # core.hooksPath を harness/githooks へ（harness-core のフックが効かない環境で、クローン後に 1 度。別の core.hooksPath や .git/hooks のフックは使われなくなる）
bash harness/githooks/pre-push            # push 前の検査をすべて
bash harness/records/count.sh             # 分類ごとの再発の集計
bash harness/records/count.sh --ratchet   # 常時ロードの行数と上限の突き合わせ
```

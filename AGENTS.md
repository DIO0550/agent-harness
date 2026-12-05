# AGENTS.md — 実装規約

このリポジトリで実装を行う AI エージェントは、以下の規約に従う。規約は `rules/` にあり、`paths:` の無いものは下の `@` import で常に、
あるものは合うファイルを触ったときに `.claude/rules`（`rules/` への symlink）から読み込まれる（`CLAUDE.md` はこのファイルへの symlink）。

## 何を作るか

AI エージェントに実装させるためのハーネスと、それを配るマーケットプレイス

- スタック: （検出したスタックは無い）

## 規約一覧（常時ロード）

- @rules/coding.md
- @rules/naming.md
- @rules/process.md
- @rules/testing.md

## 規範と判例を分ける

`rules/` には規範だけを置き、実例は `harness/case-law/` に置いて常時ロードしない（`rules/process.md`「規範と判例を分ける」）。
常時ロードの上限は `rules/process.md`「常時ロードには上限がある」。

## 進め方

実装・計画・記録は harness-core プラグインのスキルで進める（`.claude/settings.json` が有効にする）。
入口は `implementation-flow` スキル、マージ後の記録は `harness-record` スキル。

## Common Commands

```bash
# 検査コマンドは無い（harness-init で検出・指定されなかった）
bash harness/githooks/set-hooks-path.sh   # クローン後に 1 度（core.hooksPath を harness/githooks へ）
bash harness/githooks/pre-push            # push 前の検査をすべて
bash harness/records/count.sh             # 分類ごとの再発の集計
bash harness/records/count.sh --ratchet   # 常時ロードの行数と上限の突き合わせ
```

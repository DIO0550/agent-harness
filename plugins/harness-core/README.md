# harness-core

agent-harness の進め方（スキル・サブエージェント・フック）を配るプラグイン。マーケットプレイス
`agent-harness`（リポジトリのルートの `.claude-plugin/marketplace.json`）に載っている。

## 中身

| 置き場所 | 中身 | 起動のしかた |
| --- | --- | --- |
| `skills/` | `implementation-flow` / `harness-record` / `harness-growth` / `harness-init` / `harness-sync` / `claim-verification` / `grill` / `why` / `arena` / `verify-storybook` / `verify-completion` / `commit` / `pull-request` | 素の名前でも `harness-core:<名前>` でも起動できる |
| `agents/` | `planner` / `implementer` / `investigator` / `plan-reviewer` / `comment-reviewer` / `code-reviewer` / `ui-reviewer` / `test-reviewer` / `investigation-reviewer` / `harness-counter` / `arena-candidate` | `harness-core:<名前>` でしか起動できない |
| `hooks/` | セッション中に効くフック（層 3）。配線は `hooks/hooks.json` | プラグインを有効にしたリポジトリのセッションで発火する |
| `scaffold/` `library/` | `harness-init` が対象リポジトリを調べて書き出し、`harness-sync` が書き出した後の変更を取り込むための `detect.py` / `scaffold.py`・テンプレートと、スタック別の規範の集まり | `harness-init` / `harness-sync` のスキルから呼ぶ（判定表は `scaffold/lib/`） |

フックの入力には呼ばれた綴りのまま（`harness-core:planner` など）載る。そのため発火ログと実行中の印を書くフック
（`record-firings.sh` / `track-verification-agent-activity.sh`）は `harness-core:` を外した素の名前で書き、
読む側（`block-parent-session-edit.sh`・`harness-record`）・記録・`harness/records/count.sh` の語彙を前置きの有無で
割らない。別のプラグインの前置き（`other-plugin:planner` など）は外さず、同じ名前の別物として扱う。

## 対象リポジトリに要るもの

スキル・エージェント・フックは、プラグインを有効にしたリポジトリ（以下、対象リポジトリ）のルートから
次を読む。新しいリポジトリでは `harness-init` が書き出す（`.claude/` のテンプレート 2 つを除く）。

- `AGENTS.md`（`CLAUDE.md` はその symlink）・`rules/<観点>/`（`process/process.md` ほか。スタックの規約は `rules/<スタック>/`。判例は規範と同じフォルダの `case-law.md`） — 入口・規範と判例
- `harness/records/` と `harness/records/count.sh`・`harness/records/always-loaded-cap` — マージ後の記録と、その集計・常時ロードの上限
- `harness/githooks/pre-push`・`harness/githooks/set-hooks-path.sh` — push 前検査と、その配線。後者はセッションの開始時に `wire-githooks.sh` が走らせる（無ければ配線しない）
- `.claude/.commit-template.yml` / `.claude/.pr-template.yml` — `commit` / `pull-request` が読むテンプレート。無ければスキルの既定
- `.github/workflows/pr-closing-issue.yml` / `.github/workflows/harness.yml` — 前者は、閉じる Issue を持たない PR を落とす検査と、同じ Issue を閉じる PR・既に閉じた Issue をコメントで知らせるジョブ（`pull-requests: write`）と、第 1 工程のテストが後から弱められていないかの照合。後者は、常時ロードの上限・記録の集計の判定表
- `harness/scaffold.json` — `harness-init` が書き出したときの答え・検査コマンド・書き出した版の commit と、ファイルの sha256（conflict を残したパスはそのとき生成した中身。`harness-sync` が取り込んだ後は、最後に人が見た生成物）。`harness-sync` が読む

規約をフォルダに分ける前の版（共通の規約・スタックの規約）で書き出したリポジトリでは、`harness-sync` が古いパスを removed、新しいパスを added として出す。手を入れた規約と育てた判例は、`harness-sync` スキルの Step 5 で取り込むと選んだ後、Step 7 の末尾の手順で新しいパスへ手で移す。

このほか、検査コマンドに library の CI の準備手順があれば `.github/workflows/stack-checks.yml`（`xcodebuild` は `stack-checks-macos.yml`）も書き出し、選んだスタックが library に検査を持てば `harness/githooks/<スタック>/` も書き出して `harness/githooks/pre-push` と `.github/workflows/stack-githooks.yml` から呼ぶ（どちらもスキル・エージェント・フックは読まない）。

リポジトリのルート・origin・ブランチを要るフック（`block-parent-session-edit.sh` / `block-issue-without-flow-kind.sh` /
`session-url-notice.sh` / `wire-githooks.sh` / `post-edit-rust.sh`）は、対象リポジトリを `CLAUDE_PROJECT_DIR` で見る（プラグインのフォルダはマーケットプレイスの
フォルダかクローン先にあり、置き場所から辿っても対象リポジトリにならない）。

## リポジトリ固有の手順（`harness/flow/`）

**対象リポジトリに `harness/flow/<スキル名>.md` があれば、そのスキルは先にそれを読み、そこが足す・
置き換える手順に従う。食い違えば `harness/flow/` が勝つ。** 各スキルの冒頭の 1 行はこの決まりを
指しているだけで、決まりと理由はここにだけ置く。

- 同じスキルを複数のリポジトリで使うと、そのリポジトリにしか無い段取り（例: 実装のたびの UI の表示確認）が
  出てくる。プラグインのスキルへ書くと全リポジトリに届き、書かないと届かない
- 規範（こうする）は従来どおり `rules/` に置く。`harness/flow/` に置くのは、スキルの手順に足す・置き換える段取りと、次の設定だけ
- 再発への介入をプラグインとリポジトリのどちらに置くかは `skills/harness-growth/placement.md`
- `harness/flow/reviewer-conditions.txt` は、実装の検証で呼ぶエージェントの条件の上書き。既定の条件の後ろに
  続けて読まれ、後の行が勝つ（既定と書式は `skills/implementation-flow/scripts/reviewer-conditions.txt`）
- `harness/flow/test-paths.txt` は、`.github/scripts/check-first-stage-tests.sh` が既定（その `test_paths`）に足して見るテストの置き場。
  1 行に 1 つの glob で、`#` で始まる行と空行は読まない。どの置き場でも `*.md` はテストと数えない
- エージェントには入口を置かない。エージェントは対象リポジトリの `rules/` を既に読み、フェーズの手順を持つのはスキルなので

## 変更が効く時点

| 変更したもの | 効く時点 |
| --- | --- |
| `hooks/hooks.json` | 次のセッションから |
| フックのスクリプト本体 | 次の発火から |
| スキル | 次のセッションか、`/reload-plugins` の後から |
| エージェント定義 | 未測 |

ディレクトリソースのマーケットプレイス（agent-harness 自身の `.claude/settings.json` の `./`）から
install したプラグインは、install 後もマーケットプレイスのフォルダを読む（キャッシュの写しは使われない）。
そのため agent-harness の作業ツリーを書き換えると、上の時点でそのまま効く。実測は
`hooks/README.md`「実測したフックの入力と起動」。

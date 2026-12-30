#!/usr/bin/env bash
#
# プラグイン・.github/scripts/・harness/githooks/ の判定表を走らせる。除くものと呼ぶ側は harness/githooks/README.md「何が走るか」の表。
# python3 と jq が要る（無い環境で飛ばすか落とすかは呼ぶ側が決める）。
set -e

cd "$(git rev-parse --show-toplevel)"

# 次の 2 本を他の表より前に置くのは、判定表が、渡されたリポジトリに触る・一時フォルダを作れないときに走らせた場所へ書くように
# なったとき、その表が走る前に止めるため。
echo "pre-push: 呼び出し元の git の環境変数が渡ったときの判定表"
bash harness/githooks/inherited-git-env-cases.sh

echo "pre-push: 一時フォルダを作れないときの判定表"
bash harness/githooks/missing-temp-dir-cases.sh

echo "pre-push: カナリアの判定表"
bash plugins/harness-core/hooks/lib/canary-cases.sh

echo "pre-push: 取ってきて即実行するコマンドの判定表"
bash plugins/harness-core/hooks/lib/run-without-install-cases.sh

echo "pre-push: 実行中フラグの判定表"
bash plugins/harness-core/hooks/lib/verification-agent-cases.sh

echo "pre-push: 親セッションの編集の判定表"
bash plugins/harness-core/hooks/lib/parent-session-edit-cases.sh

echo "pre-push: Issue の作業の種類の判定表"
bash plugins/harness-core/hooks/lib/issue-flow-kind-cases.sh

echo "pre-push: Issue の assign の拒否の判定表"
bash plugins/harness-core/hooks/lib/issue-assign-cases.sh

echo "pre-push: Issue コメントの書式の判定表"
bash plugins/harness-core/hooks/lib/issue-comment-format-cases.sh

# 判定表が一時ディレクトリに置くファイルのパスに空白が入っても、判定が変わらないことを見る。
# set -e で途中で落ちても一時ディレクトリを残さないよう、消すのは trap に任せる。
echo "pre-push: Issue コメントの書式の判定表（空白を含む TMPDIR）"
spaced_tmp_parent="$(mktemp -d)" || exit 1
trap 'rm -rf -- "$spaced_tmp_parent"' EXIT
mkdir "$spaced_tmp_parent/with space"
TMPDIR="$spaced_tmp_parent/with space" bash plugins/harness-core/hooks/lib/issue-comment-format-cases.sh

echo "pre-push: Issue の作業の種類の判定表（空白を含む TMPDIR）"
TMPDIR="$spaced_tmp_parent/with space" bash plugins/harness-core/hooks/lib/issue-flow-kind-cases.sh

echo "pre-push: git add -A の拒否の判定表"
bash plugins/harness-core/hooks/lib/git-add-all-cases.sh

echo "pre-push: コミット本文の行頭 # の拒否の判定表"
bash plugins/harness-core/hooks/lib/commit-md-heading-cases.sh

echo "pre-push: 保護ブランチの編集の拒否の判定表"
bash plugins/harness-core/hooks/lib/protected-branch-edit-cases.sh

# node と typescript も要る。無ければ TS / JS の表だけを飛ばす(飛ばしたときの扱いは `case-table.sh` の `report_unrunnable`)。
echo "pre-push: コード規約(条件の組み合わせ・三項演算子・else if / elif の連鎖・1 ファイル 1 関数・ネストの深さ・引数の数・テストの入れ子)の判定表"
bash plugins/harness-core/hooks/lib/code-style-cases.sh

echo "pre-push: lint 抑制の追加の拒否の判定表"
bash plugins/harness-core/hooks/lib/lint-suppression-cases.sh

echo "pre-push: push 前検査の自動の配線の判定表"
bash plugins/harness-core/hooks/lib/wire-githooks-cases.sh

echo "pre-push: harness-init の配線の手順の判定表"
bash plugins/harness-core/hooks/lib/harness-init-wiring-steps-cases.sh

echo "pre-push: Rust の編集の後に fmt と clippy を走らせるフックの判定表"
bash plugins/harness-core/hooks/lib/post-edit-rust-cases.sh

echo "pre-push: プラグインのフックの配線の判定表"
bash plugins/harness-core/hooks/lib/hooks-wiring-cases.sh

echo "pre-push: 第 1 工程のテストの照合の判定表"
bash .github/scripts/check-first-stage-tests-cases.sh

echo "pre-push: 閉じる Issue の検査の判定表"
bash .github/scripts/check-pr-closing-issue-cases.sh

echo "pre-push: 同じ Issue を閉じる PR の知らせの判定表"
bash .github/scripts/comment-duplicate-issue-pr-cases.sh

echo "pre-push: プラグインの版の上げ忘れの判定表"
bash .github/scripts/check-plugin-version-bump-cases.sh

echo "pre-push: harness-init の検出の判定表"
bash plugins/harness-core/scaffold/lib/detect-cases.sh

echo "pre-push: harness-init の書き出しと harness-sync の取り込みの判定表"
bash plugins/harness-core/scaffold/lib/scaffold-cases.sh

echo "pre-push: harness-init の写しと原本の照合の判定表"
bash plugins/harness-core/scaffold/lib/drift-cases.sh

echo "pre-push: library の rust のテストの置き場所の検査の判定表"
bash plugins/harness-core/library/rust/cases/test-placement-cases.sh

echo "pre-push: library の rust の lint の水準の属性の検査の判定表"
bash plugins/harness-core/library/rust/cases/lint-level-attributes-cases.sh

echo "pre-push: library の rust の workspace の lints の継承の検査の判定表"
bash plugins/harness-core/library/rust/cases/lints-inheritance-cases.sh

echo "pre-push: library の rust の push 前の検査の入口の判定表"
bash plugins/harness-core/library/rust/cases/pre-push-checks-cases.sh

echo "pre-push: library の typescript の足した lint の抑制の検査の判定表"
bash plugins/harness-core/library/typescript/cases/added-lint-suppressions-cases.sh

echo "pre-push: library の typescript の push 前の検査の入口の判定表"
bash plugins/harness-core/library/typescript/cases/pre-push-checks-cases.sh

echo "pre-push: 道具やロケールが欠けて走らせられない行の判定表"
bash plugins/harness-core/hooks/lib/unrunnable-cases.sh

echo "pre-push: 標準入出力の文字コードを変えた表の補助の判定表"
bash plugins/harness-core/hooks/lib/stdio-encoding-report-cases.sh

echo "pre-push: シェルスクリプトの構文と shellcheck の終了コードの判定表"
bash harness/githooks/lint-shell-scripts-cases.sh

echo "pre-push: 実装の検証で呼ぶエージェントを選ぶ判定表"
bash plugins/harness-core/skills/implementation-flow/scripts/select-reviewers-cases.sh

echo "pre-push: 差分の行の変異を走らせるスクリプトの判定表"
bash plugins/harness-core/skills/implementation-flow/scripts/diff-line-mutations-cases.sh

echo "pre-push: 実装方式の試作を検査するスクリプトの判定表"
bash plugins/harness-core/skills/arena/scripts/check-candidates-cases.sh

echo "pre-push: 発火ログを記録の行へ変換するスクリプトの判定表"
bash plugins/harness-core/skills/harness-record/scripts/firing-lines-cases.sh

echo "pre-push: Storybook の動作検証スクリプトの判定表"
bash plugins/harness-core/skills/verify-storybook/scripts/verify-storybook-cases.sh

# python3 のパスに空白・`"`・`$` が入っても、PATH の先頭に置く python3 のラッパが本物を指すことを見る。
# node と typescript も要る。無ければ TS / JS の表だけを飛ばす(飛ばしたときの扱いは `case-table.sh` の `report_unrunnable`)。
echo "pre-push: コード規約の判定表（空白・\"・\$ を含むパスの python3）"
spaced_python_dir="$spaced_tmp_parent/with space/\"quoted\" \$dollar"
mkdir "$spaced_python_dir"
ln -s "$(command -v python3)" "$spaced_python_dir/python3"
PATH="$spaced_python_dir:$PATH" bash plugins/harness-core/hooks/lib/code-style-cases.sh

echo "pre-push: 道具の欠けで検査を飛ばした pre-push の終わり方の判定表"
bash harness/githooks/pre-push-cases.sh

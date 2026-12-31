#!/usr/bin/env bash
#
# プラグイン・.github/scripts/・harness/githooks/ の判定表を走らせる。除くものと呼ぶ側は harness/githooks/README.md「何が走るか」の表。
# python3 と jq が要る（無い環境で飛ばすか落とすかは呼ぶ側が決める）。
#
# 使い方: bash harness/githooks/run-case-tables.sh [まとまりの名前]
# まとまりの名前（下の case_groups）を渡すと、最初の番人 2 本とそのまとまりの表だけを、渡さなければすべてを走らせる。
# 終了コードは、すべて通れば 0、落ちた表があるか準備に失敗すれば 0 以外、引数が正しくなければ、表を走らせずに 2。
set -e

# 判定表のまとまり。何を対象にする表かで分ける。
#   hooks       コード規約のほかの、プラグインのフックと配線
#   code-style  コード規約と lint 抑制
#   scaffold    harness-init と harness-sync
#   library     library のスタックの検査
#   skills      スキルのスクリプト
#   checks      .github/scripts/・harness/githooks/ と、判定表の走行部
case_groups=(hooks code-style scaffold library skills checks)
selected_groups=()
[ "$#" -gt 0 ] || selected_groups=("${case_groups[@]}")
# `$1` ではなく `$*` と比べるのは、2 つ以上渡された引数を、どの名前とも一致しない 1 つの文字列にするため。
for group in "${case_groups[@]}"; do
  [ "$group" != "$*" ] || selected_groups+=("$group")
done
if [ "${#selected_groups[@]}" -eq 0 ]; then
  printf '使い方: run-case-tables.sh [%s]\n' "$(IFS='|' && printf '%s' "${case_groups[*]}")" >&2
  exit 2
fi

cd "$(git rev-parse --show-toplevel)"
# shellcheck source=failed-checks.sh
. harness/githooks/failed-checks.sh || exit 1

# 空白を含む TMPDIR と、空白・`"`・`$` を含むパスの python3 の置き場。途中で終わっても残さないよう、消すのは trap に任せる。
spaced_tmp_parent="$(mktemp -d)" || exit 1
trap 'rm -rf -- "$spaced_tmp_parent"' EXIT
mkdir "$spaced_tmp_parent/with space"
spaced_python_dir="$spaced_tmp_parent/with space/\"quoted\" \$dollar"
mkdir "$spaced_python_dir"
ln -s "$(command -v python3)" "$spaced_python_dir/python3"

# 次の 2 本を他の表より前に置くのは、判定表が、渡されたリポジトリに触る・一時フォルダを作れないときに走らせた場所へ書くように
# なったとき、その表が走る前に止めるため。
run_guard_check "呼び出し元の git の環境変数が渡ったときの判定表" bash harness/githooks/inherited-git-env-cases.sh

run_guard_check "一時フォルダを作れないときの判定表" bash harness/githooks/missing-temp-dir-cases.sh

# まとまり 1 つの判定表を、並べた順に走らせる。
#
# @param $1 まとまりの名前(`case_groups` のどれか)
run_case_group() {
  case "$1" in
    hooks)
      run_check "カナリアの判定表" bash plugins/harness-core/hooks/lib/canary-cases.sh

      run_check "取ってきて即実行するコマンドの判定表" bash plugins/harness-core/hooks/lib/run-without-install-cases.sh

      run_check "実行中フラグの判定表" bash plugins/harness-core/hooks/lib/verification-agent-cases.sh

      run_check "親セッションの編集の判定表" bash plugins/harness-core/hooks/lib/parent-session-edit-cases.sh

      run_check "Issue の作業の種類の判定表" bash plugins/harness-core/hooks/lib/issue-flow-kind-cases.sh

      run_check "Issue の assign の拒否の判定表" bash plugins/harness-core/hooks/lib/issue-assign-cases.sh

      run_check "Issue コメントの書式の判定表" bash plugins/harness-core/hooks/lib/issue-comment-format-cases.sh

      # 判定表が一時ディレクトリに置くファイルのパスに空白が入っても、判定が変わらないことを見る。
      run_check "Issue コメントの書式の判定表（空白を含む TMPDIR）" env TMPDIR="$spaced_tmp_parent/with space" bash plugins/harness-core/hooks/lib/issue-comment-format-cases.sh

      run_check "Issue の作業の種類の判定表（空白を含む TMPDIR）" env TMPDIR="$spaced_tmp_parent/with space" bash plugins/harness-core/hooks/lib/issue-flow-kind-cases.sh

      run_check "git add -A の拒否の判定表" bash plugins/harness-core/hooks/lib/git-add-all-cases.sh

      run_check "コミット本文の行頭 # の拒否の判定表" bash plugins/harness-core/hooks/lib/commit-md-heading-cases.sh

      run_check "保護ブランチの編集の拒否の判定表" bash plugins/harness-core/hooks/lib/protected-branch-edit-cases.sh

      run_check "push 前検査の自動の配線の判定表" bash plugins/harness-core/hooks/lib/wire-githooks-cases.sh

      run_check "harness-init の配線の手順の判定表" bash plugins/harness-core/hooks/lib/harness-init-wiring-steps-cases.sh

      run_check "Rust の編集の後に fmt と clippy を走らせるフックの判定表" bash plugins/harness-core/hooks/lib/post-edit-rust-cases.sh

      run_check "プラグインのフックの配線の判定表" bash plugins/harness-core/hooks/lib/hooks-wiring-cases.sh
      ;;
    code-style)
      # node と typescript も要る。無ければ TS / JS の表だけを飛ばす(飛ばしたときの扱いは `case-table.sh` の `report_unrunnable`)。
      run_check "コード規約(条件の組み合わせ・三項演算子・else if / elif の連鎖・1 ファイル 1 関数・ネストの深さ・引数の数・テストの入れ子)の判定表" bash plugins/harness-core/hooks/lib/code-style-cases.sh

      # node と、6 系の `typescript`・別名 `typescript7` の 7.1.2 も要る。無ければ表全体を飛ばす(飛ばしたときの扱いは `case-table.sh` の `report_unrunnable`)。
      run_check "TypeScript 7 の入ったリポジトリでのコード規約の判定表" bash plugins/harness-core/hooks/lib/code-style-typescript7-cases.sh

      run_check "lint 抑制の追加の拒否の判定表" bash plugins/harness-core/hooks/lib/lint-suppression-cases.sh

      # python3 のパスに空白・`"`・`$` が入っても、PATH の先頭に置く python3 のラッパが本物を指すことを見る。
      # node と typescript も要る。無ければ TS / JS の表だけを飛ばす(飛ばしたときの扱いは `case-table.sh` の `report_unrunnable`)。
      run_check "コード規約の判定表（空白・\"・\$ を含むパスの python3）" env PATH="$spaced_python_dir:$PATH" bash plugins/harness-core/hooks/lib/code-style-cases.sh
      ;;
    scaffold)
      run_check "harness-init の検出の判定表" bash plugins/harness-core/scaffold/lib/detect-cases.sh

      run_check "harness-init の書き出しと harness-sync の取り込みの判定表" bash plugins/harness-core/scaffold/lib/scaffold-cases.sh

      run_check "harness-init の写しと原本の照合の判定表" bash plugins/harness-core/scaffold/lib/drift-cases.sh
      ;;
    library)
      run_check "library の rust のテストの置き場所の検査の判定表" bash plugins/harness-core/library/rust/cases/test-placement-cases.sh

      run_check "library の rust の lint の水準の属性の検査の判定表" bash plugins/harness-core/library/rust/cases/lint-level-attributes-cases.sh

      run_check "library の rust の workspace の lints の継承の検査の判定表" bash plugins/harness-core/library/rust/cases/lints-inheritance-cases.sh

      run_check "library の rust の push 前の検査の入口の判定表" bash plugins/harness-core/library/rust/cases/pre-push-checks-cases.sh

      run_check "library の typescript の足した lint の抑制の検査の判定表" bash plugins/harness-core/library/typescript/cases/added-lint-suppressions-cases.sh

      # node と typescript も要る。無ければ表全体を、別名 `typescript7` の 7.1.2 が無ければその行だけを飛ばす(飛ばしたときの扱いは `case-table.sh` の `report_unrunnable`)。
      run_check "library の typescript の足したコード規約の違反の検査の判定表" bash plugins/harness-core/library/typescript/cases/added-code-style-violations-cases.sh

      run_check "library の typescript の push 前の検査の入口の判定表" bash plugins/harness-core/library/typescript/cases/pre-push-checks-cases.sh
      ;;
    skills)
      run_check "実装の検証で呼ぶエージェントを選ぶ判定表" bash plugins/harness-core/skills/implementation-flow/scripts/select-reviewers-cases.sh

      run_check "差分の行の変異を走らせるスクリプトの判定表" bash plugins/harness-core/skills/implementation-flow/scripts/diff-line-mutations-cases.sh

      run_check "実装方式の試作を検査するスクリプトの判定表" bash plugins/harness-core/skills/arena/scripts/check-candidates-cases.sh

      run_check "発火ログを記録の行へ変換するスクリプトの判定表" bash plugins/harness-core/skills/harness-record/scripts/firing-lines-cases.sh

      run_check "Storybook の動作検証スクリプトの判定表" bash plugins/harness-core/skills/verify-storybook/scripts/verify-storybook-cases.sh
      ;;
    checks)
      run_check "第 1 工程のテストの照合の判定表" bash .github/scripts/check-first-stage-tests-cases.sh

      run_check "閉じる Issue の検査の判定表" bash .github/scripts/check-pr-closing-issue-cases.sh

      run_check "同じ Issue を閉じる PR の知らせの判定表" bash .github/scripts/comment-duplicate-issue-pr-cases.sh

      run_check "プラグインの版の上げ忘れの判定表" bash .github/scripts/check-plugin-version-bump-cases.sh

      run_check "道具やロケールが欠けて走らせられない行の判定表" bash plugins/harness-core/hooks/lib/unrunnable-cases.sh

      run_check "標準入出力の文字コードを変えた表の補助の判定表" bash plugins/harness-core/hooks/lib/stdio-encoding-report-cases.sh

      run_check "シェルスクリプトの構文と shellcheck の終了コードの判定表" bash harness/githooks/lint-shell-scripts-cases.sh

      run_check "道具の欠けで検査を飛ばした pre-push の終わり方の判定表" bash harness/githooks/pre-push-cases.sh

      run_check "落ちた検査をまとめて出す終わり方の判定表" bash harness/githooks/failed-checks-cases.sh
      ;;
  esac
}

for group in "${selected_groups[@]}"; do
  run_case_group "$group"
done

report_failed_checks || exit 1

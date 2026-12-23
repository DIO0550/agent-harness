#!/usr/bin/env bash
#
# `lint-shell-scripts.sh` の終了コードの判定表。一時リポジトリにシェルスクリプトを置き、shellcheck を PATH から外した場合と
# PATH のまま走らせた場合で、終了コードが期待どおりかを報告する。
#
# 使い方: bash harness/githooks/lint-shell-scripts-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら終了コードが変わっている。
#
# PATH から shellcheck を外すのは、bash と git の symlink だけを置いたディレクトリを PATH にして走らせることで行う。
# 有るケースは PATH の shellcheck を使い、無い環境では `case-table.sh` の `report_unrunnable` で報告する。
# 報告は `case-table.sh` の `report_case`(python3 は使わない)。
set -uo pipefail

repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=../../plugins/harness-core/hooks/lib/case-table.sh
. "$repo_root/plugins/harness-core/hooks/lib/case-table.sh"

lint="$repo_root/harness/githooks/lint-shell-scripts.sh"
bash_path="$(command -v bash)"
work="$(mktemp -d)" || exit 1
trap 'rm -rf -- "$work"' EXIT

# 呼び出し元(pre-push)から渡った GIT_DIR などが、一時リポジトリへの git の操作に効かないよう外す。
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

without_shellcheck="$work/bin"
mkdir "$without_shellcheck"
ln -s "$bash_path" "$without_shellcheck/bash"
ln -s "$(command -v git)" "$without_shellcheck/git"

clean_script=$'#!/usr/bin/env bash\necho "$1"\n'
broken_syntax_script=$'#!/usr/bin/env bash\nx=$(\n'
flagged_script=$'#!/usr/bin/env bash\nrm $1\n'

# 1 本のシェルスクリプトだけを追跡する一時リポジトリを作り直す。
#
# @param $1 追跡させるパス(リポジトリの中の相対パス)
# @param $2 そのファイルの本文
repo_tracking() {
  rm -rf "$work/repo"
  git init -q "$work/repo"
  # 近い .shellcheckrc が無いと shellcheck は ~/.shellcheckrc を読むので、走らせる人の disable が結果に効かないよう空の rc で止める。
  : >"$work/repo/.shellcheckrc"
  mkdir -p "$(dirname "$work/repo/$1")"
  printf '%s' "$2" >"$work/repo/$1"
  git -C "$work/repo" add -- "$1"
}

# 一時リポジトリの中で `lint-shell-scripts.sh` を走らせ、終了コードを書く。
#
# @param $1 走らせるときの PATH
# @param $2 渡す引数(省くと引数無し)
lint_exit_code() {
  local lint_env_path="$1"
  (cd "$work/repo" && PATH="$lint_env_path" "$bash_path" "$lint" ${2+"$2"} >/dev/null 2>&1)
  printf '%s' "$?"
}

# PATH に shellcheck が有るときだけ走らせ、無ければ `report_unrunnable` で報告する。
#
# @param $1 期待する終了コード
# @param $2 渡す引数(空なら引数無し)
# @param $3 ケース名
report_with_shellcheck() {
  if ! command -v shellcheck >/dev/null 2>&1; then
    report_unrunnable "$1" "shellcheck が無い" "$3"
    return 0
  fi
  if [ -z "$2" ]; then
    report_case "$1" "$(lint_exit_code "$PATH")" "$3"
    return 0
  fi
  report_case "$1" "$(lint_exit_code "$PATH" "$2")" "$3"
}

reported_before="$cases_reported"

repo_tracking clean.sh "$clean_script"
report_case 127 "$(lint_exit_code "$without_shellcheck")" \
  "shellcheck が無いとき、引数無しでは 127 で落ちる"

report_case 2 "$(lint_exit_code "$without_shellcheck" --bogus)" \
  "受け付けない引数なら、shellcheck の有無を見る前に 2 で落ちる"

report_case 0 "$(lint_exit_code "$without_shellcheck" --skip-missing-shellcheck)" \
  "shellcheck が無いとき、--skip-missing-shellcheck なら構文の正しいスクリプトだけでは 0 で通る"

repo_tracking broken.sh "$broken_syntax_script"
report_case 2 "$(lint_exit_code "$without_shellcheck" --skip-missing-shellcheck)" \
  "shellcheck が無いときも、--skip-missing-shellcheck で構文の誤りのあるスクリプトは bash -n の 2 で落ちる"

repo_tracking clean.sh "$clean_script"
report_with_shellcheck 0 "" "shellcheck が有れば、指摘の無いスクリプトだけでは 0 で通る"

repo_tracking flagged.sh "$flagged_script"
report_with_shellcheck 1 "" "shellcheck が有れば、指摘のあるスクリプトで shellcheck の 1 で落ちる"

report_with_shellcheck 1 --skip-missing-shellcheck \
  "shellcheck が有れば、--skip-missing-shellcheck を付けても指摘のあるスクリプトで落ちる"

repo_tracking harness/githooks/pre-push "$flagged_script"
report_with_shellcheck 1 "" "拡張子の無い harness/githooks/pre-push も shellcheck の対象にする"

repo_tracking clean.sh "$clean_script"
printf '%s' "$flagged_script" >"$work/repo/untracked.sh"
report_with_shellcheck 0 "" "git が追跡していない .sh は shellcheck の対象にしない"

report_cases_ran "lint-shell-scripts-cases.sh" "$reported_before"
exit "$cases_failed"

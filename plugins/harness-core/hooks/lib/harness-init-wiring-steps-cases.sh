#!/usr/bin/env bash
#
# `harness-init` の手順書(`SKILL.md`)が持つ、push 前検査の配線の手順の判定表。見るものは次の 2 つ。
#   - Step 7 の、配線できたら `hooks-wired` を出すコマンド。手順書から取り出して、形を変えた一時リポジトリで走らせる
#   - どの bash / sh のコードブロックにも `set-hooks-path.sh` を走らせる行が無いこと(別の置き場があっても上書きするので、
#     利用者が選ぶ前に走らせない)
# 配線のコマンドが今の設定を守るかは `wire-githooks-cases.sh` が見る。
#
# 使い方: bash plugins/harness-core/hooks/lib/harness-init-wiring-steps-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら手順書の動きが変わっている。
#
# 表の 1 行は `期待|置き場|実行権|ケース名`。
#   期待: コマンドの標準出力。`hooks-wired` か、何も出なければ `silent`
#   置き場: `core.hooksPath` の値
#   実行権: `harness/githooks/pre-push` の実行権。`executable` か `non-executable`
set -uo pipefail

lib_dir="$(cd "$(dirname "$0")" && pwd)"
source "$lib_dir/case-table.sh" || exit 1

init_skill="$lib_dir/../../skills/harness-init/SKILL.md"

# 呼び出し元の git の環境と、この環境の global / system の設定を外す(pre-push から走ると GIT_DIR が渡る)。
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_TEMPLATE_DIR
work="$(mktemp -d)" || exit 1
trap 'rm -rf "${work:?}"' EXIT
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$work/global"

# 手順書の bash / sh のコードブロックの中の行を書く。
#
# @param $1 節の見出しの始まり(`## Step 7:` など)。空ならすべての節
shell_block_lines() {
  awk -v heading="$1" '
    /^[ \t]*```/ {
      in_shell = !in_block && /^[ \t]*```+[ \t]*(bash|sh)([ \t].*)?$/
      in_block = !in_block
      next
    }
    !in_block && /^## / { section = $0 }
    in_shell && (heading == "" || index(section, heading) == 1) { print }
  ' "$init_skill"
}

# `repo` を指定の形に作り直す。`.husky/_/pre-push` はいつも実行できる。
#
# @param $1 `core.hooksPath` の値 / $2 `harness/githooks/pre-push` の実行権
# @returns 知らない実行権・作れなかった形なら 0 以外
prepare_repo() {
  local repo="$work/repo"
  rm -rf "$repo"
  git init -q "$repo" &&
    git -C "$repo" config core.hooksPath "$1" &&
    mkdir -p "$repo/harness/githooks" "$repo/.husky/_" &&
    printf '#!/bin/sh\n' >"$repo/harness/githooks/pre-push" &&
    printf '#!/bin/sh\n' >"$repo/.husky/_/pre-push" &&
    chmod +x "$repo/.husky/_/pre-push" || return 1
  case "$2" in
    executable) chmod +x "$repo/harness/githooks/pre-push" ;;
    non-executable) ;;
    *) return 1 ;;
  esac
}

# Step 7 の `hooks-wired` を出すコマンドを `repo` で走らせ、標準出力を書く。
#
# @returns 標準出力。空なら `silent`、手順書からコマンドを取り出せなければ `error(...)`
wired_check_output() {
  local command output
  command="$(shell_block_lines '## Step 7:' | grep -F hooks-wired)" || { printf 'error(コマンドを取り出せない)'; return 0; }
  output="$(cd "$work/repo" && bash -c "$command" </dev/null 2>/dev/null)"
  printf '%s' "${output:-silent}"
}

# 手順書のコードブロックに、`set-hooks-path.sh` を走らせる行があるかを書く。
#
# @returns コメントの外に名前が出る行があれば `present`、無ければ `absent`。コードブロックを取り出せなければ `error(...)`
overwriting_step_state() {
  local lines
  lines="$(shell_block_lines '')"
  [ -n "$lines" ] || { printf 'error(コードブロックを取り出せない)'; return 0; }
  grep -qE '^[^#]*set-hooks-path\.sh' <<<"$lines" && { printf 'present'; return 0; }
  printf 'absent'
}

cases_before=$cases_reported
while IFS='|' read -r expected hooks_path permission label; do
  prepare_repo "$hooks_path" "$permission" ||
    { report_case "$expected" "error(形を作れない: $hooks_path $permission)" "$label"; continue; }
  report_case "$expected" "$(wired_check_output)" "$label"
done <<'CASES'
hooks-wired|harness/githooks|executable|置き場が harness/githooks で pre-push が実行できれば、配線できたと出す
silent|.husky/_|executable|別の置き場(husky)に向いていれば、pre-push が実行できても配線できたと出さない
silent|harness/githooks|non-executable|harness/githooks に向いていても、pre-push に実行権が無ければ配線できたと出さない
CASES
report_cases_ran CASES "$cases_before"

report_case absent "$(overwriting_step_state)" "手順書のコードブロックは、置き場を上書きする set-hooks-path.sh を走らせない"

exit "$cases_failed"

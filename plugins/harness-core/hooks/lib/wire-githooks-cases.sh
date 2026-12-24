#!/usr/bin/env bash
#
# push 前検査の配線の判定表。一時ディレクトリにリポジトリの形を作り、`wire-githooks.sh` へ SessionStart の入力を流すか、
# `harness-init` の手順書が配線に使うコマンドを走らせて、`見るもの` の列が指すものを 1 ケースにつき 1 つ見る。
#
# 使い方: bash plugins/harness-core/hooks/lib/wire-githooks-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら判定が変わっている。
#
# 表の 1 行は `見るもの|期待|リポジトリの形|起動する場所|走らせ方|ケース名`。
#   見るもの: `path`(走らせた後の `repo` の値。無ければ `unset`、空なら `empty`)・`other-path`(環境変数が指す
#             別のリポジトリの値)・`notice`(通知の種類。`notice_kind`)・`script`(配線のスクリプトが走ったか。
#             `script_run_state`。`marking-script` の形でだけ使う)
#   リポジトリの形: `prepare_repo`。配線のスクリプトは `scaffold/templates/` の写しを使う
#   起動する場所: 一時ディレクトリからの相対パス。`.` は `repo` を直下に持つ、リポジトリでない親ディレクトリ。
#             `@@` は改行に置き換わる
#   走らせ方: フックを走らせる環境(`run_hook`)か、フックの代わりに手順書のコマンドを走らせる `harness-init`
#             (`run_init_wiring`。`path` でだけ使う)
set -uo pipefail

lib_dir="$(cd "$(dirname "$0")" && pwd)"
source "$lib_dir/case-table.sh"

hook="$lib_dir/../wire-githooks.sh"
wiring_script="$lib_dir/../../scaffold/templates/harness/githooks/set-hooks-path.sh"
plugin_root="$(cd "$lib_dir/../.." && pwd)"
init_skill="$plugin_root/skills/harness-init/SKILL.md"

# 呼び出し元の git の環境と、この環境の global / system の設定を外す(pre-push から走ると GIT_DIR が渡る)。
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_TEMPLATE_DIR
work="$(mktemp -d)" || exit 1
trap 'rm -rf "${work:?}"' EXIT

# 一時ディレクトリがリポジトリの中にあると、リポジトリでない形のケースが外側の `core.hooksPath` を読み書きする。
if git -C "$work" rev-parse --git-dir >/dev/null 2>&1; then
  printf 'NG   一時ディレクトリ(%s)が git リポジトリの中にある。TMPDIR をリポジトリの外へ向けて走らせ直す\n' "$work"
  exit 1
fi
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$work/global"

# git だけが無い PATH。
no_git_bin="$work/no-git-bin"
mkdir "$no_git_bin"
for tool in bash cat; do ln -s "$(command -v "$tool")" "$no_git_bin/$tool"; done

# @param $1 配線のスクリプトを置くリポジトリのパス
place_wiring_script() {
  mkdir -p "$1/harness/githooks" "$1/sub"
  cp "$wiring_script" "$1/harness/githooks/set-hooks-path.sh"
}

# @param $1 置くファイルのパス
place_executable() {
  mkdir -p "$(dirname "$1")"
  printf '#!/bin/sh\nexit 0\n' >"$1"
  chmod +x "$1"
}

# `repo` のコミットを 1 つ作り、リンクした worktree を `linked` に置く。
place_linked_worktree() {
  git -C "$work/repo" add harness
  git -C "$work/repo" -c user.name=cases -c user.email=cases@example.invalid -c commit.gpgsign=false commit -q -m a
  git -C "$work/repo" worktree add -q "$work/linked"
}

# `repo` を指定の形に、`other` を何も設定していない別のリポジトリに作り直す。
#
# @param $1 リポジトリの形
# @returns 知らない形・作れなかった形なら 0 以外
prepare_repo() {
  local repo="$work/repo"
  rm -rf "$repo" "$work/linked" "$work/other"
  : >"$GIT_CONFIG_GLOBAL"
  mkdir "$repo"
  git init -q "$work/other"
  if [ "$1" = not-repo ]; then
    place_wiring_script "$repo"
    return 0
  fi
  git init -q "$repo"
  rm -rf "$repo/.git/hooks"
  mkdir "$repo/.git/hooks"
  [ "$1" = no-script ] && { mkdir "$repo/sub"; return 0; }
  place_wiring_script "$repo"
  case "$1" in
    fresh) ;;
    sample-only) place_executable "$repo/.git/hooks/pre-push.sample" ;;
    backup-only) place_executable "$repo/.git/hooks/pre-push.bak" ;;
    folder-only) mkdir "$repo/.git/hooks/scripts" ;;
    non-executable) printf 'x\n' >"$repo/.git/hooks/pre-push" ;;
    default-hook) place_executable "$repo/.git/hooks/post-checkout" ;;
    local:*) git -C "$repo" config core.hooksPath "${1#local:}" ;;
    absolute) git -C "$repo" config core.hooksPath "$repo/harness/githooks" ;;
    symlink) ln -s harness/githooks "$repo/hooks-link" && git -C "$repo" config core.hooksPath hooks-link ;;
    global:*) git config --global core.hooksPath "${1#global:}" ;;
    no-op-script) printf 'exit 0\n' >"$repo/harness/githooks/set-hooks-path.sh" ;;
    failing-script) printf 'echo "a\\"b"\nexit 3\n' >"$repo/harness/githooks/set-hooks-path.sh" ;;
    marking-script) printf ': >script-ran\n' >"$repo/harness/githooks/set-hooks-path.sh" ;;
    broken-child) place_wiring_script "$repo/child" && mkdir "$repo/child/.git" ;;
    newline-child) git init -q "$repo/child"$'\n' && place_wiring_script "$repo/child"$'\n' ;;
    linked) place_linked_worktree ;;
    linked-default-hook) place_linked_worktree && place_executable "$repo/.git/hooks/post-checkout" ;;
    *) return 1 ;;
  esac
}

# 環境を変えてフックを走らせ、フックの標準出力を書く。
#
# @param $1 環境。`plain`(そのまま)・`no-git`(PATH に git が無い)・`foreign-git`(GIT_DIR・GIT_WORK_TREE・
#           GIT_COMMON_DIR が `other` を指す)・`foreign-work-tree`(GIT_WORK_TREE だけが `other` を指す)・
#           `foreign-config`(GIT_CONFIG が `other` の設定ファイルを指す)・`env-hooks-path`(環境変数で渡した
#           `core.hooksPath` が別の置き場を指す)・`other-owner`(git が所有者違いとみなして拒む)
# @param $2 `CLAUDE_PROJECT_DIR` に渡すパス
# @returns フックの終了コード。知らない環境ならフックを走らせずに 64
run_hook() {
  local assignments=("CLAUDE_PROJECT_DIR=$2")
  case "$1" in
    plain) ;;
    no-git) assignments+=("PATH=$no_git_bin") ;;
    foreign-git)
      assignments+=("GIT_DIR=$work/other/.git" "GIT_WORK_TREE=$work/other" "GIT_COMMON_DIR=$work/other/.git")
      ;;
    foreign-work-tree) assignments+=("GIT_WORK_TREE=$work/other") ;;
    foreign-config) assignments+=("GIT_CONFIG=$work/other/.git/config") ;;
    env-hooks-path)
      assignments+=("GIT_CONFIG_COUNT=1" "GIT_CONFIG_KEY_0=core.hooksPath" "GIT_CONFIG_VALUE_0=/opt/hooks")
      ;;
    other-owner) assignments+=("GIT_TEST_ASSUME_DIFFERENT_OWNER=1") ;;
    *) return 64 ;;
  esac
  printf '{"hook_event_name":"SessionStart"}' | (cd "$work" && env "${assignments[@]}" bash "$hook" 2>/dev/null)
}

# `harness-init` の手順書の Step 7 にある bash のコードブロックから、push 前検査を走らせる行より前のコマンドをすべて書く。
#
# @returns 手順書を読めないか、push 前検査を走らせる行が無ければ 0 以外
init_wiring_commands() {
  awk '
    /^## / { in_step = /^## Step 7:/; next }
    !in_step { next }
    /^ *```/ { in_bash = /^ *```bash$/; next }
    !in_bash { next }
    /^ *bash harness\/githooks\/pre-push/ { reached_pre_push = 1; exit }
    { print }
    END { exit !reached_pre_push }
  ' "$init_skill"
}

# `init_wiring_commands` のコマンドを走らせる。`CLAUDE_PROJECT_DIR` には `other` を渡す(手順書のコマンドが、
# セッションの値ではなくいまのリポジトリを見ることを確かめるため)。
#
# @param $1 走らせる場所のパス
# @returns コマンドを取り出せないか空なら、何も走らせずに 64。走らせたら、コマンドの終了コードによらず 0
run_init_wiring() {
  local commands
  commands="$(init_wiring_commands)" && [ -n "$commands" ] || return 64
  (cd "$1" && env "CLAUDE_PROJECT_DIR=$work/other" "CLAUDE_PLUGIN_ROOT=$plugin_root" bash -c "$commands" </dev/null 2>/dev/null)
  return 0
}

# 指定の走らせ方で走らせ、標準出力を書く。
#
# @param $1 走らせ方 / $2 起動する場所のパス
# @returns `run_init_wiring` か `run_hook` の終了コード
run_wiring() {
  [ "$1" = harness-init ] && { run_init_wiring "$2"; return; }
  run_hook "$1" "$2"
}

# 走らせた後に効いている `core.hooksPath` を書く。
#
# @param $1 リポジトリのパス / $2 `run_wiring` の終了コード
# @returns 値。無ければ `unset`、空なら `empty`、`run_wiring` が 0 で終わっていなければ `error(...)`
effective_hooks_path() {
  local value
  [ "$2" -eq 0 ] || { printf 'error(exit=%s)' "$2"; return 0; }
  value="$(git -C "$1" config --get core.hooksPath)" || { printf 'unset'; return 0; }
  printf '%s' "${value:-empty}"
}

# 配線のスクリプトが走ったかを、`marking-script` の形のスクリプトが残す印で見て書く。
#
# @param $1 リポジトリのパス / $2 フックの終了コード
# @returns `ran` か `not-ran`。フックが 0 で終わっていなければ `error(...)`
script_run_state() {
  [ "$2" -eq 0 ] || { printf 'error(exit=%s)' "$2"; return 0; }
  [ -e "$1/script-ran" ] && { printf 'ran'; return 0; }
  printf 'not-ran'
}

# 通知の種類を書く。
#
# @param $1 フックの標準出力 / $2 フックの終了コード
# @returns `silent`(何も出さない)・`other-hooks`(別の置き場か、フックを切る指定が効いている)・`unwired`(向けられなかった)・
#          `sibling-repos`(リポジトリを並べた親ディレクトリの起動)、どれか 1 つに決まらなければ `error(...)`
notice_kind() {
  [ "$2" -eq 0 ] || { printf 'error(exit=%s)' "$2"; return 0; }
  [ -n "$1" ] || { printf 'silent'; return 0; }
  printf '%s' "$1" | python3 -I -c '
import json, sys
try:
    output = json.loads(sys.stdin.buffer.read().decode("utf-8"))["hookSpecificOutput"]
    event, text = output["hookEventName"], output["additionalContext"]
except Exception as error:
    raise SystemExit(print("error(json: %s)" % type(error).__name__))
kinds = {
    "別の git フックの置き場": "other-hooks",
    "向けられなかった": "unwired",
    "リポジトリを並べた親ディレクトリ": "sibling-repos",
}
matched = [kind for phrase, kind in kinds.items() if phrase in text]
is_known_notice = event == "SessionStart" and len(matched) == 1
print(matched[0] if is_known_notice else "error(event=%s kinds=%s)" % (event, len(matched)))
' 2>&1
}

cases_before=$cases_reported
while IFS='|' read -r aspect expected shape start runner label; do
  prepare_repo "$shape" || { report_case "$expected" "error(形を作れない: $shape)" "$label"; continue; }
  output="$(run_wiring "$runner" "$work/${start//@@/$'\n'}")"
  status=$?
  case "$aspect" in
    path) got="$(effective_hooks_path "$work/repo" "$status")" ;;
    other-path) got="$(effective_hooks_path "$work/other" "$status")" ;;
    script) got="$(script_run_state "$work/repo" "$status")" ;;
    notice) got="$(notice_kind "$output" "$status")" ;;
    *) got="error(aspect=$aspect)" ;;
  esac
  report_case "$expected" "$got" "$label"
done <<'CASES'
path|harness/githooks|fresh|repo|plain|クローンし直したリポジトリ(core.hooksPath が無い)では harness/githooks へ向ける
path|harness/githooks|sample-only|repo|plain|既定の置き場に .sample しか無ければ向ける
path|harness/githooks|non-executable|repo|plain|既定の置き場のフックが実行できなければ(git も走らせない)向ける
path|harness/githooks|fresh|repo/sub|plain|サブディレクトリから起動しても向ける
path|harness/githooks|linked|linked|plain|リンクした worktree から起動しても、共有の設定に相対パスで向ける
notice|unwired|no-op-script|repo|plain|スクリプトが 0 で終わっても向いていなければ、向けられなかったと知らせる
notice|unwired|failing-script|repo|plain|スクリプトが引用符を含む出力を出して落ちても、壊れない JSON で知らせる
notice|unwired|fresh|repo|no-git|git の無い環境では、向けられなかったと知らせる
notice|other-hooks|local:.husky/_|repo|plain|別の値(husky)が local にあれば知らせる
notice|other-hooks|global:/opt/hooks|repo|plain|別の値が global にあれば知らせる
notice|other-hooks|local:|repo|plain|空の値(フックを切る指定)があれば知らせる
notice|other-hooks|default-hook|repo|plain|既定の置き場に動くフックがあれば知らせる
path|.husky/_|local:.husky/_|repo|plain|別の値(husky)が local にあれば上書きしない
path|/opt/hooks|global:/opt/hooks|repo|plain|別の値が global にあれば local に書いて隠さない
path|empty|local:|repo|plain|空の値(フックを切る指定)は上書きしない
path|unset|default-hook|repo|plain|既定の置き場に動くフックがあれば向けない
path|unset|no-script|repo|plain|配線のスクリプトが無いリポジトリでは向けない
notice|silent|no-script|repo|plain|配線のスクリプトが無いリポジトリでは何も知らせない
notice|silent|not-repo|repo|plain|git のリポジトリでない場所では何も知らせない
notice|silent|fresh|repo|plain|向けられたときは何も知らせない
notice|silent|local:harness/githooks|repo|plain|既に向いていれば何も知らせない
notice|silent|absolute|repo|plain|絶対パスで向いていても、向いているとみなす
notice|silent|symlink|repo|plain|symlink 越しに向いていても、向いているとみなす
path|harness/githooks|fresh|repo|foreign-git|別のリポジトリを指す GIT_DIR があっても、開いたリポジトリを向ける
other-path|unset|fresh|repo|foreign-git|別のリポジトリを指す GIT_DIR があっても、その別のリポジトリの設定は変えない
notice|unwired|fresh|repo/sub|no-git|git の無い環境では、サブディレクトリから起動しても知らせる
path|harness/githooks|backup-only|repo|plain|控え(pre-push.bak)しか無ければ向ける
notice|other-hooks|linked-default-hook|linked|plain|共有の既定の置き場に動くフックがあれば、リンクした worktree から起動しても知らせる
path|harness/githooks|folder-only|repo|plain|既定の置き場にフォルダしか無ければ向ける
notice|sibling-repos|fresh|.|plain|push 前検査を持つリポジトリを並べた親ディレクトリで起動すると、配線していないと知らせる
path|unset|fresh|.|plain|同じ起動で、並んだリポジトリの設定は変えない
script|ran|marking-script|repo|plain|向いていないリポジトリでは、配線のスクリプトを走らせる
script|not-ran|marking-script|repo|other-owner|git が所有者違いで拒むリポジトリでは、配線のスクリプトを走らせない
notice|unwired|global:/opt/hooks|repo|other-owner|git が所有者違いで拒むリポジトリでは、別の値が global にあっても、向けられなかったほうを知らせる
path|unset|broken-child|repo/child|plain|壊れた .git を持つフォルダで起動しても、外側のリポジトリの設定は変えない
notice|other-hooks|fresh|repo|env-hooks-path|別の値が環境変数で渡されていれば知らせる
path|harness/githooks|fresh|repo|foreign-work-tree|別のリポジトリを指す GIT_WORK_TREE だけが渡されても、開いたリポジトリを向ける
path|harness/githooks|fresh|repo|foreign-config|別の設定ファイルを指す GIT_CONFIG があっても、開いたリポジトリを向ける
path|unset|newline-child|repo/child@@|plain|名前の末尾が改行のリポジトリで起動しても、外側のリポジトリの設定は変えない
path|.husky/_|local:.husky/_|repo|harness-init|harness-init は、別の値(husky)が local にあれば上書きしない
path|unset|default-hook|repo|harness-init|harness-init は、既定の置き場に動くフックがあれば向けない
path|/opt/hooks|global:/opt/hooks|repo|harness-init|harness-init は、別の値が global にあれば local に書いて隠さない
path|harness/githooks|fresh|repo|harness-init|harness-init は、別のフックが無ければ harness/githooks へ向ける
CASES
report_cases_ran CASES "$cases_before"

exit "$cases_failed"

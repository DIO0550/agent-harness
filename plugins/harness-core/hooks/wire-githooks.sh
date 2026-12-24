#!/usr/bin/env bash
#
# push 前検査の配線: harness/githooks/set-hooks-path.sh を持つリポジトリで `core.hooksPath` が向いていなければ、
# それを走らせて harness/githooks へ向ける SessionStart フック。
#
# 別のフックの置き場が既に効いているとき(`core.hooksPath` に空の値を含む別の値がある・既定の置き場に動くフックがある)は
# 上書きせずに知らせる。向けられなかったときと、そういうリポジトリを直下に並べた親ディレクトリで起動したとき
# (何も走らせない)も知らせる。それ以外は何も出さない。
#
# `harness-init` の Step 7 も、同じ判定で配線するためにこれを走らせる。
#
# 既存の設定を見る判定を set-hooks-path.sh に置かないのは、書き出し済みのリポジトリが持つ版は無条件に上書きするから。
#
# JSON を jq 無しで組む(session-url-notice.sh と同じ理由)ので、通知に設定の値・パス・スクリプトの出力を埋めない。
set -uo pipefail

cat >/dev/null

# GIT_DIR・GIT_COMMON_DIR・GIT_CONFIG が環境にあると、開いたリポジトリではなくその指す先の設定を読み書きする。
# GIT_WORK_TREE があると、git の答えるルートがその値になる(`is_git_toplevel` が偽になり、向けられない)。
# `git rev-parse --local-env-vars` の一覧でまとめて外さないのは、GIT_CONFIG_COUNT も消えて、環境変数で渡された
# `core.hooksPath` を見落とすから。
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_CONFIG

githooks_dir=harness/githooks
wiring_script="$githooks_dir/set-hooks-path.sh"

# いまの場所から親へ、`.git` を持つ最初のディレクトリまで移る。git に聞かないのは、git が無い・所有者が違うときも
# 「向けられなかった」を知らせるため。パスを文字列で切り出さないのは、`$( )` が名前の末尾の改行を落とし、親を見つけるから。
#
# @returns 移れたら 0。`/` まで無いか、親へ移れなければ、上った先に居るまま 1
ascend_to_repo_root() {
  until [ -e .git ]; do
    [ / -ef . ] && return 1
    cd -P .. || return 1
  done
}

# いまの場所を、git もリポジトリのルートとみなすかを返す。所有者の違いで git が拒むリポジトリと、`.git` が壊れていて
# git が外側のリポジトリを答える場所では偽になる。名前の末尾が改行のルートも、`$( )` が改行を落とすので偽になる。
is_git_toplevel() {
  local toplevel
  toplevel="$(git rev-parse --show-toplevel 2>/dev/null)" && [ "$toplevel" -ef . ]
}

# 直下に、配線のスクリプトを持つディレクトリがあるかを返す。
has_wirable_children() {
  local script
  for script in */"$wiring_script"; do
    [ -f "$script" ] && return 0
  done
  return 1
}

# いま効いているフックの置き場が harness/githooks かを返す。綴りではなく実体で比べる(絶対パス・symlink も同じとみなす)。
is_wired() {
  local hooks_dir
  hooks_dir="$(git rev-parse --git-path hooks 2>/dev/null)" && [ "$hooks_dir" -ef "$githooks_dir" ]
}

# git が走らせうるフックかを返す。git のフックの名前は `.` を含まないので、含むもの(`.sample`・控え)は数えない。
#
# @param $1 フックの置き場にあるもののパス
is_active_hook() {
  local name="${1##*/}"
  [[ "$name" != *.* ]] && [ -f "$1" ] && [ -x "$1" ]
}

# 別のフックの置き場が効いているかを返す。`core.hooksPath` は値の来た場所を問わず、空の値も含めて「ある」とみなす
# (空はフックを切る指定で、local へ書くと global の指定も隠れるため)。
has_other_hooks() {
  local hooks_dir hook
  git config --get core.hooksPath >/dev/null 2>&1 && return 0
  hooks_dir="$(git rev-parse --git-path hooks 2>/dev/null)" || return 1
  for hook in "$hooks_dir"/*; do
    is_active_hook "$hook" && return 0
  done
  return 1
}

# @param $1 通知の本文(二重引用符・バックスラッシュ・生の改行を含まないもの)
notify() {
  cat <<JSON
{
  "hookSpecificOutput": {
    "hookEventName": "SessionStart",
    "additionalContext": "$1"
  }
}
JSON
}

cd -P "${CLAUDE_PROJECT_DIR:-.}" 2>/dev/null || exit 0
start_dir="$PWD"
if ! ascend_to_repo_root; then
  cd "$start_dir" && has_wirable_children &&
    notify "リポジトリを並べた親ディレクトリで始まったセッションなので、直下のリポジトリの core.hooksPath を harness/githooks へ向けていない(既に向いているかは見ていない)。直下のリポジトリから push するなら、そのルートで git config --show-origin --get core.hooksPath を見て、harness/githooks でなければ push の前に bash harness/githooks/pre-push を手で走らせること。向けるなら、別のフックが効いていれば止まることを利用者に確かめてから、そのルートで bash harness/githooks/set-hooks-path.sh を走らせる。"
  exit 0
fi
[ -f "$wiring_script" ] || exit 0

is_wired && exit 0

if is_git_toplevel && has_other_hooks; then
  notify "このリポジトリでは別の git フックの置き場か、フックを切る指定(空の値)が効いているため、core.hooksPath を harness/githooks へ向けていない(置き場は git rev-parse --git-path hooks、設定の値と出どころは git config --show-origin --get core.hooksPath で見る)。そこから harness/githooks/pre-push を呼んでいなければ push 前検査は走らないので、push の前に、リポジトリのルートで bash harness/githooks/pre-push を手で走らせること。向け直すなら、今の設定を変えてよいかを利用者に確かめてから、リポジトリのルートで bash harness/githooks/set-hooks-path.sh を走らせる。"
  exit 0
fi

is_git_toplevel && bash "$wiring_script" </dev/null >/dev/null 2>&1
is_wired && exit 0

notify "core.hooksPath を harness/githooks へ向けられなかったので、push 前検査は自動では走らない。まずリポジトリのルートで git status を見ること。所有者の違い(dubious ownership)で止まっていれば、リポジトリのスクリプトは走らせずに利用者に確かめる。それ以外なら、push の前に bash harness/githooks/pre-push を手で走らせ、原因は bash harness/githooks/set-hooks-path.sh の出力で見る。"
exit 0

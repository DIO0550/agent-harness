#!/usr/bin/env bash
#
# 呼び出し元から git の環境変数が渡っても判定表が別のリポジトリに触らないことと、走らせる人の git の設定が `fixture_git` に効かない
# ことの判定表。
#
# 使い方: bash harness/githooks/inherited-git-env-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。版の上げ忘れか第 1 工程のテストの照合の判定表の行が `NG` なら、`got` で読み分ける。
#   `変わった` がある       判定表が、渡されたリポジトリを書き換えている
#   `exit=1 変わらない`     書き換えてはいない。その行が渡している判定表を単体で走らせて、落ちた行を見る
set -uo pipefail

repo_root="$(cd "$(dirname "$0")/../.." && pwd)"

# case-table.sh が外すことを確かめる表なので、リポジトリに固有の環境変数は、それに頼らず自分で外す。頼ると、壊れたときに囮の `git init` が本物に当たる。
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars)
# shellcheck source=../../plugins/harness-core/hooks/lib/case-table.sh
. "$repo_root/plugins/harness-core/hooks/lib/case-table.sh" || exit 1

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=cases GIT_AUTHOR_EMAIL=cases@example.invalid
export GIT_COMMITTER_NAME=cases GIT_COMMITTER_EMAIL=cases@example.invalid

work="$(mktemp -d)" || exit 1
trap 'rm -rf -- "${work:?}"' EXIT

# linked worktree を 1 つ持つ囮のリポジトリと、変わったかを比べるための写し。
decoy="$work/decoy"
{ git init -q "$decoy" && git -C "$decoy" commit -q --allow-empty -m base &&
  git -C "$decoy" worktree add -q "$work/linked" -b linked && cp -a "$decoy" "$work/before"; } || exit 1

# 囮の linked worktree から push したときの環境で判定表を走らせる。
#
# @param $1 判定表のパス(リポジトリルートからの相対パス)
# @returns `exit=<終了コード> 変わらない` / `exit=<終了コード> 変わった`(囮が前の写しと違えば「変わった」)
table_result() {
  local status changed=変わらない
  (cd "$work/linked" && GIT_DIR="$decoy/.git/worktrees/linked" bash "$repo_root/$1" >/dev/null 2>&1)
  status=$?
  diff -r "$work/before" "$decoy" >/dev/null 2>&1 || changed=変わった
  printf 'exit=%s %s' "$status" "$changed"
}

report_case "exit=0 変わらない" "$(table_result .github/scripts/check-plugin-version-bump-cases.sh)" \
  "linked worktree の GIT_DIR が渡っても、版の上げ忘れの判定表は渡されたリポジトリを変えず、すべて期待どおりになる"

report_case "exit=0 変わらない" "$(table_result .github/scripts/check-first-stage-tests-cases.sh)" \
  "linked worktree の GIT_DIR が渡っても、第 1 工程のテストの照合の判定表は渡されたリポジトリを変えず、すべて期待どおりになる"

# リポジトリに固有の git の環境変数すべてと、固有ではない `GIT_TEMPLATE_DIR`・`GIT_CEILING_DIRECTORIES` に値を入れて case-table.sh を
# source する。`GIT_CEILING_DIRECTORIES` は、渡した値が届いていることを見る対照。
#
# @returns source した後に残っている、渡した変数の名前(`,` 区切り)
remaining_git_variables() {
  local names assignments
  names="$(git rev-parse --local-env-vars)"$'\nGIT_TEMPLATE_DIR\nGIT_CEILING_DIRECTORIES'
  mapfile -t assignments < <(printf '%s\n' "$names" | sed 's/$/=inherited/')
  # shellcheck disable=SC2016
  env "${assignments[@]}" bash -c '. "$1"; env' _ "$repo_root/plugins/harness-core/hooks/lib/case-table.sh" |
    cut -d= -f1 | grep -Fx -- "$names" | paste -sd, -
}

report_case "GIT_CEILING_DIRECTORIES" "$(remaining_git_variables)" \
  "case-table.sh を source すると、git がリポジトリに固有とする環境変数と GIT_TEMPLATE_DIR は 1 つも残らず、対照の GIT_CEILING_DIRECTORIES は残る"

# 落ちる pre-commit を持つ template を global と system の両方の設定で渡し、`fixture_git` で commit を 1 つ作る。
#
# @returns commit した人の `名前 <メール>`。commit できなければ空
committer_under_user_config() {
  local template="$work/template" config="$work/user.config" repo="$work/fixture"
  mkdir -p "$template/hooks" "$repo" && printf '#!/bin/sh\nexit 1\n' >"$template/hooks/pre-commit" &&
    chmod +x "$template/hooks/pre-commit" && git config -f "$config" init.templateDir "$template" || return 1
  (
    unset GIT_CONFIG_NOSYSTEM GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL
    export GIT_CONFIG_GLOBAL="$config" GIT_CONFIG_SYSTEM="$config"
    fixture_git "$repo" init -q && fixture_git "$repo" commit -q --allow-empty -m a &&
      fixture_git "$repo" log -1 --format='%cn <%ce>'
  )
}

report_case "case-table <case-table@example.invalid>" "$(committer_under_user_config)" \
  "走らせる人の global と system の設定が落ちる pre-commit の template を指していても、fixture_git は case-table の名前で commit できる"

# 判定表が case-table.sh を source する行の形。grep と awk の両方に渡すので、`\` を使わずに書く。
# `|| exit 1` まで求めるのは、判定表は `set -e` を使わず、source に失敗しても git の環境変数が残ったまま先へ進むため。
source_line='^(source|[.]) .*/case-table[.]sh" [|][|] exit 1$'

# 見る判定表のパス。git で引くと、まだ追跡していない表を見落とす。
# `worktrees` を除くのは、`.claude/worktrees/` に作った worktree の同じ表まで拾うため。`plugins/harness-core/scaffold/templates/` の
# 下を除くのは、harness-init が書き出す写しで、原本のほうを見ているため。ほかの場所の `templates` は見落とさないよう、パスで除く。
mapfile -t tables < <(cd "$repo_root" && grep -rl '' --include='*-cases.sh' --exclude-dir=.git --exclude-dir=worktrees . |
  grep -v '^\./plugins/harness-core/scaffold/templates/' | sed 's|^\./||' | LC_ALL=C sort)

# case-table.sh を `|| exit 1` 付きで source しない判定表のパスを並べる。
unsourced_tables() {
  (cd "$repo_root" && grep -LE -- "$source_line" "${tables[@]}") | paste -sd' ' -
}

report_case ".github/scripts/check-first-stage-tests-cases.sh .github/scripts/check-pr-closing-issue-cases.sh .github/scripts/comment-duplicate-issue-pr-cases.sh harness/records/count-cases.sh" \
  "$(unsourced_tables)" "case-table.sh を \`|| exit 1\` 付きで source しない判定表は、書き出し先へ写す 4 本だけ"

# case-table.sh を source する前に git を打つ判定表のパスを並べる。source しない表はファイル全体を見る。コメントだけの行は見ない。
# 文字列の中の「git 」も拾う(見落とすより、余分に落ちるほうへ倒す)。
tables_running_git_unsourced() {
  (cd "$repo_root" && awk -v source_line="$source_line" '
    FNR == 1 { sourced = 0 }
    $0 ~ source_line { sourced = 1 }
    sourced || /^[[:space:]]*#/ { next }
    /(^|[^[:alnum:]_.\/-])git[[:space:]]/ { print FILENAME }
  ' "${tables[@]}") | uniq | paste -sd' ' -
}

report_case ".github/scripts/check-first-stage-tests-cases.sh harness/githooks/inherited-git-env-cases.sh" "$(tables_running_git_unsourced)" \
  "case-table.sh を source する前に git を打つ判定表は、環境変数を自分で外す 2 本だけ"

exit "$cases_failed"

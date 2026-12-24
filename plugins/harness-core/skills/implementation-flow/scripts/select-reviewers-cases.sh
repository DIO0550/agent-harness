#!/usr/bin/env bash
#
# `select-reviewers.sh` の判定表。ケースごとに一時の git リポジトリを組み、選ばれるエージェントと、
# 選べずに止まるときの理由が期待どおりかを 1 コマンドで確かめる。
#
# 使い方: bash plugins/harness-core/skills/implementation-flow/scripts/select-reviewers-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら判定が変わっている。
#
# 期待は、選べたら `<段>:<名前から -reviewer を除いた語>` を `,` で並べた 1 語、止まったら `stop:ok`(標準出力が空で、
# 理由に決めた語がある)。止まるはずが選べたら空、それ以外は `stop:理由が違う` / `error(…)`。「出力の全体と残りの行」の
# 3 件だけは、出力の行をそのまま並べたものか、行の有無を期待にする。
# 報告は `hooks/lib/case-table.sh` の `report_case` / `report_cases_ran` だけを使う。

# ケース名の中のバッククォートは Markdown の字句として書いている（展開させない）。
# shellcheck disable=SC2016
set -uo pipefail

scripts_dir="$(cd "$(dirname "$0")" && pwd)"
script="$scripts_dir/select-reviewers.sh"
# shellcheck source=../../../hooks/lib/case-table.sh
source "$scripts_dir/../../../hooks/lib/case-table.sh"

# 呼び出し元(pre-push)から渡った GIT_DIR などが、一時リポジトリへの git の操作に効かないよう外す。
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
# 走らせる人の global 設定(commit の署名・既定のブランチ名など)で一時リポジトリの組み方が変わらないようにする。
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=cases GIT_AUTHOR_EMAIL=cases@example.invalid
export GIT_COMMITTER_NAME=cases GIT_COMMITTER_EMAIL=cases@example.invalid

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

override=harness/flow/reviewer-conditions.txt

# main に commit を 1 つ持つ一時リポジトリを作って cd し、作業ブランチ br を切る。
#
# @param $1 main の commit に入れておく上書きの条件ファイルの中身(省くと上書きを置かない)
init_repo() {
  local repo
  repo="$(mktemp -d "$work/repo.XXXX")"
  cd "$repo" || exit 1
  git init -q -b main
  write_file base.txt
  [ $# -eq 0 ] || write_file "$override" "$1"
  commit_all base
  git checkout -qb br
}

# 親フォルダごとファイルを書く。
#
# @param $1 パス
# @param $2 中身(省くと `x`)。末尾に改行を足さない
write_file() {
  mkdir -p "$(dirname "$1")"
  printf '%s' "${2:-x}" >"$1"
}

# 作業ツリーの変更をすべて 1 commit にする。
#
# @param $1 commit のメッセージ
commit_all() {
  git add -A
  git commit -qm "$1"
}

# 渡したパスを 1 つずつ書いて 1 commit にする。
#
# @param $@ パス
change_files() {
  local path
  for path in "$@"; do
    write_file "$path" changed
  done
  commit_all change
}

# main を基準に選ばれたエージェントを 1 語にして書く。
#
# @returns `1:comment,2:test` の形。スクリプトが 0 以外で終わったら `error(exit=<終了コード>)`
selection() {
  local output status
  output="$(bash "$script" main 2>/dev/null)"
  status=$?
  if [ "$status" -ne 0 ]; then
    printf 'error(exit=%s)' "$status"
    return 0
  fi
  sed -n 's/^第 \([12]\) 段: \(.*\)-reviewer$/\1:\2/p' <<<"$output" | paste -sd, -
}

# スクリプトを走らせ、選べずに止まったかを書く。
#
# @param $1 理由に含むはずの語
# @param $2 走らせるスクリプト
# @param $@ 3 つ目からはスクリプトへ渡す引数
# @returns 止まり、標準出力が空で、理由に語があれば `stop:ok`。語が無ければ `stop:理由が違う`、標準出力があれば
#          `error(止まったのに標準出力がある)`、0 で終われば空、それ以外の終了は `error(exit=<終了コード>)`
stop_verdict() {
  local reason_word="$1" target="$2" output status
  shift 2
  output="$(bash "$target" "$@" 2>"$work/reason")"
  status=$?
  if [ "$status" -ne 2 ]; then
    [ "$status" -eq 0 ] || printf 'error(exit=%s)' "$status"
    return 0
  fi
  if [ -n "$output" ]; then
    printf 'error(止まったのに標準出力がある)'
    return 0
  fi
  if grep -qF -- "$reason_word" "$work/reason"; then
    printf 'stop:ok'
    return 0
  fi
  printf 'stop:理由が違う'
}

# --- 既定の条件: 1 つのファイルだけを変えたとき ---

before="$cases_reported"
while IFS='|' read -r expected path label; do
  init_repo
  change_files "$path"
  report_case "$expected" "$(selection)" "$label"
done <<'CASES'
1:comment|docs/a.md|普通の文書だけを変えたとき、記述の検証だけを呼ぶ
1:comment,1:code,2:test|src/a.unknown|知らない拡張子のファイルを変えたとき、コードとテストの検証も呼ぶ
1:comment,1:code,2:test|notes.txt|`.txt` を変えたとき、文書とみなさずコードとテストの検証も呼ぶ
1:comment,1:code|skills/x/SKILL.md|スキルの `.md` を変えたとき、コードの検証は呼びテストの検証は呼ばない
1:comment,1:code|p/skills/x/SKILL.md|入れ子のスキルの `.md` でも、コードの検証を呼ぶ
1:comment,1:code|plugins/p/agents/a.md|入れ子のエージェントの `.md` でも、コードの検証を呼ぶ
1:comment,1:code|harness/flow/x.md|`harness/` の `.md` でも、コードの検証を呼ぶ
1:comment,1:code|p/harness/x.md|入れ子の `harness/` の `.md` でも、コードの検証を呼ぶ
1:comment,1:code|.claude/x.md|`.claude/` の `.md` でも、コードの検証を呼ぶ
1:comment,1:code|AGENTS.md|`AGENTS.md` でも、コードの検証を呼ぶ
1:comment,1:code|CLAUDE.md|`CLAUDE.md` でも、コードの検証を呼ぶ
1:comment,1:code|sub/CLAUDE.md|入れ子の `CLAUDE.md` でも、コードの検証を呼ぶ
1:comment,1:code|rules/x/y.md|`rules/` の `.md` でも、コードの検証を呼ぶ
1:comment,1:code|p/rules/x.md|入れ子の `rules/` の `.md` でも、コードの検証を呼ぶ
1:comment,1:code|p/hooks/README.md|入れ子の `hooks/` の `.md` でも、コードの検証を呼ぶ
1:comment,1:code|.github/x.md|`.github/` の `.md` でも、コードの検証を呼ぶ
1:comment,1:code,1:ui,2:test|src/a/b/c/View.tsx|深いフォルダの `.tsx` を変えたとき、4 体とも呼ぶ
1:comment,1:code,1:ui,2:test|web/index.html|`.html` を変えたとき、4 体とも呼ぶ
1:comment,1:code,1:ui,2:test|web/style.css|`.css` を変えたとき、4 体とも呼ぶ
1:comment,1:code,1:ui,2:test|src/hooks/a.ts|`hooks/` の `.ts` を変えたとき、4 体とも呼ぶ
1:comment,1:code,1:ui,2:test|src/use-a.ts|`use-` で始まる `.ts` を変えたとき、4 体とも呼ぶ
1:comment,1:code,1:ui,2:test|src/useA.ts|`use` と大文字で始まる `.ts` を変えたとき、4 体とも呼ぶ
1:comment,1:code,2:test|src/user.ts|`use` に小文字が続く `.ts` を変えたとき、UI の検証は呼ばない
1:comment,1:code,2:test|use-cases/a.ts|`use-cases/` の `.ts` を変えたとき、UI の検証は呼ばない
1:comment,1:code,2:test|src/use-cases/a.ts|入れ子の `use-cases/` の `.ts` を変えたとき、UI の検証は呼ばない
1:comment,1:code,2:test|useCases/a.ts|`useCases/` の `.ts` を変えたとき、UI の検証は呼ばない
1:comment,1:code,2:test|src/useCases/a.ts|入れ子の `useCases/` の `.ts` を変えたとき、UI の検証は呼ばない
1:comment,1:code,1:ui,2:test|src/use-cases/View.tsx|`use-cases/` の中でも、`.tsx` を変えたときは 4 体とも呼ぶ
1:comment,1:code,2:test|hooks/x.sh|シェルのフックを変えたとき、UI の検証は呼ばない
1:comment|dir a/日本語 b.md|空白と日本語を含むパスの文書でも、記述の検証だけを呼ぶ
CASES
report_cases_ran "1 つのファイルだけを変えた表" "$before"

# --- 差分の取り方 ---

init_repo
git checkout -q main
write_file src/view.tsx "$(seq 1 50)"
commit_all "移す前のファイル"
git checkout -qB br
mkdir -p docs
git mv src/view.tsx docs/view.md
commit_all move
report_case 1:comment,1:code,1:ui,2:test "$(selection)" "\`.tsx\` を \`.md\` へ移したとき、移す前のパスで 4 体とも呼ぶ"

init_repo
change_files a.md b.rs
report_case 1:comment,1:code,2:test "$(selection)" "文書がコードより前に並ぶ差分で、文書がコードの検証を打ち消さない"

init_repo
change_files a.rs b.md
report_case 1:comment,1:code,2:test "$(selection)" "文書がコードより後に並ぶ差分で、文書がコードの検証を打ち消さない"

init_repo
change_files docs/a.md
git checkout -q main
change_files src/a.rs
git checkout -q br
report_case 1:comment "$(selection)" "基準の側が先へ進んでいても、その変更は差分に数えない"

init_repo
change_files src/view.tsx docs/a.md
git config diff.relative true
cd docs || exit 1
report_case 1:comment,1:code,1:ui,2:test "$(selection)" "利用者の設定(\`diff.relative\`)とサブフォルダからの起動で答えが変わらない"

init_repo
git checkout -q main
write_file .gitmodules $'[submodule "sub"]\n\tpath = sub\n\turl = ./sub\n\tignore = all\n'
git add .gitmodules
git update-index --add --cacheinfo "160000,$(printf '1%.0s' {1..40}),sub"
git commit -qm "サブモジュール"
git checkout -qB br
git update-index --cacheinfo "160000,$(printf '2%.0s' {1..40}),sub"
git commit -qm "サブモジュールの更新"
report_case 1:comment,1:code,2:test "$(selection)" "\`.gitmodules\` が \`ignore = all\` のサブモジュールの更新も、差分に数える"

init_repo
change_files HEAD
report_case 1:comment,1:code,2:test "$(selection)" "\`HEAD\` という名前のファイルがあっても、差分を取れる"

# --- 上書き ---

init_repo $'ui-reviewer views/*\n'
change_files views/a.md
report_case 1:comment,1:ui "$(selection)" "上書きで足した条件に当たると呼ぶ"

init_repo $'code-reviewer !*.rs\n'
change_files src/a.rs
report_case 1:comment,2:test "$(selection)" "上書きの \`!\` は、既定で呼ぶパスを外す"

init_repo $'ui-reviewer !x/*\nui-reviewer x/*\n'
change_files x/a.md
report_case 1:comment,1:ui "$(selection)" "上書きの中でも後の行が勝つ"

init_repo $'# 説明\r\n\r\nui-reviewer views/*\r\ncode-reviewer !views/*\r\ntest-reviewer !views/*'
change_files views/a.rs
report_case 1:comment,1:ui "$(selection)" "上書きにコメント・空行・CRLF があり末尾の改行が無くても、すべての行を読む"

before="$cases_reported"
while IFS='|' read -r broken_line label; do
  init_repo $'ui-reviewer views/*\n'"$broken_line"$'\n'
  change_files docs/a.md
  report_case stop:ok "$(stop_verdict "$override:2" "$script" main)" "上書きに${label}があると、行番号を出して止まる"
done <<'CASES'
security-reviewer *|知らないエージェントの行
comment-reviewer !*|`comment-reviewer` の行
ui-reviewer|glob の無い行
ui-reviewer !|`!` だけの行
ui-reviewer path *|列が 3 つある行
ui-reviewer /src/*|先頭が `/` の glob の行
ui-reviewer ./src/*|先頭が `./` の glob の行
ui-reviewer src/ui/|末尾が `/` の glob の行
ui-reviewer *.{ts,js}|`{` を含む glob の行
ui-reviewer !src/ui/|`!` を外すと末尾が `/` の glob の行
CASES
report_cases_ran "上書きの壊れた行の表" "$before"

init_repo
git checkout -q main
write_file "$override/x"
commit_all "上書きの場所にディレクトリ"
git checkout -qB br
change_files docs/a.md
report_case stop:ok "$(stop_verdict "$override" "$script" main)" "上書きがディレクトリなら止まる"

init_repo
git checkout -q main
mkdir -p harness/flow
ln -s missing "$override"
commit_all "上書きの場所に切れた symlink"
git checkout -qB br
change_files docs/a.md
report_case stop:ok "$(stop_verdict "$override" "$script" main)" "上書きが切れた symlink なら止まる"

# --- 選べずに止まる ---

init_repo
change_files docs/a.md
mkdir "$work/without-conditions"
cp "$script" "$work/without-conditions/"
report_case stop:ok "$(stop_verdict reviewer-conditions.txt "$work/without-conditions/select-reviewers.sh" main)" "既定の条件ファイルが無ければ止まる"

init_repo
report_case stop:ok "$(stop_verdict 差分が無い "$script" main)" "差分が空なら止まる"

init_repo
change_files docs/a.md
write_file new.rs
report_case stop:ok "$(stop_verdict コミットしていない "$script" main)" "未追跡ファイルがあれば止まる"

git config status.showUntrackedFiles no
report_case stop:ok "$(stop_verdict コミットしていない "$script" main)" "未追跡ファイルを見せない設定(\`status.showUntrackedFiles\`)でも、未追跡ファイルがあれば止まる"

init_repo
change_files docs/a.md
write_file base.txt edited
report_case stop:ok "$(stop_verdict コミットしていない "$script" main)" "コミットしていない変更があれば止まる"

init_repo
change_files docs/a.md
report_case stop:ok "$(stop_verdict no-such-base "$script" no-such-base)" "基準が無ければ止まる"
report_case stop:ok "$(stop_verdict 使い方 "$script")" "引数が無ければ止まる"
report_case stop:ok "$(stop_verdict 使い方 "$script" main br)" "引数が 2 つあれば止まる"

git checkout -q --orphan unrelated
commit_all unrelated
report_case stop:ok "$(stop_verdict "main との共通の祖先" "$script" main)" "基準と共通の祖先が無ければ止まる"

init_repo
change_files docs/a.md
git config diff.orderFile no-such-order
report_case stop:ok "$(stop_verdict "git diff が失敗した" "$script" main)" "git diff が失敗したら止まる(\`diff.orderFile\` の先が無い)"

init_repo
change_files docs/a.md
printf broken >.git/index
report_case stop:ok "$(stop_verdict "git status が失敗した" "$script" main)" "git status が失敗したら止まる(index が壊れている)"

cd "$work" || exit 1
report_case stop:ok "$(stop_verdict "git リポジトリ" "$script" main)" "git リポジトリの外なら止まる"

# --- 出力の全体と残りの行 ---

init_repo
change_files src/a.rs
report_case "第 1 段: comment-reviewer|第 1 段: code-reviewer|第 2 段: test-reviewer|呼ばない: ui-reviewer" \
  "$(bash "$script" main 2>/dev/null | paste -sd'|' -)" "出力は、4 体を 1 回ずつ並べた 4 行だけ"

init_repo
change_files docs/a.md
skipped="$(bash "$script" main 2>/dev/null | sed -n 's/^呼ばない: \(.*\)-reviewer$/\1/p' | LC_ALL=C sort | paste -sd, -)"
report_case code,test,ui "$skipped" "文書だけの差分で、呼ばない 3 体の名前がすべて \`呼ばない:\` に出る"

init_repo $'ui-reviewer views/*\n'
change_files docs/a.md
override_line=
if bash "$script" main 2>/dev/null | grep -qxF "上書き: $override"; then
  override_line=present
fi
report_case present "$override_line" "上書きを読んだら、読んだファイルを出力に書く"

exit "$cases_failed"

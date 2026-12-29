#!/usr/bin/env bash
#
# `check-plugin-version-bump.sh` の判定表。ケースごとに一時の git リポジトリを組み、
# 終了コードと出力の文が期待どおりかを 1 コマンドで確かめる。
#
# 使い方: bash .github/scripts/check-plugin-version-bump-cases.sh
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら判定が変わっている。
#
# 期待は終了コードを直した語で書く: `pass`(0) / `fail`(1) / `unchecked`(2)。それ以外は `error(exit=N)`。
# 行の形は `期待|出力に含む語|ケース名` で、含む語が空なら出力を見ない。
# 報告は `plugins/harness-core/hooks/lib/case-table.sh` の `report_case` / `report_cases_ran` だけを使う。
#
# 覆うのは「履歴の形 → 終了コードと出力の文」。CI の配線(`fetch-depth`・PR では `HEAD^1` が
# マージコミットの 1 つ目の親であること・main の push の `github.event.before`)は覆えないので、CI のログで確かめる。

# ケース名の中のバッククォートは Markdown の字句として書いている（展開させない）。
# shellcheck disable=SC2016
set -uo pipefail

scripts_dir="$(cd "$(dirname "$0")" && pwd)"
script="$scripts_dir/check-plugin-version-bump.sh"
# shellcheck source=../../plugins/harness-core/hooks/lib/case-table.sh
source "$scripts_dir/../../plugins/harness-core/hooks/lib/case-table.sh" || exit 1

# 走らせる人の global / system の設定(commit の署名・既定のブランチ名など)で一時リポジトリの組み方が変わらないようにする。
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=cases GIT_AUTHOR_EMAIL=cases@example.invalid
export GIT_COMMITTER_NAME=cases GIT_COMMITTER_EMAIL=cases@example.invalid

work="$(mktemp -d)" || exit 1
trap 'rm -rf "$work"' EXIT

manifest=plugins/harness-core/.claude-plugin/plugin.json

# 一時ディレクトリに base の commit を 1 つ持つリポジトリを作り、そこへ cd する。ブランチ名は main。
#
# @param $1 base の plugin.json に書く版(既定は 0.1.0)
init_repo() {
  local repo
  repo="$(mktemp -d "$work/repo.XXXX")" || exit 1
  cd "$repo" || exit 1
  git init -q -b main
  mkdir -p plugins/harness-core/.claude-plugin harness
  write_version "${1:-0.1.0}"
  echo a >plugins/harness-core/a.md
  echo h >harness/h.md
  commit_all base
}

# plugin.json を指定した版で書き直す。
#
# @param $1 書く版
write_version() {
  printf '{"name":"harness-core","version":"%s"}\n' "$1" >"$manifest"
}

# 作業ツリーの変更をすべて 1 commit にする。
#
# @param $1 commit のメッセージ
commit_all() {
  git add -A
  git commit -qm "$1"
}

# 今の main から作業ブランチ br を切る。
start_branch() {
  git checkout -qb br
}

# main の上に br をマージするマージコミット(PR の CI が checkout する形)を作り、そこへ移る。
checkout_merge_commit() {
  git checkout -q main
  git checkout -qb merge
  git merge -q --no-ff --no-edit br
}

# br を main へ rebase して fast-forward で積み(main の push の形)、積む前の main の先端を出す。
rebase_onto_main() {
  local before
  git checkout -q main
  before="$(git rev-parse HEAD)"
  git rebase -q main br
  git checkout -q main
  git merge -q --ff-only br
  printf '%s' "$before"
}

# 終了コードを表の期待の語へ直す。
#
# @param $1 終了コード
status_word() {
  case "$1" in
    0) printf 'pass' ;;
    1) printf 'fail' ;;
    2) printf 'unchecked' ;;
    *) printf 'error(exit=%s)' "$1" ;;
  esac
}

# 出力に含むはずの語が無いかを返す。含む語が空なら出力を見ないので、無いとは言わない。
#
# @param $1 スクリプトの出力
# @param $2 含むはずの語
# @returns 含む語があって出力に無ければ 0
output_lacks() {
  local output="$1" substring="$2"
  [ -n "$substring" ] || return 1
  ! grep -qF -- "$substring" <<<"$output"
}

# 今いるリポジトリでスクリプトを走らせ、1 件を `report_case` で報告する。
#
# @param $1 期待(`pass` / `fail` / `unchecked`)
# @param $2 出力に含むはずの語(空なら見ない)
# @param $3 ケース名
# @param $4… スクリプトへ渡す引数(base)
judge() {
  local expected="$1" substring="$2" label="$3" output status word
  shift 3
  output="$(bash "$script" "$@" 2>&1)"
  status=$?
  word="$(status_word "$status")"
  if [ "$word" != "$expected" ]; then
    report_case "$expected" "$word" "$label"
    return
  fi
  if output_lacks "$output" "$substring"; then
    word="$word(出力に「$substring」が無い)"
  fi
  report_case "$expected" "$word" "$label"
}

# 分岐の後に main がプラグインを変えて版を上げる(br へは戻らない)。
#
# @param $1 main が上げる版
advance_main_plugin() {
  git checkout -q main
  echo m >plugins/harness-core/m.md
  write_version "$1"
  commit_all main-plugin
}

reported_before="$cases_reported"

init_repo; start_branch
mkdir -p harness/records; echo r >harness/records/pr-1.md; commit_all record
judge pass '' '記録（`harness/records/pr-1.md` の追加）だけの差分は、版が同じでも通る' main

init_repo; start_branch
echo x >>harness/h.md; commit_all harness
judge pass '' '`harness/` だけを変えた差分は、版が同じでも通る' main

init_repo; start_branch
mkdir -p plugins/harness-core-old; echo o >plugins/harness-core-old/x; commit_all old
judge pass '' '`plugins/harness-core-old/` のように名前が `plugins/harness-core` で始まる別フォルダだけの変更は対象にしない' main

init_repo; start_branch
echo x >>plugins/harness-core/a.md; commit_all plugin
judge fail '版を上げていない' '`plugins/harness-core/` のファイルを変えて版が同じなら落とす' main

init_repo; start_branch
echo x >>plugins/harness-core/a.md; write_version 0.1.1; commit_all plugin
judge pass '0.1.0 から 0.1.1 へ上げた' 'patch を上げれば通り、上げた版を出す（0.1.0 → 0.1.1）' main

init_repo; start_branch
echo x >>plugins/harness-core/a.md; write_version 0.2.0; commit_all plugin
judge pass '' 'minor を上げれば通る（0.1.0 → 0.2.0）' main

init_repo; start_branch
echo x >>plugins/harness-core/a.md; write_version 1.0.0; commit_all plugin
judge pass '' 'major を上げれば通る（0.1.0 → 1.0.0）' main

init_repo; start_branch
write_version 0.1.1; commit_all version
judge pass '' 'plugin.json の版だけを上げた差分は通る' main

init_repo 0.1.9; start_branch
echo x >>plugins/harness-core/a.md; write_version 0.1.10; commit_all plugin
judge pass '' '版は数で比べる（0.1.9 → 0.1.10 は上げた）' main

init_repo; start_branch
echo x >>plugins/harness-core/a.md; write_version 0.0.9; commit_all plugin
judge fail '' '版を下げたら落とす（0.1.0 → 0.0.9）' main

init_repo 1.0.0; start_branch
echo x >>plugins/harness-core/a.md; write_version 0.9.0; commit_all plugin
judge fail '' '下の桁が上がっても上の桁が下がれば落とす（1.0.0 → 0.9.0）' main

init_repo; start_branch
git mv plugins/harness-core/a.md a.md; commit_all move-out
judge fail '' '`plugins/harness-core/` から外へ移しただけでも、版が同じなら落とす' main

init_repo; start_branch
echo x >>plugins/harness-core/a.md; echo '{"name":"harness-core"}' >"$manifest"; commit_all no-version
judge fail '版の形が X.Y.Z でない（無い）' '版を消したら、版の形が崩れたとして落とす' main

init_repo; start_branch
echo x >>plugins/harness-core/a.md; write_version 0.2; commit_all two-parts
judge fail '版の形が X.Y.Z でない（0.2）' '版が 2 要素（`0.2`）なら落とす' main

init_repo; start_branch
echo x >>plugins/harness-core/a.md; write_version v0.2.0; commit_all v-prefix
judge fail '版の形が X.Y.Z でない（v0.2.0）' '版に `v` が付いていたら落とす（`v0.2.0`）' main

init_repo; start_branch
echo x >>plugins/harness-core/a.md; write_version 0.2.0-rc.1; commit_all prerelease
judge fail '版の形が X.Y.Z でない（0.2.0-rc.1）' 'プレリリース付きの版は落とす（`0.2.0-rc.1`）' main

init_repo; start_branch
echo x >>plugins/harness-core/a.md; write_version 01.0.0; commit_all leading-zero
judge fail '版の形が X.Y.Z でない（01.0.0）' '先頭が 0 の数を含む版は落とす（`01.0.0`）' main

init_repo; start_branch
echo '{bad' >"$manifest"; commit_all broken-json
judge fail '読めない' 'plugin.json が JSON として読めなければ、読めないとして落とす' main

init_repo; start_branch
git rm -q "$manifest"; commit_all remove-manifest
judge fail '読めない' 'plugin.json を消したら、読めないとして落とす' main

init_repo; start_branch
echo y >>plugins/harness-core/a.md; write_version 0.1.1; commit_all branch-plugin
advance_main_plugin 0.1.1; git checkout -q br
judge fail 'main が分岐の後に版を 0.1.0 から 0.1.1 へ上げた' '分岐の後に base が同じ版へ上げていたら、分岐からは上げていても落とし、base を取り込んで上げ直すよう出す（両方 0.1.0 → 0.1.1）' main

init_repo; start_branch
echo y >>plugins/harness-core/a.md; write_version 0.1.2; commit_all branch-plugin
advance_main_plugin 0.1.1; git checkout -q br
judge pass '' '分岐の後に base が 0.1.1 へ上げ、ブランチが 0.1.2 なら通る' main

init_repo; start_branch
echo y >>harness/h.md; commit_all branch-harness
advance_main_plugin 0.1.1; git checkout -q br
judge pass '' '分岐の後に base がプラグインを変えても、ブランチが `harness/` だけなら通る' main

init_repo; start_branch
echo y >>plugins/harness-core/a.md; write_version 0.1.1; commit_all branch-plugin
advance_main_plugin 0.1.1; checkout_merge_commit
judge fail '' 'マージコミットを `HEAD^1` と比べると、base が既に同じ版なら落とす（PR の CI の形）' 'HEAD^1'

init_repo; start_branch
echo y >>plugins/harness-core/a.md; commit_all branch-plugin
advance_main_plugin 0.1.1; git checkout -q br
git merge -q --no-edit main; write_version 0.1.2; commit_all branch-version
checkout_merge_commit
judge pass '' 'マージコミットを `HEAD^1` と比べると、ブランチが base を取り込んで base の版より上へ上げていれば通る（0.1.1 → 0.1.2）' 'HEAD^1'

init_repo; start_branch
echo y >>harness/h.md; commit_all branch-harness
advance_main_plugin 0.1.1; checkout_merge_commit
judge pass '' 'マージコミットを `HEAD^1` と比べると、マージで持ち込むのが `harness/` だけなら、base がプラグインを変えていても通る' 'HEAD^1'

init_repo; start_branch
echo y >>plugins/harness-core/a.md; write_version 0.1.1; commit_all bump
echo z >>plugins/harness-core/a.md; commit_all plugin
before="$(rebase_onto_main)"
judge pass '' 'rebase で main へ積んだ 2 commit を push 前の main と比べると、1 つ目で版を上げ 2 つ目でプラグインを変えていても通る（main の push の形）' "$before"

init_repo; start_branch
echo y >>plugins/harness-core/a.md; commit_all plugin-1
echo z >>plugins/harness-core/a.md; commit_all plugin-2
before="$(rebase_onto_main)"
judge fail '版を上げていない' 'rebase で main へ積んだ 2 commit を push 前の main と比べると、版が同じままプラグインを変えていれば落とす（main の push の形。26 の対）' "$before"

init_repo; start_branch
echo x >>plugins/harness-core/a.md; commit_all plugin
judge unchecked '引けない' 'base が引けなければ比べられないと返す' no-such-base

init_repo
git checkout -q --orphan orphan; echo z >z; commit_all orphan
judge unchecked '共通の祖先が無い' '共通の祖先が無ければ比べられないと返す' main

init_repo; start_branch
git checkout -q main; echo '{bad' >"$manifest"; commit_all main-broken
git checkout -q br; echo x >>plugins/harness-core/a.md; write_version 0.1.1; commit_all plugin
judge unchecked '' 'base 側の版が読めなければ比べられないと返す' main

init_repo; start_branch
echo x >>plugins/harness-core/a.md; write_version 0.1.1; commit_all plugin
source_repo="$PWD"
git checkout -q main
for i in 1 2 3; do echo "$i" >>harness/h.md; commit_all "main-$i"; done
shallow="$(mktemp -d "$work/shallow.XXXX")" || exit 1
git clone -q --depth 1 --branch main "file://$source_repo" "$shallow/clone"
cd "$shallow/clone" || exit 1
git fetch -q --depth 1 origin br:br
git checkout -q br
judge unchecked 'git fetch --unshallow' '浅い clone で base との共通の祖先が見えなければ、比べられないと返し、履歴の取り方を出す' origin/main

init_repo; start_branch
echo x >>plugins/harness-core/a.md; commit_all plugin
judge unchecked '使い方' 'base を渡さなければ、使い方を出して比べられないと返す'

init_repo 0.2; start_branch
echo x >>plugins/harness-core/a.md; write_version 0.2.0; commit_all plugin
judge unchecked 'main の版の形が X.Y.Z でない（0.2）' 'base 側の版の形が X.Y.Z でなければ、比べられないと返す（base `0.2`）' main

report_cases_ran 'プラグインの版の上げ忘れの判定表' "$reported_before"
exit "$cases_failed"

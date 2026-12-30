#!/usr/bin/env bash
#
# `check-first-stage-tests.sh` の判定表。ケースごとに一時の git リポジトリへ PR の履歴を組み、
# 終了コードと出力の文が期待どおりかを 1 コマンドで確かめる。
#
# 使い方: bash .github/scripts/check-first-stage-tests-cases.sh
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら判定が変わっている。
#
# 期待は終了コードを直した語で書く: `pass`(0) / `fail`(1) / `unchecked`(2)。それ以外は `error(exit=N)`。
#
# 覆うのは「履歴の形・ラベル・PR 本文 → 終了コードと出力の文」。ワークフローの配線(渡す 2 つのコミット・`fetch-depth`・
# ラベルと PR 本文の受け渡し)は覆えないので、CI のログで確かめる。
set -uo pipefail

# 呼び出し元の git フックの環境から切り離す。書き出し先へ写す表なので、`case-table.sh` には頼れない。
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars) GIT_TEMPLATE_DIR

script="$(cd "$(dirname "$0")" && pwd)/check-first-stage-tests.sh"

# 走らせる人の global / system の設定(commit の署名など)で一時リポジトリの組み方が変わらないようにする。
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=cases GIT_AUTHOR_EMAIL=cases@example.invalid
export GIT_COMMITTER_NAME=cases GIT_COMMITTER_EMAIL=cases@example.invalid

work="$(mktemp -d)" || exit 1
trap 'rm -rf -- "${work:?}"' EXIT

failed=0
repo_count=0
table=lib/a-cases.sh

# ファイルを sed の式で書き換える。`sed -i` は GNU と BSD で引数の形が違うので使わない。
#
# @param $1 sed の式
# @param $2 書き換えるファイル
replace_text() {
  sed "$1" "$2" >"$work/edited" && cat "$work/edited" >"$2"
}

# ファイルの 1 行目の後に 1 行を足す。
#
# @param $1 書き換えるファイル
# @param $2 足す行
insert_after_first_line() {
  { head -n 1 "$1" && printf '%s\n' "$2" && tail -n +2 "$1"; } >"$work/edited" && cat "$work/edited" >"$1"
}

# 作業ツリーの変更をすべて commit する。
#
# @param $1 件名
commit_all() {
  git add -A && git commit -qm "$1"
}

# main を今のブランチへ取り込む。衝突したら、印の付いたファイルを残したまま戻る。
merge_main() {
  git merge -q --no-edit main >/dev/null 2>&1
}

# ケースごとに写す雛形のリポジトリを、今のフォルダに作る。main に既存の判定表とそれを呼ぶ配線を、br に第 1 工程のコミットと
# 実装のコミットを持つ。
create_template() {
  local path
  git init -q -b main . || exit 1
  mkdir -p lib harness/githooks harness/flow .github/workflows t
  printf '%s\n' 'case 1 old' 'case 2 b' 'case 3 c' 'case 4 d' 'case 5 e' >"$table"
  printf '%s\n' '#!/bin/sh' 'echo "pre-push: harness/githooks/run-tables.sh"' 'bash harness/githooks/run-tables.sh' \
    >harness/githooks/pre-push
  printf '%s\n' '#!/bin/sh' 'echo start' 'bash lib/a-cases.sh' >harness/githooks/run-tables.sh
  printf '%s\n' 'jobs:' '  test:' '    steps:' '      - run: bash harness/githooks/pre-push' >.github/workflows/ci.yml
  echo impl >lib/a.txt
  commit_all base

  git checkout -qb br
  printf '%s\n' 'case 1 new' 'case 2 b' 'case 3 c' 'case 4 d' 'case 5 e' 'case 6 f' >"$table"
  for path in b-cases.sh b.test.ts b_test.c tests.rs BTest.java test_b.py b_test.go '空 白.test.ts'; do
    printf '%s\n' one '  two' three >"t/$path"
  done
  commit_all first-stage
  echo impl2 >lib/a.txt
  commit_all second-stage
}

template="$work/template"
mkdir "$template" && cd "$template" || exit 1
create_template

# 雛形を写した新しいリポジトリへ cd する。ブランチは br。
start_pull_request() {
  repo_count=$((repo_count + 1))
  cp -R "$template" "$work/repo$repo_count" && cd "$work/repo$repo_count" || exit 1
}

# 第 1 工程のコミットが無く、実装のコミットだけを持つ br のリポジトリへ cd する。
start_pull_request_without_tests() {
  start_pull_request
  git checkout -qB br main
  echo impl2 >lib/a.txt
  commit_all impl
}

# 今のリポジトリで検査を走らせて 1 行で報告する。
# 既定と違う入力は、呼び出しの前に `labels=`(既定は flow:feature)・`body=`(空)・`base=`(main)・`head=`(br)を付けて渡す。
#
# @param $1 期待(`pass` / `fail` / `unchecked`)
# @param $2 出力に含む語。空なら出力を見ない
# @param $3 ケース名
judge() {
  local expected="$1" substring="$2" name="$3" output status got
  output="$(FLOW_LABELS="${labels-flow:feature}" PR_BODY="${body:-}" bash "$script" "${base:-main}" "${head:-br}" 2>&1)"
  status=$?
  case "$status" in
    0) got=pass ;;
    1) got=fail ;;
    2) got=unchecked ;;
    *) got="error(exit=$status)" ;;
  esac
  if [ "$got" = "$expected" ] && ! grep -qF -- "$substring" <<<"$output"; then
    got="${got}(出力に「${substring}」が無い)"
  fi
  if [ "$got" = "$expected" ]; then
    printf 'ok   %-9s %s\n' "$got" "$name"
    return
  fi
  printf 'NG   expected=%s got=%s  %s\n' "$expected" "$got" "$name"
  failed=1
}

# --- 照合するかどうか ---

start_pull_request
git rm -q "$table"
commit_all remove
labels=flow:refactor judge pass 対象外 'flow:feature も flow:bugfix も無ければ見ない'
labels='' judge unchecked FLOW_LABELS 'ラベルが渡っていなければ、対象外とせず確かめられないと返す'
body=$'- 第 1 工程: 省略（理由）\r\n' judge pass 照合しない '省略の行があれば、テストがあっても照合しない'

start_pull_request
base=no-such judge unchecked no-such '比べる相手を引けなければ確かめられないと返す'
git clone -q --depth 1 --branch br "file://$PWD" "$work/shallow" && cd "$work/shallow" || exit 1
base=HEAD head=HEAD judge unchecked --unshallow '履歴が浅ければ確かめられないと返す'

# --- 第 1 工程のコミットを選ぶ ---

start_pull_request_without_tests
judge fail '第 1 工程: 省略' 'テストのコミットも省略の行も無ければ落とし、直し方を出す'
body='第 1 工程: 省略（<理由>）' judge fail '' '省略の行の理由がひな形のままなら、省略と認めない'
body=$'<!--\n第 1 工程: 省略（理由）\n-->' judge fail '' 'HTML コメントの中の省略の行は認めない'

start_pull_request
judge pass first-stage '通すときも、選んだ第 1 工程のコミットの件名を出す'

# --- feature: 消す・書き換える・無効にする ---

start_pull_request
git rm -q 't/空 白.test.ts'
commit_all remove
judge fail 't/空 白.test.ts' 'feature: 第 1 工程のテストのファイルが無くなったら落とす（空白と日本語を含むパス）'

start_pull_request
replace_text 's/case 2 b/case 2 weakened/' "$table"
commit_all weaken
judge fail "$table" 'feature: 第 1 工程のテストの行を後から書き換えたら落とす'

# 行の形は `期待|足すファイル|足す行`。
start_pull_request
while IFS='|' read -r expected path line; do
  insert_after_first_line "$path" "$line"
  commit_all insert
  judge "$expected" '' "feature: $path に \`$line\` を足す"
  git reset -q --hard HEAD^
done <<'ROWS'
fail|t/b-cases.sh|exit 0
fail|t/b-cases.sh|exit "$failed"
fail|t/b-cases.sh|exit 0 # tmp
fail|t/b-cases.sh|if false; then
fail|t/b-cases.sh|: <<'SKIP'
fail|t/b.test.ts|describe.skip("x", () => {
fail|t/b.test.ts|xit("x", () => {
fail|t/b.test.ts|fit("x", () => {
fail|t/b.test.ts|/*
fail|t/b_test.c|#if 0
fail|t/tests.rs|#[ignore]
fail|t/tests.rs|#[cfg(any())]
fail|t/BTest.java|@Disabled
fail|t/test_b.py|@pytest.mark.skip
fail|t/test_b.py|pytest.skip("x")
fail|t/test_b.py|self.skipTest("x")
fail|t/b_test.go|t.Skip("x")
fail|harness/githooks/run-tables.sh|exit 0
fail|.github/workflows/ci.yml|    if: false
pass|t/b-cases.sh|exit 1
pass|t/b-cases.sh|/*
pass|t/tests.rs|#[cfg(unix)]
pass|t/test_b.py|@pytest.mark.skipif(True)
pass|t/b.test.ts|/* 閉じたコメント */
ROWS

start_pull_request
printf '%s\n' 'added() {' '  return 0' '}' 'cat >x <<S' 'exit 0' S >>"$table"
commit_all add
judge pass '' 'feature: 新しいケースを足しただけなら、字下げした return 0 とヒアドキュメントの中の exit 0 を含んでいても通す'

# --- bugfix: 1 行でも変える ---

start_pull_request
echo 'case 7 g' >>"$table"
commit_all add
labels=flow:bugfix judge fail "$table" 'bugfix: 再現テストのファイルに行を足しただけでも落とす'
labels='flow:feature flow:bugfix' judge fail "$table" 'feature と bugfix の両方なら bugfix の決まりで見る'

start_pull_request
echo 'case 1' >lib/b-cases.sh
commit_all add
labels=flow:bugfix judge pass '' 'bugfix: 別のファイルにテストを足しただけなら通す'

# --- main を取り込む ---

start_pull_request
git checkout -q main
replace_text 's/case 4 d/case 4 main/' "$table"
commit_all main-test
git checkout -q br
merge_main
labels=flow:bugfix judge pass '' 'bugfix: 取り込んだ main が既存のテストを変えただけなら通す'

start_pull_request
git checkout -q main
echo 'case 6 main' >>"$table"
commit_all main-test
git checkout -q br
merge_main
replace_text '/^[<=>]\{7\}/d' "$table"
commit_all merge
labels=flow:bugfix judge pass '' 'bugfix: main と同じ場所にテストを足し合って衝突しても、両方を残して解けば通す'

start_pull_request
git checkout -q main
git rm -q "$table"
replace_text '/a-cases/d' harness/githooks/run-tables.sh
commit_all main-removes
git checkout -q br
merge_main
git rm -qf "$table" 2>/dev/null
commit_all merge
judge pass '' '取り込んだ main がテストのファイルを消したなら通す'
echo weakened >"$table"
commit_all revive
judge fail "$table" 'main が消したテストのファイルを、残して弱めたら落とす'

# --- 配線 ---

start_pull_request
replace_text '/a-cases/d' harness/githooks/run-tables.sh
commit_all unwire
judge fail 'bash lib/a-cases.sh' '第 1 工程のテストを呼ぶ行が push 前検査から消えたら落とす'

start_pull_request
replace_text '/^bash/d' harness/githooks/pre-push
commit_all unwire-caller
judge fail 'bash harness/githooks/run-tables.sh' '第 1 工程のテストを呼ぶスクリプトを呼ぶ行が消えても落とす'

start_pull_request
replace_text 's/"pre-push: /"pre-push: tables of /' harness/githooks/pre-push
commit_all reword
judge pass '' '配線のファイルの名前を含むだけの見出しを書き換えても通す'

start_pull_request
git checkout -q main
replace_text 's/bash lib/CI=1 bash lib/' harness/githooks/run-tables.sh
commit_all main-wiring
git checkout -q br
merge_main
judge pass '' '取り込んだ main が呼ぶ行を変えただけなら通す'

# --- テストの置き場を足す ---

start_pull_request
git checkout -qB br main
mkdir checks
printf '%s\n' '# 置き場' '' 'checks/**' >harness/flow/test-paths.txt
echo a >checks/a.txt
commit_all first
echo b >checks/a.txt
: >harness/flow/test-paths.txt
commit_all weaken
judge fail checks/a.txt 'test-paths.txt に足した置き場のテストを、後からその行を消しても守る'

exit "$failed"

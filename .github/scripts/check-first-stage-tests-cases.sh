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
  git add -A
  if git diff --cached --quiet; then
    printf 'NG   変更の無い commit(%s)。前の行の書き換えが当たっていない\n' "$1"
    failed=1
  fi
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

# --- 省略の行の読み方とラベルの組 ---

start_pull_request_without_tests
body=$'<!-- 説明 -->\n第 1 工程: 省略（理由）' judge pass 照合しない 'HTML コメントが閉じた後の省略の行は認める'
body=$'`第 1 工程: 省略（理由）` の行は書いていない' judge fail '' '文の途中で省略の行に触れただけなら、省略と認めない'
body='第 1 工程: 省略（）' judge fail '' '省略の行の理由が空なら、省略と認めない'

start_pull_request
replace_text 's/case 2 b/case 2 weakened/' "$table"
commit_all weaken
labels='flow:feature flow:refactor' judge fail '    -case 2 b' 'flow:feature のほかにラベルがあっても見て、消えた行を字下げで出す'

# --- 第 1 工程と数えるコミットと既定の置き場 ---

start_pull_request_without_tests
echo 'case 6 f' >>"$table"
commit_all first
echo impl3 >lib/a.txt
commit_all second
labels=flow:bugfix judge pass ' first' '既存の判定表に行を足しただけのコミットも、第 1 工程と数える'

start_pull_request_without_tests
echo 'case 6 f' >>"$table"
echo stub >lib/a.txt
commit_all first
echo impl3 >lib/a.txt
commit_all second
labels=flow:bugfix judge pass ' first' 'bugfix: 第 1 工程のコミットに入れた実装の骨組みは、後で変えても通す'

start_pull_request_without_tests
git checkout -q main
echo 'case 6 main' >>"$table"
commit_all main-test
git checkout -q br
merge_main
judge fail 見つからない 'テストを変えた main の取り込みは、第 1 工程と数えない'

start_pull_request_without_tests
git rm -q "$table"
replace_text '/a-cases/d' harness/githooks/run-tables.sh
commit_all remove
echo 'case 1' >lib/b-cases.sh
commit_all first
judge pass ' first' 'テストを消しただけのコミットは、第 1 工程と数えない'

start_pull_request_without_tests
git mv "$table" lib/moved-cases.sh
commit_all first
replace_text 's/case 2 b/case 2 weakened/' lib/moved-cases.sh
commit_all weaken
judge fail lib/moved-cases.sh '第 1 工程で改名したテストのファイルも守る'

start_pull_request
git checkout -qb side main
echo 'case 1' >lib/side-cases.sh
commit_all side-test
git checkout -qB br main
git commit -q --allow-empty -m empty
git merge -q --no-ff --no-edit side
echo 'case 1' >lib/b-cases.sh
commit_all first
judge pass ' first' '取り込んだ横のブランチのコミットは、第 1 工程と数えない'

while IFS= read -r path; do
  start_pull_request_without_tests
  mkdir -p "$(dirname "$path")"
  echo one >"$path"
  commit_all first
  judge pass ' first' "既定の置き場: $path"
done <<'ROWS'
q/__tests__/a.ts
q/test/a.ts
q/tests/a.rs
q/Tests/a.swift
q/a.spec.ts
q/a_spec.rb
q/aTests.swift
q/a.feature
ROWS

# --- feature: 無効化の形の枝と塊の見方 ---

start_pull_request
git rm -q "$table"
commit_all remove
judge fail 無くなった 'main に前からあったテストのファイルを PR が消したら落とす'

# 行の形は `期待|足すファイル|足す行`。
start_pull_request
while IFS='|' read -r expected path line; do
  insert_after_first_line "$path" "$line"
  commit_all insert
  judge "$expected" '' "feature: $path に \`$line\` を足す"
  git reset -q --hard HEAD^
done <<'ROWS'
fail|harness/githooks/pre-push|if false; then
fail|t/BTest.java|@Disabled("x")
fail|t/test_b.py|@pytest.mark.skip(reason="x")
fail|t/test_b.py|@unittest.skip("x")
fail|t/test_b.py|@pytest.mark.xfail
fail|t/BTest.java|@Ignore
fail|t/tests.rs|#[cfg(false)]
fail|t/b.test.ts|return; // tmp
fail|t/b-cases.sh|exit ${failed}
fail|t/b_test.go|t.SkipNow()
fail|t/b_test.go|t.Skipf("x")
fail|t/b.test.ts|if (false) {
fail|t/test_b.py|if False:
fail|t/test_b.py|if 0:
fail|t/b_test.c|#if false
fail|.github/workflows/ci.yml|      - if: false
fail|.github/workflows/ci.yml|    if: ${{ false }}
fail|t/b.test.ts|it.only("x", () => {
fail|t/b.test.ts|test.describe.skip("x", () => {
fail|t/b.test.ts|test.todo("x")
fail|t/b.test.ts|test.skip.each([1])("x", () => {
fail|t/b.test.ts|context.skip("x", () => {
fail|t/b.test.ts|suite.skip("x", () => {
fail|t/b.test.ts|xdescribe("x", () => {
fail|t/b.test.ts|xtest("x", () => {
pass|t/b.test.ts|it.skipIf(slow)("x", () => {
pass|t/b.test.ts|const glob = "src/*"
pass|t/b.test.ts|/* a */ run()
pass|t/b.test.ts|if (falsey) {
pass|t/b.test.ts|if (0 < n) {
pass|t/test_b.py|if 0 < n:
fail|t/tests.rs|if false {
fail|t/b_test.c|#if 0 // tmp
fail|.github/workflows/ci.yml|    if: false # tmp
pass|t/b_test.c|#if 0 < LIMIT
pass|.github/workflows/ci.yml|    if: false != inputs.run
ROWS

# 複数行の塊。行の形は `期待|足すファイル|足す塊`で、塊は `printf %b` の記法(改行は `\n`、行末の空白は `\0040`)で書く。
start_pull_request
while IFS='|' read -r expected path block; do
  insert_after_first_line "$path" "$(printf '%b' "$block")"
  commit_all insert
  judge "$expected" '' "feature: $path に塊 \`$block\` を足す"
  git reset -q --hard HEAD^
done <<'ROWS'
fail|t/b.test.ts|describe("x", () => {\n  it.skip("y", () => {
fail|t/b.test.ts|  return;
fail|t/b.test.ts|\n  return
fail|t/b.test.ts|    run()\n  return
fail|t/b-cases.sh|exit 0\0040
fail|t/b-cases.sh|cat >x <<S\na\nS\nexit 0
fail|t/b-cases.sh|x=$((1 <<n))\nexit 0
fail|t/b-cases.sh|  cat >x <<S\na\nS\n  exit 0
pass|t/b-cases.sh|cat >x <<'S'\na\nexit 0\nS
ROWS

start_pull_request
printf '%s\n' one 'cat <<S' a b S '  two' '  :' '  exit 0' three >t/b-cases.sh
commit_all insert
judge fail '    exit 0' 'feature: 離れた 2 つ目の塊の字下げした exit 0 も、その塊の中で見て、字下げで出す'

# --- main を取り込まない・取り込みで行を捨てる ---

start_pull_request
git checkout -q main
replace_text 's/case 4 d/case 4 main/' "$table"
commit_all main-test
git checkout -q br
echo 'case 7 g' >>"$table"
commit_all add
judge pass '' 'main が先へ進んでテストを変えていても、取り込んでいなければ比べる相手に足さない'

start_pull_request
git checkout -q main
git rm -q "$table"
commit_all main-removes
git checkout -q br
git rm -q "$table"
commit_all remove
judge fail 無くなった 'main が消したのを取り込まずに、PR がテストのファイルを消したら落とす'

start_pull_request
git checkout -q main
echo 'case 6 main' >>"$table"
commit_all main-test
git checkout -q br
merge_main
printf '%s\n' 'case 1 new' 'case 2 b' 'case 3 c' 'case 4 d' 'case 5 e' 'case 6 main' >"$table"
commit_all merge
judge fail 'case 6 f' 'main との衝突を main の側だけで解いて、第 1 工程の行を捨てたら落とす'

# --- 配線の移動と、名前に触れるだけの行 ---

start_pull_request_without_tests
echo 'case 1' >lib/b-cases.sh
echo 'bash lib/b-cases.sh' >>harness/githooks/run-tables.sh
commit_all first
replace_text '/b-cases/d' harness/githooks/run-tables.sh
commit_all unwire
judge fail 'bash lib/b-cases.sh' '第 1 工程のコミットで足した配線が後から消えたら落とす'

start_pull_request
replace_text '/a-cases/d' harness/githooks/run-tables.sh
echo 'bash lib/a-cases.sh' >>harness/githooks/pre-push
commit_all move
judge pass '' '呼ぶ行を別の配線のファイルへ移しただけなら通す'

start_pull_request
replace_text 's/^bash lib/  bash lib/' harness/githooks/run-tables.sh
commit_all indent
judge pass '' '呼ぶ行の字下げを変えただけなら通す'

start_pull_request
git checkout -q main
replace_text $'s|lib/a-cases.sh|"$dir/a-cases.sh"|' harness/githooks/run-tables.sh
commit_all main-wiring
git checkout -qB br main
echo 'case 6 f' >>"$table"
commit_all first
replace_text '/a-cases/d' harness/githooks/run-tables.sh
commit_all unwire
judge fail 'a-cases.sh"' 'フォルダを変数で書いた呼ぶ行が消えても落とす'

# テストの名前に触れるだけの行を main に置いてから、第 1 工程を積む。
start_pull_request
git checkout -q main
echo 'a-cases.sh の説明' >harness/githooks/README.md
echo 'a-cases.sh old' >harness/githooks/z-cases.sh
printf '%s\n' '# old a-cases.sh' 'printf "old a-cases.sh"' >>harness/githooks/run-tables.sh
commit_all main-mentions
git checkout -qB br main
echo 'case 6 f' >>"$table"
commit_all first
while IFS='|' read -r path expression; do
  replace_text "$expression" "$path"
  commit_all reword
  judge pass '' "テストの名前に触れるだけの行を書き換えても通す: $path に \`$expression\`"
  git reset -q --hard HEAD^
done <<'ROWS'
harness/githooks/README.md|s/説明/新しい説明/
harness/githooks/z-cases.sh|s/old/new/
harness/githooks/run-tables.sh|s/^# old/# new/
harness/githooks/run-tables.sh|s/^printf "old/printf "new/
ROWS

# --- test-paths.txt の読み方と .md ---

start_pull_request
git checkout -q main
mkdir checks
echo a >checks/a.txt
echo 'checks/**' >harness/flow/test-paths.txt
commit_all main-paths
git checkout -qB br main
: >harness/flow/test-paths.txt
echo b >checks/a.txt
commit_all first
judge pass ' first' 'main にあった test-paths.txt の行を PR が消しても、その置き場を見る'

start_pull_request_without_tests
mkdir checks
printf '%s\n' '# 置き場' '' 'checks/**' >harness/flow/test-paths.txt
echo a >checks/a.txt
echo stub >lib/a.txt
commit_all first
echo impl3 >lib/a.txt
commit_all second
judge pass '' 'test-paths.txt の空行は、すべてのファイルに当てない'

start_pull_request_without_tests
mkdir tests
echo a >tests/README.md
commit_all doc
judge fail 見つからない '置き場の中の .md は、テストと数えない'

# --- 誤検知と見逃しを防ぐ形 ---

# main の配線のファイルを 1 つ足してから、第 1 工程のコミットを積んだリポジトリへ cd する。
#
# @param $1 足すファイル
# @param $2 中身(`printf %b` の記法)
start_pull_request_with_main_wiring() {
  start_pull_request
  git checkout -q main
  printf '%b' "$2" >"$1"
  commit_all main-wiring
  git checkout -qB br main
  echo 'case 6 f' >>"$table"
  commit_all first
}

start_pull_request_without_tests
echo 'case 1' >lib/n-cases.sh
commit_all first
git checkout -q main
echo 'case 1 main' >lib/n-cases.sh
commit_all main-test
git checkout -q br
merge_main
replace_text '/^[<=>]\{7\}/d' lib/n-cases.sh
commit_all merge
labels=flow:bugfix judge pass '' 'bugfix: main と同じパスに別々にテストを足しても、両方を残して解けば通す'

start_pull_request_without_tests
printf 'case 1' >lib/n-cases.sh
commit_all first
printf '\ncase 2' >>lib/n-cases.sh
commit_all add
judge pass '' 'feature: 末尾に改行の無いファイルに行を足しただけなら通す'

start_pull_request_with_main_wiring harness/githooks/検査.sh 'echo start\nbash lib/a-cases.sh\n'
insert_after_first_line harness/githooks/検査.sh 'exit 0'
commit_all disable
judge fail harness/githooks/検査.sh '日本語の名前の配線のファイルに exit 0 を足しても落とす'

# 拡張子の無いテストを、その名前(run)を含むだけの行と一緒に置く。
start_pull_request_without_tests
mkdir -p t/test
echo one >t/test/run
printf '%s\n' 'bash t/test/run' 'run_all=1' >>harness/githooks/run-tables.sh
commit_all first
replace_text 's/^run_all=1/run_all=2/' harness/githooks/run-tables.sh
commit_all reword
judge pass '' '拡張子の無いテストの名前を含むだけの行を書き換えても通す'
replace_text '/test\/run/d' harness/githooks/run-tables.sh
commit_all unwire
judge fail 'bash t/test/run' '拡張子の無いテストを呼ぶ行が消えたら落とす'

# --- git の失敗 ---

# `$broken` のサブコマンドだけが失敗し、ほかは本物へ渡す git を、PATH の先に置くフォルダに作る。
mkdir "$work/broken-git"
cat >"$work/broken-git/git" <<'SH'
#!/usr/bin/env bash
for argument in "$@"; do
  [ "$argument" != "$broken" ] || exit 128
done
exec "$real_git" "$@"
SH
chmod +x "$work/broken-git/git"
real_git="$(command -v git)"
export real_git

# main が変えたテストを取り込み、テストを弱めた PR。行の形は `失敗させるサブコマンド|出力に含む語`。
start_pull_request
git checkout -q main
replace_text 's/case 4 d/case 4 main/' "$table"
commit_all main-test
git checkout -q br
merge_main
insert_after_first_line t/b-cases.sh 'exit 0'
commit_all weaken
while IFS='|' read -r subcommand substring; do
  broken="$subcommand" PATH="$work/broken-git:$PATH" judge unchecked "$substring" "git $subcommand が失敗したら、通さず確かめられないと返す"
done <<'ROWS'
grep|配線
diff|git diff
log|test-paths.txt を変えたコミット
ls-tree|の有無を引けない
merge-file|足し合わせられない
show|第 1 工程のコミットのファイルを引けない
ROWS
echo 'checks/**' >harness/flow/test-paths.txt
commit_all paths
broken=show PATH="$work/broken-git:$PATH" judge unchecked 'test-paths.txt を引けない' 'git show が test-paths.txt を引けなければ、確かめられないと返す'

start_pull_request
blob="$(git rev-parse br:harness/githooks/run-tables.sh)"
rm -f ".git/objects/${blob:0:2}/${blob:2}"
judge unchecked "$blob" '配線のファイルの中身を読めなければ、呼ぶ行が無いとはせず確かめられないと返す'

start_pull_request_without_tests
echo '../outside' >harness/flow/test-paths.txt
commit_all first
judge unchecked 'git log が失敗した' 'test-paths.txt の glob がリポジトリの外を指すなら、確かめられないと返す'

# --- 行の終わり・バイナリ・衝突の数 ---

start_pull_request
printf 'case 7 g' >>"$table"
commit_all add
judge pass '' 'feature: 改行で終わるファイルに、改行の無い行を足しただけなら通す'

start_pull_request_without_tests
printf 'case 1\ncase 2' >lib/n-cases.sh
commit_all first
printf 'case 1\ncase 1.5\ncase 2' >lib/n-cases.sh
commit_all add
judge pass '' 'feature: 末尾に改行の無いファイルの途中に行を足しただけなら通す'

start_pull_request_without_tests
printf 'a\0b' >data.test.bin
commit_all first
echo >>data.test.bin
commit_all change
judge fail data.test.bin 'バイナリは、末尾に改行を足しただけでも変わったと見る'

start_pull_request
git checkout -q main
printf 'a\0old' >t.test.bin
commit_all main-binary
git checkout -qB br main
printf 'a\0new' >t.test.bin
commit_all first
git checkout -q main
printf 'a\0main' >t.test.bin
commit_all main-changes
git checkout -q br
merge_main
printf 'a\0main' >t.test.bin
commit_all merge
judge fail '書き換わった' 'main と PR の両方が変えたバイナリは、足し合わせられなくても第 1 工程の版と比べる'

# `git merge-file` の終了コードは衝突の数で、127 で頭打ちになる。
write_numbered_cases() {
  awk -v name="$1" 'BEGIN { for (i = 1; i <= 130; i++) printf "case %d %s\nkeep %d a\nkeep %d b\nkeep %d c\nkeep %d d\n", i, name, i, i, i, i }' >lib/n-cases.sh
}
start_pull_request
git checkout -q main
write_numbered_cases old
commit_all main-cases
git checkout -qB br main
write_numbered_cases new
commit_all first
git checkout -q main
write_numbered_cases main
commit_all main-changes
git checkout -q br
merge_main
replace_text '/^[<=>]\{7\}/d' lib/n-cases.sh
commit_all merge
labels=flow:bugfix judge pass '' 'bugfix: main との衝突が 127 箇所を超えても、両方を残して解けば通す'

# --- git grep の設定と、配線に数えるファイル ---

start_pull_request
git config grep.lineNumber true
git config grep.column true
git config color.ui always
replace_text 's/^bash lib/  bash lib/' harness/githooks/run-tables.sh
insert_after_first_line harness/githooks/run-tables.sh 'echo more'
commit_all shift
judge pass '' '走らせる人の git grep の設定で、配線の行の形を変えない'

start_pull_request_with_main_wiring harness/githooks/tool.bin 'a-cases.sh\0'
judge pass '' 'テストの名前を含むバイナリは、配線と数えない'

start_pull_request_with_main_wiring harness/githooks/extra.sh 'bash lib/a-cases.sh\n'
git rm -q harness/githooks/extra.sh
commit_all remove
judge pass '' '同じ呼ぶ行がほかに残っていれば、配線のファイルが無くなっても通す'

start_pull_request_with_main_wiring 'harness/githooks/a"b.sh' 'bash lib/a-cases.sh\n'
judge unchecked '配線のファイル' 'git が引用する名前の配線のファイルは、飛ばさず確かめられないと返す'

start_pull_request_without_tests
echo runner >harness/flow/test-paths.txt
echo one >runner
echo 'bash runner' >>harness/githooks/run-tables.sh
commit_all first
replace_text '/runner/d' harness/githooks/run-tables.sh
commit_all unwire
judge fail 'bash runner' 'リポジトリの直下にある拡張子の無いテストを呼ぶ行が消えたら落とす'

start_pull_request
git checkout -q main
mkdir -p t/test
echo one >t/test/run
echo $'bash "$tests/test/run"' >>harness/githooks/run-tables.sh
commit_all main-wiring
git checkout -qB br main
echo two >>t/test/run
commit_all first
replace_text '/test\/run/d' harness/githooks/run-tables.sh
commit_all unwire
judge fail 'test/run"' '拡張子の無いテストを、途中までを変数で書いたパスで呼ぶ行が消えても落とす'

exit "$failed"

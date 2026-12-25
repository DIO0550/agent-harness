#!/usr/bin/env bash
#
# テストの置き場所の検査(`library/rust/githooks/test-placement.sh`)の判定表。移植元は test-placement-cases.sh(8314d0c)。
#
# ケースごとに使い捨ての根(crate の src にあたるディレクトリ)を作ってファイルを置き、検査の終了コード・見出し・違反の行から
# 判定を読む(`check-verdict.sh` の `check_verdict`)。deny のケースは違反の行(`<根>/<パス>:<行>: <行の中身>`)の集合まで比べ、
# 検査できなかったケースは理由が標準エラーに出るかまで照らす。
#
# 使い方: bash plugins/harness-core/library/rust/cases/test-placement-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら検査の判定が変わっている。
set -uo pipefail

cases_dir="$(cd "$(dirname "$0")" && pwd)"
source "$cases_dir/../../../hooks/lib/case-table.sh" || exit 1
source "$cases_dir/check-verdict.sh" || exit 1
script="$cases_dir/../githooks/test-placement.sh"
work="$(mktemp -d)" || exit 1
trap 'rm -rf -- "${work:?}"' EXIT

heading='^テストが実装と同じファイルにあります'
inline_tests=$'pub fn f() -> u8 { 1 }\n\n#[cfg(test)]\nmod tests {\n    #[test]\n    fn f_is_one() {}\n}\n'
out_of_line=$'pub fn f() -> u8 { 1 }\n\n#[cfg(test)]\nmod tests;\n'
test_fn=$'#[test]\nfn f_is_one() {}\n'

# 使い捨ての根に `<相対パス>` と `<中身>` を交互に並べたファイルを置き、根のパスを書く。
#
# @param $1 ケースの名前(根のディレクトリ名。`/` を含めば入れ子の根)
# @param $2 以降 置くファイル。`<相対パス>` と `<中身>` を交互に並べる
root_with() {
  local root="$work/$1"
  shift
  mkdir -p "$root" || return 1
  while [ "$#" -ge 2 ]; do
    mkdir -p "$(dirname "$root/$1")" || return 1
    printf '%s' "$2" >"$root/$1" || return 1
    shift 2
  done
  printf '%s' "$root"
}

# 根に置いたファイルへ検査を当てて判定を書く。
#
# @param $1 期待する違反の行(根からのパスで `<パス>:<行>: <行の中身>`、1 行 1 件。根のパスは前に足す。deny 以外は空)
# @param $2 以降 `root_with` の引数
verdict_of() {
  local expected="$1" root line expected_lines=""
  shift
  root="$(root_with "$@")" || { printf 'error(根を置けない)'; return 0; }
  while IFS= read -r line; do
    [ -n "$line" ] && expected_lines+="$root/$line"$'\n'
  done <<<"$expected"
  check_verdict "$heading" "$expected_lines" bash "$script" "$root"
}

cases_before=$cases_reported

report_case deny "$(verdict_of 'a.rs:4: mod tests {
a.rs:5:     #[test]' inline a.rs "$inline_tests")" \
  "実装と同じファイルの mod tests { .. } を落とす"
report_case deny "$(verdict_of 'a.rs:1: #[test]' bare-test-fn a.rs "$test_fn")" \
  "mod tests を持たずに実装のファイルへ置いた #[test] を落とす"
report_case deny "$(verdict_of 'a/b.rs:4: mod tests {
a/b.rs:5:     #[test]' nested a/b.rs "$inline_tests")" \
  "下の階層の実装のファイルにあるテストも落とす"
report_case deny "$(verdict_of 'a/b/c/d/e/f/g/h/i/j/k/l.rs:4: mod tests {
a/b/c/d/e/f/g/h/i/j/k/l.rs:5:     #[test]' deep a/b/c/d/e/f/g/h/i/j/k/l.rs "$inline_tests")" \
  "深い階層の実装のファイルにあるテストも落とす"
report_case deny "$(verdict_of 'a/contests.rs:1: #[test]' suffix-only a/contests.rs "$test_fn")" \
  "名前が tests.rs で終わるだけのファイルは置き場所に数えない"
report_case deny "$(verdict_of 'a/contests/x.rs:1: #[test]' suffix-only-dir a/contests/x.rs "$test_fn")" \
  "名前が tests で終わるだけのディレクトリは置き場所に数えない"
report_case deny "$(verdict_of 'a.rs:1: #[tokio::test]' path-attr a.rs $'#[tokio::test]\nasync fn f_is_one() {}\n')" \
  "道のついたテストの属性(#[tokio::test])も落とす"
report_case deny "$(verdict_of 'a.rs:1: #[cfg_attr(test, test)]' cfg-attr-test a.rs $'#[cfg_attr(test, test)]\nfn f_is_one() {}\n')" \
  "#[cfg_attr(test, test)] も落とす"
report_case deny "$(verdict_of 'a.rs:4: pub(crate) mod helpers {' cfg-test-other-name a.rs \
  $'#[cfg(test)]\n// 補助\n#[allow(unused)]\npub(crate) mod helpers {\n    fn h() {}\n}\n')" \
  "#[cfg(test)] の直後に中身ごと書いたモジュールは、名前が tests でなくても落とす"
# 根そのものが `.../tests` の形。絶対パスで見ると a.rs が許されてしまう。
report_case deny "$(verdict_of 'a.rs:4: mod tests {
a.rs:5:     #[test]' rooted-in-tests/tests a.rs "$inline_tests")" \
  "根が tests/ の下にあっても、根の中の実装のファイルにあるテストは落とす"

report_case pass "$(verdict_of '' split a.rs "$out_of_line" a/tests.rs "$test_fn")" \
  "mod tests; と a/tests.rs に分けたテストは通す"
report_case pass "$(verdict_of '' crate-root lib.rs "$out_of_line" tests.rs "$test_fn")" \
  "クレートのルートが読む tests.rs は通す"
report_case pass "$(verdict_of '' tests-child a/tests.rs "$test_fn" a/tests/helpers.rs "$test_fn")" \
  "tests.rs を分けた tests/ の下のファイルは通す"
report_case pass "$(verdict_of '' no-tests a.rs 'pub fn f() -> u8 { 1 }')" \
  "テストが 1 つも無い根は通す"
report_case pass "$(verdict_of '' doc-example a.rs $'/// ```\n/// #[test]\n/// fn f() {}\n/// ```\npub fn f() {}\n')" \
  "doc コメントの例の中の #[test] は拾わない"
report_case pass "$(verdict_of '' in-string a.rs $'pub const S: &str = "#[test] mod tests {";\n')" \
  "文字列の中の #[test] / mod tests { は拾わない"
report_case pass "$(verdict_of '' cfg-test-then-code a.rs $'#[cfg(test)]\nuse std::fmt;\n\nmod real {\n    pub fn f() {}\n}\n')" \
  "#[cfg(test)] が別の項目に掛かった後のモジュールは拾わない"

# CDPATH が設定された環境。生成した pre-push と同じく、検査を harness/githooks/rust/ へ写し、検査と <根> を相対パスで渡す。
mkdir -p "$work/cdpath/harness/githooks/rust" "$work/cdpath/src/a" || exit 1
[ ! -f "$script" ] || cp "$script" "$work/cdpath/harness/githooks/rust/" || exit 1
printf '%s' "$out_of_line" >"$work/cdpath/src/a.rs" || exit 1
printf '%s' "$test_fn" >"$work/cdpath/src/a/tests.rs" || exit 1
report_case pass "$(cd "$work/cdpath" && CDPATH=. check_verdict "$heading" '' bash harness/githooks/rust/test-placement.sh src)" \
  "CDPATH が設定されていても、置き場所を外れたテストが無い根は通す"

# 根の数と中身。根を渡さない呼び出しは、カレントディレクトリに src を置き、そこへ倒れないことを見る。
root_usage_pattern='根に crate の src のディレクトリを 1 つ渡してください'
report_case unavailable "$(check_verdict "$heading" '^test-placement: .+/missing はディレクトリではありません$' \
  bash "$script" "$work/missing")" \
  "根が無ければ、ディレクトリでないことを出して検査できない"
no_root="$(root_with no-root src/a.rs "$out_of_line")" || exit 1
report_case unavailable "$(cd "$no_root" && check_verdict "$heading" "^test-placement: ${root_usage_pattern}（受け取った根の数: 0）$" \
  bash "$script")" \
  "根を渡さなければ、カレントディレクトリに src があっても、何を渡すかを言って検査できない"
report_case unavailable "$(check_verdict "$heading" "^test-placement: ${root_usage_pattern}（受け取った根: 空）$" bash "$script" "")" \
  "空の根を渡しても、何を渡すかを言って検査できない"
first_root="$(root_with two-roots/first a.rs "$out_of_line")" || exit 1
second_root="$(root_with two-roots/second a.rs "$inline_tests")" || exit 1
report_case unavailable "$(check_verdict "$heading" "^test-placement: ${root_usage_pattern}（受け取った根の数: 2）$" \
  bash "$script" "$first_root" "$second_root")" \
  "根を 2 つ渡すと、2 つ目に違反があっても、何を渡すかを言って検査できない"

# 走査そのものの失敗。root で走ると読めないファイルを作れないので、落ちる awk を PATH の先頭に置く。
mkdir -p "$work/failing-awk" || exit 1
printf '#!/bin/sh\necho "awk: cannot open" >&2\nexit 2\n' >"$work/failing-awk/awk" || exit 1
chmod +x "$work/failing-awk/awk" || exit 1
scan_fails="$(root_with scan-fails a.rs 'pub fn f() {}')" || exit 1
report_case unavailable "$(check_verdict "$heading" '^test-placement: .+/scan-fails の走査に失敗しました\(終了コード [1-9][0-9]*\)$' \
  env PATH="$work/failing-awk:$PATH" bash "$script" "$scan_fails")" \
  "走査（awk）に失敗したら、失敗したことを出して検査できない"

# 根の外を指すシンボリックリンクの .rs。対照に根の中の a.rs に違反を 1 件置く。
symlinked="$(root_with symlinked a.rs "$test_fn")" || exit 1
mkdir -p "$work/outside" && printf '%s' "$test_fn" >"$work/outside/linked.rs" || exit 1
ln -s "$work/outside/linked.rs" "$symlinked/linked.rs" || exit 1
report_case deny "$(check_verdict "$heading" "$symlinked/a.rs:1: #[test]" bash "$script" "$symlinked")" \
  "根の外のファイルを指すシンボリックリンクの .rs は、指す先に #[test] があっても照らさない"

trailing_slash="$(root_with trailing-slash a.rs "$test_fn")" || exit 1
report_case deny "$(check_verdict "$heading" "$trailing_slash/a.rs:1: #[test]" bash "$script" "$trailing_slash/")" \
  "根を末尾の / 付きで渡しても、違反の行は <根>/<パス> を / 1 つで繋いで出す"

# 末尾の #[cfg(test)] を次のファイルへ持ち越すと、find が並べた順に応じて b.rs の 1 行目か a.rs の 1 行目を拾う。
report_case deny "$(verdict_of 'a.rs:2: #[test]' cfg-test-at-end \
  a.rs $'mod first_a {}\n#[test]\n#[cfg(test)]\n' b.rs $'mod first_b {}\n#[cfg(test)]\n')" \
  "ファイルの末尾の #[cfg(test)] は、次に読むファイルの最初のモジュールに掛けない"

report_cases_ran test-placement "$cases_before"

exit "$cases_failed"

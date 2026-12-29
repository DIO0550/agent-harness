#!/usr/bin/env bash
#
# lint の水準の属性の検査(`library/rust/githooks/lint-level-attributes.sh`)の判定表。移植元は lint-level-attributes-cases.sh(c7ede07)。
# ケース名の頭の ID は移植元のもの。D1・E1・P7 は引数を取らない形に合わせて置き換え、L22〜L24・P10〜P13・E3 は足した。
# E4・O1 も足した(O1 は出す順を見るので、check_verdict を通さずに出力を直に比べる)。
#
# ケースごとに使い捨ての git リポジトリ(`$work/tree`)を組み直し、`place_tree` が置く crate(`crates/a/src/lib.rs` と、空の
# `crates/a/src/m`・`crates/a/tests/fixtures`)に、決まったパス(多くは `crates/a/src/x.rs`)へ中身を直に書いて `git add` する。
# 検査はリポジトリの根をカレントにして引数なしで呼ぶ(`run_at_root`)。判定の綴りは `check-verdict.sh` の `check_verdict`。
# 「拾わない」「見ない」を確かめるケースは、範囲の中に違反を 1 件置き、期待をその 1 行だけの deny にする(範囲の外を読む実装と、
# 何も読まない実装の両方で落とす)。期待が `miss` のケースは検査が見ない形。
#
# 使い方: bash plugins/harness-core/library/rust/cases/lint-level-attributes-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら検査の判定が変わっている。
# bash -c へ渡す本文の `$1` などは、その先のシェルで展開させる。
# shellcheck disable=SC2016
set -uo pipefail

cases_dir="$(cd "$(dirname "$0")" && pwd)"
source "$cases_dir/../../../hooks/lib/case-table.sh" || exit 1
source "$cases_dir/check-verdict.sh" || exit 1
script="$cases_dir/../githooks/lint-level-attributes.sh"
work="$(mktemp -d)" || exit 1
trap 'rm -rf -- "${work:?}"' EXIT

tree="$work/tree"
heading='^deny / forbid 以外の lint の水準'
x_rs="$tree/crates/a/src/x.rs"
x_violation='crates/a/src/x.rs:1: #[allow(dead_code)]'

# 前のケースの木を消し、属性の無い crate を 1 つ置いた git リポジトリを作る(まだ add しない)。
place_tree() {
  rm -rf "$tree" || return 1
  mkdir -p "$tree/crates/a/src/m" "$tree/crates/a/tests/fixtures" || return 1
  fixture_git "$tree" init -q || return 1
  printf 'pub fn f() {}\n' >"$tree/crates/a/src/lib.rs"
}

# 木の中のファイルをすべて追跡に入れる。
track_tree() {
  fixture_git "$tree" add -A
}

# 木を追跡に入れ、根をカレントにして引数なしで検査を当てて判定を書く。
#
# @param $1 期待する違反の行(1 行 1 件。deny 以外は空)
verdict_of_tree() {
  track_tree || { printf 'error(add)'; return 0; }
  check_verdict "$heading" "$1" "${run_at_root[@]}"
}

# リポジトリの根をカレントにして、引数なしで検査を走らせるコマンド。
run_at_root=(bash -c 'cd "$1" && bash "$2"' _ "$tree" "$script")

cases_before=$cases_reported

# 落とす形

place_tree || exit 1
printf '#[allow(dead_code)]\nfn f() {}\n' >"$x_rs" || exit 1
report_case deny "$(verdict_of_tree "$x_violation")" 'L1 外側の #[allow(..)] を落とし、その行を出す'

place_tree || exit 1
printf '#![allow(dead_code)]\n' >"$x_rs" || exit 1
report_case deny "$(verdict_of_tree 'crates/a/src/x.rs:1: #![allow(dead_code)]')" 'L2 内側の #![allow(..)] を落とす'

place_tree || exit 1
printf '#[expect(dead_code)]\nfn f() {}\n' >"$x_rs" || exit 1
report_case deny "$(verdict_of_tree 'crates/a/src/x.rs:1: #[expect(dead_code)]')" 'L3 外側の #[expect(..)] を落とす'

place_tree || exit 1
printf '#![expect(dead_code)]\n' >"$x_rs" || exit 1
report_case deny "$(verdict_of_tree 'crates/a/src/x.rs:1: #![expect(dead_code)]')" 'L4 内側の #![expect(..)] を落とす'

place_tree || exit 1
printf '#[cfg_attr(test, allow(dead_code))]\nfn f() {}\n' >"$x_rs" || exit 1
report_case deny "$(verdict_of_tree 'crates/a/src/x.rs:1: #[cfg_attr(test, allow(dead_code))]')" 'L5 cfg_attr の中の allow を落とす'

place_tree || exit 1
cat >"$x_rs" <<'RS' || exit 1
#[cfg_attr(
    any(test, feature = "a-very-long-feature-name"),
    expect(dead_code, reason = "x")
)]
fn f() {}
RS
report_case deny "$(verdict_of_tree 'crates/a/src/x.rs:3:     expect(dead_code, reason = "x")')" \
  'L6 rustfmt が折り返した cfg_attr で、expect(..) だけの行を落とす'

place_tree || exit 1
printf '#![warn(warnings)]\n' >"$x_rs" || exit 1
report_case deny "$(verdict_of_tree 'crates/a/src/x.rs:1: #![warn(warnings)]')" 'L7 #![warn(warnings)] を落とす'

place_tree || exit 1
printf '#[warn(clippy::disallowed_methods)]\nfn f() {}\n' >"$x_rs" || exit 1
report_case deny "$(verdict_of_tree 'crates/a/src/x.rs:1: #[warn(clippy::disallowed_methods)]')" \
  'L8 #[warn(clippy::disallowed_methods)] を落とす'

place_tree || exit 1
printf '#![warn(missing_docs)]\n' >"$x_rs" || exit 1
report_case deny "$(verdict_of_tree 'crates/a/src/x.rs:1: #![warn(missing_docs)]')" 'L9 水準を上げる #![warn(missing_docs)] も落とす'

place_tree || exit 1
printf 'struct S;\nimpl S {\n    #[allow(dead_code)]\n    fn f() {}\n}\n' >"$x_rs" || exit 1
report_case deny "$(verdict_of_tree 'crates/a/src/x.rs:3:     #[allow(dead_code)]')" 'L10 impl の中で字下げした #[allow(..)] を落とす'

place_tree || exit 1
printf 'macro_rules! m {\n    () => {\n        #[allow(dead_code)]\n        fn f() {}\n    };\n}\n' >"$x_rs" || exit 1
report_case deny "$(verdict_of_tree 'crates/a/src/x.rs:3:         #[allow(dead_code)]')" 'L11 macro_rules! の本体の #[allow(..)] を落とす'

place_tree || exit 1
printf 'id! {\n    #[allow\n    (dead_code)]\n    fn f() {}\n}\n' >"$x_rs" || exit 1
report_case deny "$(verdict_of_tree 'crates/a/src/x.rs:2:     #[allow')" \
  'L12 波括弧のマクロ呼び出しで #[allow と (dead_code)] を 2 行に分けても、#[allow の行を落とす'

place_tree || exit 1
printf 'id! {\n    #[allow // c\n    (dead_code)]\n    fn f() {}\n}\n' >"$x_rs" || exit 1
report_case deny "$(verdict_of_tree 'crates/a/src/x.rs:2:     #[allow // c')" 'L13 #[allow // c と (dead_code)] に分けても落とす'

place_tree || exit 1
printf '#[allow /* c */ (dead_code)]\nfn f() {}\n' >"$x_rs" || exit 1
report_case deny "$(verdict_of_tree 'crates/a/src/x.rs:1: #[allow /* c */ (dead_code)]')" \
  'L14 allow と ( の間にブロックコメントを挟んでも落とす'

place_tree || exit 1
printf '#[r#allow(dead_code)]\nfn f() {}\n' >"$x_rs" || exit 1
report_case deny "$(verdict_of_tree 'crates/a/src/x.rs:1: #[r#allow(dead_code)]')" 'L15 生の識別子 #[r#allow(..)] を落とす'

place_tree || exit 1
printf 'id! {\n    #[allow\342\200\216(dead_code)]\n    #[expect\302\205(dead_code)]\n    #[warn\342\200\251(x)]\n    fn f() {}\n}\n' \
  >"$x_rs" || exit 1
report_case deny "$(verdict_of_tree "$(printf 'crates/a/src/x.rs:2:     #[allow\342\200\216(dead_code)]\ncrates/a/src/x.rs:3:     #[expect\302\205(dead_code)]\ncrates/a/src/x.rs:4:     #[warn\342\200\251(x)]')")" \
  'L16 rustc が空白とみなす U+200E・U+0085・U+2029 を語と ( の間に挟んでも落とす'

utf8_locale="$(locale -a 2>/dev/null | grep -im1 -E '^(C|en_US)\.utf-?8$')"
l17_label='L17 UTF-8 のロケールで走らせても、U+200E を挟んだ形を落とす'
if [ -z "$utf8_locale" ]; then
  report_unrunnable deny "UTF-8 のロケールが無い" "$l17_label"
else
  place_tree || exit 1
  printf 'id! {\n    #[allow\342\200\216(dead_code)]\n    fn f() {}\n}\n' >"$x_rs" || exit 1
  track_tree || exit 1
  report_case deny "$(check_verdict "$heading" "$(printf 'crates/a/src/x.rs:2:     #[allow\342\200\216(dead_code)]')" \
    env LC_ALL="$utf8_locale" "${run_at_root[@]}")" "$l17_label"
fi

place_tree || exit 1
printf 'fn f() {}\n' >"$x_rs" || exit 1
printf '#![allow(x)]\n' >"$tree/crates/a/build.rs" || exit 1
printf '#[warn(x)]\n' >"$tree/crates/a/src/m/n.rs" || exit 1
mkdir -p "$tree/crates/a/tests" || exit 1
printf '#[allow(dead_code)]\n' >"$tree/crates/a/tests/cli.rs" || exit 1
printf '#[expect(dead_code)]\n' >"$tree/crates/a/tests/fixtures/sample.rs" || exit 1
report_case deny "$(verdict_of_tree 'crates/a/build.rs:1: #![allow(x)]
crates/a/src/m/n.rs:1: #[warn(x)]
crates/a/tests/cli.rs:1: #[allow(dead_code)]
crates/a/tests/fixtures/sample.rs:1: #[expect(dead_code)]')" \
  'L18 下の階層も見る(build.rs・src の下の段・tests/・tests/fixtures/)'

place_tree || exit 1
printf 'id! {\n    #[allow\342\200\217(dead_code)]\n    #[expect\342\200\250(dead_code)]\n    fn f() {}\n}\n' >"$x_rs" || exit 1
report_case deny "$(verdict_of_tree "$(printf 'crates/a/src/x.rs:2:     #[allow\342\200\217(dead_code)]\ncrates/a/src/x.rs:3:     #[expect\342\200\250(dead_code)]')")" \
  'L19 rustc が空白とみなす U+200F・U+2028 を語と ( の間に挟んでも落とす'

place_tree || exit 1
printf '#[allow  (dead_code)]\nfn f() {}\n' >"$x_rs" || exit 1
report_case deny "$(verdict_of_tree 'crates/a/src/x.rs:1: #[allow  (dead_code)]')" 'L20 語と ( の間に空白を 2 つ挟んでも落とす'

place_tree || exit 1
printf '#[cfg_attr(test,\nallow(dead_code))]\nfn f() {}\n' >"$x_rs" || exit 1
report_case deny "$(verdict_of_tree 'crates/a/src/x.rs:2: allow(dead_code))]')" \
  'L21 cfg_attr の中で字下げせずに行頭へ置いた allow(..) を落とす'

place_tree || exit 1
printf '#[allow(dead_code)]\nfn f() {}\n' >"$tree/crates/a/src/sp ace.rs" || exit 1
report_case deny "$(verdict_of_tree 'crates/a/src/sp ace.rs:1: #[allow(dead_code)]')" 'L22 名前に空白を含む追跡した .rs も見る'

place_tree || exit 1
printf '#[allow(dead_code)]\nfn f() {}\n' >"$x_rs" || exit 1
printf '#[allow(x)]\n' >"$tree/crates/a/src/gone.rs" || exit 1
track_tree || exit 1
rm -f "$tree/crates/a/src/gone.rs" || exit 1
report_case deny "$(check_verdict "$heading" "$x_violation" "${run_at_root[@]}")" \
  'L23 作業ツリーから消した追跡ファイルがあっても、検査できないとせず、残りのファイルの違反だけを出す'

place_tree || exit 1
printf '#[allow(dead_code)]\nfn f() {}\n' >"$x_rs" || exit 1
ln -s nowhere.rs "$tree/crates/a/src/broken.rs" || exit 1
report_case deny "$(verdict_of_tree "$x_violation")" \
  'L24 壊れたシンボリックリンクの .rs を追跡していても、検査できないとせず、残りの違反だけを出す'

place_tree || exit 1
printf '#[expect(dead_code)]\n' >"$tree/build.rs" || exit 1
printf '#[allow(dead_code)]\nfn f() {}\n' >"$x_rs" || exit 1
track_tree || exit 1
report_case deny "$(check_verdict "$heading" 'build.rs:1: #[expect(dead_code)]
crates/a/src/x.rs:1: #[allow(dead_code)]' bash -c 'cd "$1/crates/a" && bash "$2"' _ "$tree" "$script")" \
  'D1 サブディレクトリから呼んでも、リポジトリの根から照らし、根からのパスで出す'

# 受け入れる誤検知

place_tree || exit 1
printf '/// 例: `#[allow(x)]`\npub const S: &str = "#[allow(x)]";\n// #[allow(x)]\n' >"$x_rs" || exit 1
report_case deny "$(verdict_of_tree 'crates/a/src/x.rs:1: /// 例: `#[allow(x)]`
crates/a/src/x.rs:2: pub const S: &str = "#[allow(x)]";
crates/a/src/x.rs:3: // #[allow(x)]')" \
  'C1 doc・文字列・// のコメントの中の属性の例も出す(読み分けない)'

place_tree || exit 1
printf 'pub fn warn(score: f64) -> f64 {\n    score\n}\npub fn g() -> f64 {\n    warn(0.5)\n}\n' >"$x_rs" || exit 1
report_case deny "$(verdict_of_tree 'crates/a/src/x.rs:1: pub fn warn(score: f64) -> f64 {
crates/a/src/x.rs:5:     warn(0.5)')" \
  'C2 warn という名前の関数の定義と、修飾しない呼び出しも出す'

place_tree || exit 1
printf '/// 判定が risk か warn\n/// this lint would allow\n/// what you would expect (roughly)\nfn f() {}\n' >"$x_rs" || exit 1
report_case deny "$(verdict_of_tree 'crates/a/src/x.rs:1: /// 判定が risk か warn
crates/a/src/x.rs:2: /// this lint would allow
crates/a/src/x.rs:3: /// what you would expect (roughly)')" \
  'C3 語で終わる doc の行と、語の後に ( が続く doc の行も出す'

place_tree || exit 1
printf 'const SAMPLE: &str = r#"#[allow(dead_code)] fn f() {}"#;\n' >"$x_rs" || exit 1
report_case deny "$(verdict_of_tree 'crates/a/src/x.rs:1: const SAMPLE: &str = r#"#[allow(dead_code)] fn f() {}"#;')" \
  'C4 テストへ入力として渡す Rust の文字列の中の属性も出す'

place_tree || exit 1
printf 'pub fn 再試行allow() {}\n' >"$x_rs" || exit 1
report_case deny "$(verdict_of_tree 'crates/a/src/x.rs:1: pub fn 再試行allow() {}')" 'C5 ASCII 以外の文字で終わる識別子に続く語も出す'

place_tree || exit 1
printf 'fn f(value: Option<u8>) -> u8 {\n    value.r#expect("value")\n}\n' >"$x_rs" || exit 1
report_case deny "$(verdict_of_tree 'crates/a/src/x.rs:2:     value.r#expect("value")')" 'C6 修飾した生の識別子 .r#expect(..) も出す'

# 拾わない形

place_tree || exit 1
printf 'fn f(r: Option<u8>) -> u8 {\n    r.expect("x")\n}\n#[allow(dead_code)]\nfn g() {}\n' >"$x_rs" || exit 1
report_case deny "$(verdict_of_tree 'crates/a/src/x.rs:4: #[allow(dead_code)]')" 'P1 .expect("..") は拾わない'

place_tree || exit 1
printf 'fn f(r: Result<u8, ()>) -> u8 {\n    Result::expect(r, "x")\n}\n#[allow(dead_code)]\nfn g() {}\n' >"$x_rs" || exit 1
report_case deny "$(verdict_of_tree 'crates/a/src/x.rs:4: #[allow(dead_code)]')" 'P2 Result::expect(r, "..") は拾わない'

place_tree || exit 1
printf '#![deny(warnings)]\n#[forbid(unsafe_code)]\nfn f() {}\n#[allow(dead_code)]\nfn g() {}\n' >"$x_rs" || exit 1
report_case deny "$(verdict_of_tree 'crates/a/src/x.rs:4: #[allow(dead_code)]')" 'P3 #![deny(..)] と #[forbid(..)] は拾わない'

place_tree || exit 1
cat >"$x_rs" <<'RS' || exit 1
fn allowed() {}
fn disallow() {}
fn expected() {}
const W: &str = "warn";
#[serde(rename = "warn")]
struct V;
#[allow(dead_code)]
fn g() {}
RS
report_case deny "$(verdict_of_tree 'crates/a/src/x.rs:7: #[allow(dead_code)]')" \
  'P4 fn allowed()・fn disallow()・fn expected()・"warn"・#[serde(rename = "warn")] は拾わない'

place_tree || exit 1
printf 'fn my_allow() {}\nfn f() {\n    my_allow();\n}\n#[allow(dead_code)]\nfn g() {}\n' >"$x_rs" || exit 1
report_case deny "$(verdict_of_tree 'crates/a/src/x.rs:5: #[allow(dead_code)]')" 'P5 my_allow( は拾わない'

place_tree || exit 1
printf '#[allow(dead_code)]\nfn g() {}\n' >"$x_rs" || exit 1
printf '#[allow(dead_code)]\n' >"$tree/crates/a/src/sample.rs.txt" || exit 1
printf '#[allow(x)]\n' >"$tree/crates/a/README.md" || exit 1
report_case deny "$(verdict_of_tree "$x_violation")" 'P6 .rs 以外のファイル(.rs.txt・.md)は見ない'

place_tree || exit 1
printf '#[allow(dead_code)]\n' >"$work/outside.rs" || exit 1
printf '#[allow(dead_code)]\nfn g() {}\n' >"$x_rs" || exit 1
report_case deny "$(verdict_of_tree "$x_violation")" 'P7 リポジトリの外（作業ツリーの親ディレクトリ）の .rs は見ない'
rm -f "$work/outside.rs" || exit 1

place_tree || exit 1
report_case pass "$(verdict_of_tree '')" 'P8 属性の無い木なら exit 0 で何も出さない'

place_tree || exit 1
cat >"$x_rs" <<'RS' || exit 1
enum Verdict {
    Warn(u8),
}
use Verdict::Warn;
fn f() -> Verdict {
    Warn(1)
}
#[allow(dead_code)]
fn g() {}
RS
report_case deny "$(verdict_of_tree 'crates/a/src/x.rs:8: #[allow(dead_code)]')" \
  'P9 enum のバリアント Warn( は拾わない(語は大文字と小文字を区別する)'

place_tree || exit 1
printf '#[allow(dead_code)]\nfn g() {}\n' >"$x_rs" || exit 1
track_tree || exit 1
printf '#[allow(x)]\n' >"$tree/crates/a/src/untracked.rs" || exit 1
report_case deny "$(check_verdict "$heading" "$x_violation" "${run_at_root[@]}")" 'P10 追跡していない .rs は見ない'

place_tree || exit 1
rm -rf "$tree/crates" || exit 1
printf '# 読み物\n' >"$tree/README.md" || exit 1
track_tree || exit 1
report_case pass "$(printf '#[allow(x)]\n' | check_verdict "$heading" '' "${run_at_root[@]}")" \
  'P11 追跡する .rs が 1 つも無いとき、標準入力に属性があっても読まずに通す'

place_tree || exit 1
printf '#[allow(dead_code)]\nfn g() {}\n' >"$x_rs" || exit 1
mkdir -p "$work/linked" || exit 1
printf '#[warn(x)]\n' >"$work/linked/target.rs" || exit 1
ln -s "$work/linked/target.rs" "$tree/crates/a/src/link.rs" || exit 1
report_case deny "$(verdict_of_tree "$x_violation")" \
  'P12 辿れるシンボリックリンクの .rs は、指す先（追跡しない場所の属性を持つファイル）があっても見ない'

place_tree || exit 1
rm -f "$tree/crates/a/src/lib.rs" || exit 1
printf '#[allow(x)]\n' >"$tree/crates/a/src/gone.rs" || exit 1
track_tree || exit 1
rm -f "$tree/crates/a/src/gone.rs" || exit 1
report_case pass "$(printf '#[allow(x)]\n' | check_verdict "$heading" '' "${run_at_root[@]}")" \
  'P13 追跡する .rs が作業ツリーから消した crates/a/src/gone.rs だけのとき、標準入力に #[allow(x)] があっても読まずに通す'

# 見ない形

place_tree || exit 1
cat >"$x_rs" <<'RS' || exit 1
macro_rules! m {
    ($l:ident) => {
        #[$l(dead_code)]
        fn f() {}
    };
}
m!(allow);
RS
report_case miss "$(expected_decision miss "$(verdict_of_tree '')")" 'M1 属性の名前をマクロの変数で渡す形は見ない'

# 検査できない

mkdir -p "$work/not-a-repo/crates/a/src" || exit 1
printf '#[allow(dead_code)]\n' >"$work/not-a-repo/crates/a/src/x.rs" || exit 1
report_case unavailable "$(check_verdict "$heading" '^lint-level-attributes: .*作業ツリー' \
  bash -c 'cd "$1" && bash "$2"' _ "$work/not-a-repo" "$script")" \
  'E1 git の作業ツリーの外で呼ぶと検査できない'

place_tree || exit 1
printf '#[allow(dead_code)]\nfn g() {}\n' >"$x_rs" || exit 1
track_tree || exit 1
mkdir -p "$work/failing-awk" || exit 1
printf '#!/bin/sh\necho "awk: cannot open" >&2\nexit 2\n' >"$work/failing-awk/awk" || exit 1
chmod +x "$work/failing-awk/awk" || exit 1
report_case unavailable "$(check_verdict "$heading" '^lint-level-attributes: .*走査に失敗' \
  env PATH="$work/failing-awk:$PATH" "${run_at_root[@]}")" \
  'E2 awk が落ちれば、走査に失敗したことを出して検査できない'

place_tree || exit 1
printf '#[allow(dead_code)]\nfn g() {}\n' >"$x_rs" || exit 1
track_tree || exit 1
# 上の run_at_root は bash -c の後ろに足した引数を検査へ渡さないので、渡す形に置き直す(このケースが最後)。
run_at_root=(bash -c 'cd "$1" && bash "$2" "${@:3}"' _ "$tree" "$script")
report_case unavailable "$(check_verdict "$heading" '^lint-level-attributes: 引数は取りません' \
  "${run_at_root[@]}" .)" \
  'E3 引数を渡すと、違反があっても何も読まずに使い方を出して検査できない'

place_tree || exit 1
printf '#[allow(dead_code)]\nfn g() {}\n' >"$x_rs" || exit 1
track_tree || exit 1
printf 'not an index' >"$tree/.git/index" || exit 1
report_case unavailable "$(check_verdict "$heading" '^lint-level-attributes: git ls-files で追跡するファイルを並べられません' \
  bash -c 'cd "$1" && bash "$2"' _ "$tree" "$script")" \
  'E4 git ls-files が落ちれば（壊れた index）、違反があっても検査できない'

# check_verdict は違反の行を整列してから比べるので、出した順はここで直に見る。
place_tree || exit 1
printf '#[allow(dead_code)]\nfn g() {}\n\n\n\n\n\n\n\n#[allow(unused)]\nfn h() {}\n' >"$x_rs" || exit 1
track_tree || exit 1
report_case 'crates/a/src/x.rs:1: #[allow(dead_code)] / crates/a/src/x.rs:10: #[allow(unused)]' \
  "$(cd "$tree" && bash "$script" | grep -v "$heading" | awk 'NR > 1 { printf " / " } { printf "%s", $0 }')" \
  'O1 同じファイルの違反は行の順に出す（1 行目が 10 行目より前）'

report_cases_ran lint-level-attributes "$cases_before"

exit "$cases_failed"

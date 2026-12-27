#!/usr/bin/env bash
#
# `block-lint-suppression.sh`(と、それが呼ぶ `lint-suppression-violations.py`)の判定表。
# PreToolUse の入力をフックへ流し、TS / JSX と Rust の編集が lint の抑制を新しく足すときの拒否と、それ以外の素通りが期待どおりかを
# 1 コマンドで確かめる。
#
# 使い方: bash plugins/harness-core/hooks/lib/lint-suppression-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら判定が変わっている(`CI` が空でなければ、道具の欠けで走らせられなかった表も `NG` で出る)。
#
# 表は 4 つの形。Write の表は `期待|ケース名|ファイル名|書く内容`、既存のファイルへの Write の表は `期待|ケース名|ファイル名|元の内容|書く内容`、
# Edit の表は `期待|ケース名|ファイル名|元の内容|old_string|new_string`、MultiEdit の表は `期待|ケース名|ファイル名|元の内容|edits の JSON`。
# 期待の種類は `case-table.sh` の `expected_decision`。内容の綴りの戻し方とファイルの置き場は `edit-tool-fixtures.sh`。
#
# Rust の拾う行が層 2 の `library/rust/githooks/lint-level-attributes.sh` と同じであることを、同じサンプルで照合する。TS / JSX は
# 層 2 の `library/typescript/githooks/added-lint-suppressions.sh` と、同じサンプルで拾う行と、列挙した書き換え前→後の組で報告する行を
# 照合する(どちらも git が要る)。
# python3 が無い環境では、表を走らせず `report_unrunnable` で報告して終わる(判定の読み取り `judge_output` も python3 を使うため)。
# 処理系が無い・検出器が異常終了する経路は、PATH を組み替えて踏む。入力を組むのに jq を使う。

set -uo pipefail

lib_dir="$(cd "$(dirname "$0")" && pwd)"
source "$lib_dir/case-table.sh" || exit 1

hook="$lib_dir/../block-lint-suppression.sh"
layer_two_check="$lib_dir/../../library/rust/githooks/lint-level-attributes.sh"
layer_two_ts_check="$lib_dir/../../library/typescript/githooks/added-lint-suppressions.sh"

# judge_output が python3 で判定を読むので、無ければ表全体を走らせられない。
if ! command -v python3 >/dev/null 2>&1; then
  report_unrunnable 走る "python3 が無い" "lint-suppression-cases.sh の表全体"
  exit "$cases_failed"
fi

work_root="$(mktemp -d)" || exit 1
trap 'rm -rf -- "$work_root"' EXIT

source "$lib_dir/edit-tool-fixtures.sh" || exit 1

# 既存のファイルへの Write の表を 1 行ずつ走らせる。元の内容を書いたファイルを置いてから、書き直す内容を渡す。
report_rewrite_cases() {
  local expected label file_name original content file_path
  while IFS='|' read -r expected label file_name original content; do
    fresh_project
    file_path="$project_dir/$file_name"
    cell_text "$original" >"$file_path"
    report_payload "$expected" "$label" "$(jq -n --arg f "$file_path" --arg c "$(cell_text "$content")" \
      '{tool_name: "Write", tool_input: {file_path: $f, content: $c}}')"
  done
}

cases_before=$cases_reported
report_write_cases <<'CASES'
deny|TS: // eslint-disable-next-line no-console を書く Write を止める|a.ts|// eslint-disable-next-line no-console@@console.log(1);@@
deny|TS: ファイル全体の /* eslint-disable */ を止める|a.ts|/* eslint-disable */@@const a = 1;@@
deny|TS: // biome-ignore lint/style/noVar: 理由 を止める|a.ts|// biome-ignore lint/style/noVar: 理由@@var a = 1;@@
deny|TS: // biome-ignore-all lint: 理由 を止める|a.ts|// biome-ignore-all lint: 理由@@const a = 1;@@
deny|TS: // biome-ignore-start lint: 理由 を止める|a.ts|// biome-ignore-start lint: 理由@@const a = 1;@@
pass|TS: 範囲の終わりの // biome-ignore-end は通す|a.ts|const a = 1;@@// biome-ignore-end@@
deny|TS: // oxlint-disable-line no-debugger を止める|a.ts|debugger; // oxlint-disable-line no-debugger@@
deny|TSX: JSX のコメント {/* eslint-disable-line */} を止める|a.tsx|const v = (@@  <div>@@    {/* eslint-disable-line */}@@  </div>@@);@@
deny|.mts の抑制も止める|a.mts|// eslint-disable-next-line no-console@@console.log(1);@@
deny|.cts の抑制も止める|a.cts|// eslint-disable-next-line no-console@@console.log(1);@@
deny|.jsx の抑制も止める|a.jsx|// eslint-disable-next-line no-console@@console.log(1);@@
pass|TS: 抑制の無い内容は通す|a.ts|const a = 1;@@
pass|TS: 抑制を解く // eslint-enable は通す|a.ts|const a = 1;@@// eslint-enable@@
pass|対象外の拡張子（.md）に抑制の綴りを書いても通す|README.md|// eslint-disable-next-line no-console@@
pass|シェルの # shellcheck disable=SC2016 は通す|a.sh|# shellcheck disable=SC2016@@echo '$a'@@
miss|.js の抑制は見ない（規範が無い）|a.js|// eslint-disable-next-line no-console@@console.log(1);@@
miss|.mjs の抑制は見ない（規範が無い）|a.mjs|// eslint-disable-next-line no-console@@console.log(1);@@
miss|Python の # noqa は見ない|a.py|import os  # noqa: F401@@
miss|TS: インラインの設定 /* eslint no-console: "off" */ は見ない|a.ts|/* eslint no-console: "off" */@@console.log(1);@@
miss|TS: // @ts-ignore は見ない（lint の抑制ではない）|a.ts|// @ts-ignore@@const a: number = "x";@@
miss|TS: // @ts-expect-error は見ない（lint の抑制ではない）|a.ts|// @ts-expect-error@@const a: number = "x";@@
miss|TS: // tslint:disable は見ない|a.ts|// tslint:disable@@const a = 1;@@
miss|TS: // deno-lint-ignore は見ない|a.ts|// deno-lint-ignore no-explicit-any@@const a: any = 1;@@
overdeny|TS: 文字列の中の "eslint-disable" も止める|a.ts|const s = "eslint-disable";@@
CASES
report_cases_ran "TS の Write の表" "$cases_before"

cases_before=$cases_reported
report_edit_cases <<'CASES'
deny|TS Edit: 抑制の無いファイルに抑制の行を足す編集を止める|a.ts|const a = 1;@@console.log(a);@@|console.log(a);|// eslint-disable-next-line no-console@@console.log(a);
pass|TS Edit: 既存の抑制の行を残したまま別の行を書き換える編集は通す|a.ts|// eslint-disable-next-line no-console@@console.log(1);@@const b = 1;@@|const b = 1;|const b = 2;
pass|TS Edit: 既存の抑制の行の字下げだけを変える編集は通す|a.ts|function f() {@@// eslint-disable-next-line no-console@@console.log(1);@@}@@|// eslint-disable-next-line no-console@@console.log(1);|  // eslint-disable-next-line no-console@@  console.log(1);
pass|TS Edit: 既存の抑制の行を消す編集は通す|a.ts|// eslint-disable-next-line no-console@@console.log(1);@@|// eslint-disable-next-line no-console@@|
pass|TS Edit: 抑制と同じ行のコードだけを書き換える編集は通す|a.ts|foo(); // eslint-disable-line no-console@@|foo();|bar();
pass|TSX Edit: JSX のコメントの抑制と同じ行のコードだけを書き換える編集は通す|a.tsx|const v = <div>{/* eslint-disable-line */}<span>a</span></div>;@@|<span>a</span>|<span>b</span>
pass|TS Edit: 1 行に 2 つある抑制の片方を消す編集は通す|a.ts|foo(); /* eslint-disable-line no-console */ /* oxlint-disable-line no-debugger */@@| /* oxlint-disable-line no-debugger */|
deny|TS Edit: 既存の抑制の行と同じ行をもう 1 つ足す編集を止める|a.ts|// eslint-disable-next-line no-console@@console.log(1);@@|console.log(1);|console.log(1);@@// eslint-disable-next-line no-console@@console.log(2);
deny|TS Edit: 既存の抑制の行の対象の規則を書き換える編集を止める|a.ts|// eslint-disable-next-line no-console@@console.log(1);@@|no-console|no-debugger
deny|TS Edit: 抑制を持つ行に 2 つ目の抑制を足す編集を止める|a.ts|foo(); /* eslint-disable-line no-console */@@|foo();|foo(); /* oxlint-disable-line no-debugger */
deny|TS Edit: 抑制を持つ行の後ろに 2 つ目の抑制を足す編集を止める|a.ts|foo(); /* eslint-disable-line no-console */@@|no-console */|no-console */ /* oxlint-disable-line no-debugger */
pass|TS Edit: 抑制の */ の手前の空白だけを変える編集は通す|a.ts|foo(); /* eslint-disable-line no-console */@@|no-console */|no-console  */
overdeny|TS Edit: 既存の抑制の -- 以降の理由だけを書き換える編集も止める|a.ts|// eslint-disable-next-line no-console -- 理由 a@@console.log(1);@@|理由 a|理由 b
miss|TS Edit: 既存の抑制を消して同じ綴りの抑制を別のコードの前に足す編集は通してしまう|a.ts|/* eslint-disable-next-line no-console */ console.log(1);@@foo();@@|/* eslint-disable-next-line no-console */ console.log(1);@@foo();|console.log(1);@@/* eslint-disable-next-line no-console */ foo();
pass|TS Edit: old_string が見つからない編集は（抑制を含んでも）通す|a.ts|const a = 1;@@|nothing|// eslint-disable-next-line no-console@@console.log(1);
pass|TS Edit: CRLF のファイルで既存の抑制の行を残す編集は通す|a.ts|// eslint-disable-next-line no-console␍@@console.log(1);␍@@const b = 1;␍@@|const b = 1;|const b = 2;
miss|TS Edit: 複数行のブロックコメントの /* eslint-disable の 2 行目に規則を足す編集は通してしまう|a.ts|/* eslint-disable@@  no-console@@*/@@const a = 1;@@|  no-console|  no-console,@@  no-debugger
miss|TS Edit: 範囲の終わりの /* eslint-enable */ を消して範囲を広げる編集は通してしまう|a.ts|/* eslint-disable no-console */@@console.log(1);@@/* eslint-enable no-console */@@console.log(2);@@|/* eslint-enable no-console */@@|
CASES
report_cases_ran "TS の Edit の表" "$cases_before"

cases_before=$cases_reported
report_multi_edit_cases <<'CASES'
deny|TS MultiEdit: 2 つ目の置き換えで抑制を足す編集を止める|a.ts|const a = 1;@@console.log(a);@@|[{"old_string":"const a = 1;","new_string":"const a = 2;"},{"old_string":"console.log(a);","new_string":"// eslint-disable-next-line no-console\nconsole.log(a);"}]
pass|TS MultiEdit: 既存の抑制の行を別の位置へ動かす編集は通す|a.ts|// eslint-disable-next-line no-console@@console.log(1);@@const b = 1;@@|[{"old_string":"// eslint-disable-next-line no-console\nconsole.log(1);\n","new_string":""},{"old_string":"const b = 1;\n","new_string":"const b = 1;\n// eslint-disable-next-line no-console\nconsole.log(1);\n"}]
CASES
report_cases_ran "TS の MultiEdit の表" "$cases_before"

cases_before=$cases_reported
report_rewrite_cases <<'CASES'
pass|TS Write: 既存の抑制の行を残したまま既存のファイルを書き直すのは通す|a.ts|// eslint-disable-next-line no-console@@console.log(1);@@|const b = 1;@@// eslint-disable-next-line no-console@@console.log(1);@@
deny|TS Write: 既存のファイルを書き直して抑制を 1 行足すのは止める|a.ts|// eslint-disable-next-line no-console@@console.log(1);@@|// eslint-disable-next-line no-console@@console.log(1);@@// oxlint-disable-next-line no-debugger@@debugger;@@
pass|TS Write: CRLF の既存ファイルを LF で書き直しても既存の抑制は数えない|a.ts|// eslint-disable-next-line no-console␍@@console.log(1);␍@@|// eslint-disable-next-line no-console@@console.log(1);@@
CASES
report_cases_ran "TS の既存のファイルへの Write の表" "$cases_before"

cases_before=$cases_reported
report_write_cases <<'CASES'
deny|Rust: #[allow(dead_code)] を止める|a.rs|#[allow(dead_code)]@@fn f() {}@@
deny|Rust: 内側の #![allow(unused)] を止める|a.rs|#![allow(unused)]@@fn f() {}@@
deny|Rust: #[expect(clippy::too_many_lines)] を止める|a.rs|#[expect(clippy::too_many_lines)]@@fn f() {}@@
deny|Rust: 水準を上げる #[warn(missing_docs)] も止める|a.rs|#[warn(missing_docs)]@@fn f() {}@@
deny|Rust: cfg_attr の中の allow(dead_code) を止める|a.rs|#[cfg_attr(test, allow(dead_code))]@@fn f() {}@@
pass|Rust: #[deny(warnings)] は通す|a.rs|#[deny(warnings)]@@fn f() {}@@
pass|Rust: #![forbid(unsafe_code)] は通す|a.rs|#![forbid(unsafe_code)]@@fn f() {}@@
pass|Rust: .expect("msg") は通す|a.rs|fn f(r: Option<u8>) -> u8 { r.expect("msg") }@@
pass|Rust: Result::expect( は通す|a.rs|fn f(r: Result<u8, ()>) -> u8 { Result::expect(r, "msg") }@@
overdeny|Rust: allow という名前の関数の定義も止める（層 2 と同じ）|a.rs|fn allow() {}@@
overdeny|Rust: doc の中の allow( も止める（層 2 と同じ）|a.rs|/// call allow(x) here@@fn f() {}@@
overdeny|Rust: 修飾しない呼び出し allow(x) も止める（層 2 と同じ）|a.rs|fn f() { allow(1); }@@
miss|Rust: 属性名をマクロの変数で渡す #[$l(dead_code)] は見ない|a.rs|macro_rules! m { ($l:ident) => { #[$l(dead_code)] fn f() {} }; }@@
miss|Rust: Cargo.toml の [lints] で切る形は見ない|Cargo.toml|[lints.rust]@@dead_code = "allow"@@
CASES
report_cases_ran "Rust の Write の表" "$cases_before"

cases_before=$cases_reported
report_edit_cases <<'CASES'
pass|Rust Edit: 既存の #[allow] の行を残す編集は通す|a.rs|#[allow(dead_code)]@@fn f() {}@@fn g() {}@@|fn g() {}|fn h() {}
deny|Rust Edit: 既存のファイルに #[allow] を足す編集を止める|a.rs|fn f() {}@@|fn f() {}|#[allow(dead_code)]@@fn f() {}
pass|Rust Edit: 属性と同じ行の関数の名前だけを書き換える編集は通す|a.rs|#[allow(dead_code)] fn f() {}@@|fn f()|fn g()
pass|Rust Edit: cfg_attr の中の抑制と同じ行のコードだけを書き換える編集は通す|a.rs|#[cfg_attr(test, allow(dead_code))] fn f() {}@@|fn f()|fn g()
deny|Rust Edit: 既存の属性の対象の lint を書き換える編集を止める|a.rs|#[allow(dead_code)]@@fn f() {}@@|dead_code|unused
deny|Rust Edit: 外側の #[allow] を内側の #![allow] に書き換える編集を止める|a.rs|#[allow(dead_code)]@@fn f() {}@@|#[allow|#![allow
miss|Rust Edit: 複数行の属性の 2 行目の lint を書き換える編集は通してしまう|a.rs|#[allow(@@    dead_code,@@)]@@fn f() {}@@|dead_code|unused
miss|Rust Edit: cfg_attr の条件を広げる編集は通してしまう|a.rs|#[cfg_attr(test, allow(dead_code))]@@fn f() {}@@|cfg_attr(test,|cfg_attr(any(test, feature = "x"),
deny|Rust Edit: 文字列の中に ) を持つ属性に lint を足す編集を止める|a.rs|#[allow(dead_code, reason = "a)b")]@@fn f() {}@@|")]|", unused)]
deny|Rust Edit: 文字列の中に ) を持つ内側の属性に lint を足す編集を止める|a.rs|#![allow(dead_code, reason = "a)b")]@@fn f() {}@@|")]|", unused)]
deny|Rust Edit: #[ の後ろに空白を置いた外側の属性を内側に書き換える編集を止める|a.rs|#[ allow(dead_code)]@@fn f() {}@@|#[ allow|#![ allow
deny|Rust Edit: 語と ( の間にコメントを挟む属性の lint を書き換える編集を止める|a.rs|#[allow /* c */ (dead_code)]@@fn f() {}@@|dead_code|unused
pass|Rust Edit: 語と ( の間に空白を挟む属性と同じ行の関数の名前だけを書き換える編集は通す|a.rs|#[allow (dead_code)] fn f() {}@@|fn f()|fn g()
deny|Rust Edit: 複数行の属性の 1 行目の lint を書き換える編集を止める|a.rs|#[allow(dead_code,@@)]@@fn f() {}@@|allow(dead_code,|allow(unused,
pass|Rust Edit: ) と ] の間に空白を挟む属性と同じ行の関数の名前だけを書き換える編集は通す|a.rs|#[allow(dead_code) ] fn f() {}@@|fn f()|fn g()
miss|Rust Edit: 文字列の中に )] を持つ属性に lint を足す編集は通してしまう|a.rs|#[allow(dead_code, reason = "a)]b")]@@fn f() {}@@|")]|", unused)]
CASES
report_cases_ran "Rust の Edit の表" "$cases_before"

cases_before=$cases_reported
report_reason_cases <<'CASES'
deny の理由に、タグと足した行の <パス>:<行>: <行の中身> を載せる|a.ts|const a = 1;@@  console.log(1); // eslint-disable-line no-console@@|lint-suppression|:2: console.log(1); // eslint-disable-line no-console
CASES

# 書き換え前から在った抑制(1 行目)を残し、3 行目に抑制を足す Edit を流す。`report_reason_cases` は Write だけを受けるので、ここに書く。
fresh_project
kept_path="$project_dir/a.ts"
printf '// eslint-disable-next-line no-console\nconsole.log(1);\nconst b = 1;\n' >"$kept_path"
kept_output="$(jq -n --arg f "$kept_path" \
  '{tool_name: "Edit", tool_input: {file_path: $f, old_string: "const b = 1;", new_string: "// oxlint-disable-next-line no-debugger\ndebugger;"}}' |
  CLAUDE_PROJECT_DIR="$project_dir" bash "$hook")"
kept_status=$?
kept_found="deny でない"
if [ "$(judge_output "$kept_output" "$kept_status")" = deny ]; then
  kept_found="載らない"
  [[ "$(printf '%s' "$kept_output" | deny_reason)" == *"[lint-suppression] $kept_path:1:"* ]] && kept_found="載る"
fi
report_case 載らない "$kept_found" "deny の理由に、書き換え前から在った抑制の行を載せない"
report_cases_ran "deny の理由の表" "$cases_before"

# 層 2 の検査が拾う行と、層 3 のフックの deny の理由に載る行を、同じサンプルで比べる。Rust のサンプルは層 2 の docstring「拾う行」の
# 4 項目に 1 行以上ずつ当て、拾わない側の対照も置く。11 行目は語と `(` のあいだに U+0085(rustc の空白)を挟む。
# collation_verdict が配列の名前で読むので、未使用と出る。
# shellcheck disable=SC2034
rust_collation_sample_lines=(
  '#[allow(dead_code)]'
  'fn f() { x.expect(1); }'
  '#![warn (x)]'
  'let a = allow'
  'Result::expect(x)'
  'my_allow(x)'
  '#[cfg_attr(test, expect(unused))]'
  'r#allow(x)'
  'warn!(x)'
  'fn warn() {}'
  "#[allow"$'\302\205'"(x)]"
  '#[allow /* c */ (x)]'
  '再試行allow('
  "/// see \`allow\` here"
  'let a = allow // c'
  '/// call allow(x) here'
  # 語の直前の識別子の字(英大文字・英小文字・数字)で拾わない対照と、rustc の空白の字を 1 つずつ挟む行。U+00A0 は rustc の空白ではないので拾わない。
  'disallow(x)'
  'v2allow(x)'
  'Xallow(x)'
  "#[allow"$'\t\v\f\342\200\216\342\200\217\342\200\250\342\200\251'"(x)]"
  "let a = allow"$'\r'
  "#[allow"$'\302\240'"(x)]"
)
rust_collation_label="Rust の拾う行の集合が、層 2 の lint-level-attributes.sh と同じサンプルで一致する"

# TS / JSX のサンプル。拾う綴りの 3 つ(`biome-ignore` は 3 形)と JSX のコメント、拾わない側の対照(`biome-ignore-end`・`eslint-enable`・
# `@ts-ignore`・大文字・`tslint:disable`・抑制の無い行)、文字列の中・語の続く形・CR で終わる行を置く。
# collation_verdict が配列の名前で読むので、未使用と出る。
# shellcheck disable=SC2034
ts_collation_sample_lines=(
  '// eslint-disable-next-line no-console'
  '/* eslint-disable */'
  '// biome-ignore lint/style/noVar: r'
  '// biome-ignore-all lint: r'
  '// biome-ignore-start lint: r'
  '// biome-ignore-end'
  'x; // oxlint-disable-line no-debugger'
  '{/* eslint-disable-line */}'
  '/* eslint-enable */'
  '// @ts-ignore'
  '// ESLINT-DISABLE'
  'const s = "xeslint-disabled";'
  '// biome-ignore-endless biome-ignore lint: r'
  'const t = 1;'
  "// eslint-disable-line"$'\r'
  '/* tslint:disable */'
)
ts_collation_label="TS / JSX の拾う行の集合が、層 2 の added-lint-suppressions.sh と同じサンプルで一致する"

# TS / JSX の書き換え前→後の組。`名前|書き換え前の行|書き換え後の行` で、組ごとに 1 行のファイルを書き換える。
ts_rewrite_pairs=(
  "同じ行のコードの書き換え|const a = 1; // eslint-disable-line no-console|const a = 2; // eslint-disable-line no-console"
  "規則の変更|// eslint-disable-next-line no-console|// eslint-disable-next-line no-alert"
  "理由の変更|// eslint-disable-next-line no-console -- a|// eslint-disable-next-line no-console -- b"
  "*/ で切れる行のコードの書き換え|/* eslint-disable no-console */ const a = 1;|/* eslint-disable no-console */ const a = 2;"
  "行末に U+3000|// eslint-disable-line x|// eslint-disable-line x"$'\343\200\200'
  "行末に U+00A0|// eslint-disable-line x|// eslint-disable-line x"$'\302\240'
  "行末に U+0085|// eslint-disable-line x|// eslint-disable-line x"$'\302\205'
  "行末に U+2028|// eslint-disable-line x|// eslint-disable-line x"$'\342\200\250'
  "行末に 0x1F|// eslint-disable-line x|// eslint-disable-line x"$'\037'
  "行末に U+200B（空白ではない字）|// eslint-disable-line x|// eslint-disable-line x"$'\342\200\213'
  "*/ の前に U+3000|/* eslint-disable x */|/* eslint-disable x"$'\343\200\200'"*/"
  "行頭に U+3000|// eslint-disable-line x|"$'\343\200\200'"// eslint-disable-line x"
)
ts_rewrite_label="TS / JSX の書き換え前→後の組で、層 2 と層 3 が報告する行の集合が組ごとに一致する"

# 拾った行の番号を、小さい順に空白で区切って書く。
#
# $1 `<前置き><行>:` で始まる行を並べた文字列 / $2 前置き
picked_line_numbers() {
  local line tail
  while IFS= read -r line; do
    [[ "$line" == "$2"* ]] || continue
    tail="${line#"$2"}"
    printf '%s\n' "${tail%%:*}"
  done <<<"$1" | LC_ALL=C sort -n | paste -sd' ' -
}

# 一時のリポジトリで git を打つ。走らせる人の global 設定と署名を外し、commit の名前を決める(この表のほかの git には及ぼさない)。
#
# @param $1 リポジトリ
# @param $@ 残りは git へ渡す引数
fixture_git() {
  local repo="$1"
  shift
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$repo" -c user.name=lint-suppression-cases \
    -c user.email=lint-suppression-cases@example.invalid -c commit.gpgsign=false "$@"
}

# Rust の層 2 を、サンプルを追跡に入れたリポジトリで走らせ、その出力を書く。
#
# @param $1 リポジトリ(サンプルのファイルを置いたもの)
# @param $2 サンプルのファイル名
# @returns git が落ちたら 1
# collation_verdict が関数の名前で呼ぶので、届かないと出る。
# shellcheck disable=SC2317
rust_layer_two_output() {
  { git init -q "$1" && git -C "$1" add -- "$2"; } >/dev/null 2>&1 || return 1
  (cd "$1" && bash "$layer_two_check" 2>/dev/null)
  return 0
}

# TS / JSX の層 2 を、空の commit の後にサンプルを commit したリポジトリで、`PRE_PUSH_BASE=HEAD~1` で走らせ、その出力を書く。
#
# @param $1 リポジトリ(サンプルのファイルを置いたもの)
# @param $2 サンプルのファイル名
# @returns git が落ちたら 1
# collation_verdict が関数の名前で呼ぶので、届かないと出る。
# shellcheck disable=SC2317
ts_layer_two_output() {
  {
    git init -q "$1" && fixture_git "$1" commit -q --allow-empty -m base &&
      fixture_git "$1" add -- "$2" && fixture_git "$1" commit -q -m sample
  } >/dev/null 2>&1 || return 1
  (cd "$1" && PRE_PUSH_BASE=HEAD~1 bash "$layer_two_ts_check" 2>/dev/null)
  return 0
}

# 層 3 のフックへ、元の内容を置いたファイル(元の内容が空ならまだ無いファイル)への Write を流し、deny の理由に載った行の番号を書く。
#
# @param $1 ファイル名 / $2 元の内容 / $3 書く内容
layer_three_lines() {
  local target output
  fresh_project
  target="$project_dir/$1"
  [ -z "$2" ] || printf '%s' "$2" >"$target"
  output="$(jq -n --arg f "$target" --arg c "$3" \
    '{tool_name: "Write", tool_input: {file_path: $f, content: $c}}' | CLAUDE_PROJECT_DIR="$project_dir" bash "$hook")"
  picked_line_numbers "$(printf '%s' "$output" | deny_reason)" "[lint-suppression] $target:"
}

# 2 つの層の行の番号を `層 2: <番号> / 層 3: <番号>` の形で書く。
#
# $1 層 2 の番号 / $2 層 3 の番号
both_layers() {
  printf '層 2:%s / 層 3:%s' "${1:+ $1}" "${2:+ $2}"
}

# 同じサンプルを、層 2 には一時の git リポジトリのファイルとして、層 3 にはまだ無いファイルへの Write として渡し、拾った行を比べる。
#
# @param $1 サンプルのファイル名
# @param $2 サンプルの行を持つ配列の名前
# @param $3 層 2 を走らせる関数(`<リポジトリ> <ファイル名>` を受けて層 2 の出力を書き、git が落ちたら 1 を返す)
# @returns `一致` / `食い違い(層 2: <番号> / 層 3: <番号>)`。リポジトリを作れない・commit できなければ `error(git)`
collation_verdict() {
  local file_name="$1" sample_reference="$2[@]" layer_two_runner="$3" repo output layer_two layer_three
  local sample_lines=("${!sample_reference}")
  fresh_project
  repo="$project_dir"
  printf '%s\n' "${sample_lines[@]}" >"$repo/$file_name"
  output="$("$layer_two_runner" "$repo" "$file_name")" || { printf 'error(git)'; return 0; }
  layer_two="$(picked_line_numbers "$output" "$file_name:")"
  layer_three="$(layer_three_lines "$file_name" '' "$(printf '%s\n' "${sample_lines[@]}")")"
  [ "$layer_two" = "$layer_three" ] && { printf '一致'; return 0; }
  printf '食い違い(%s)' "$(both_layers "$layer_two" "$layer_three")"
}

# TS / JSX の書き換え前→後の組を、層 2 には 2 つの commit(`PRE_PUSH_BASE=HEAD~1`)、層 3 には元の内容を置いたファイルへの Write で
# 渡し、報告する行の集合を組ごとに比べる。
#
# @returns `一致` / `食い違い(<組の名前> 層 2: <番号> / 層 3: <番号>; …)`。リポジトリを作れない・commit できなければ `error(git)`
rewrite_collation_verdict() {
  local pair label before after repo output layer_two layer_three mismatches=()
  for pair in "${ts_rewrite_pairs[@]}"; do
    IFS='|' read -r label before after <<<"$pair"
    fresh_project
    repo="$project_dir"
    {
      git init -q "$repo" && printf '%s\n' "$before" >"$repo/x.ts" && fixture_git "$repo" add -- x.ts &&
        fixture_git "$repo" commit -q -m before && printf '%s\n' "$after" >"$repo/x.ts" &&
        fixture_git "$repo" commit -q -a -m after
    } >/dev/null 2>&1 || { printf 'error(git)'; return 0; }
    output="$(cd "$repo" && PRE_PUSH_BASE=HEAD~1 bash "$layer_two_ts_check" 2>/dev/null)"
    layer_two="$(picked_line_numbers "$output" "x.ts:")"
    layer_three="$(layer_three_lines x.ts "$before"$'\n' "$after"$'\n')"
    [ "$layer_two" = "$layer_three" ] || mismatches+=("$label $(both_layers "$layer_two" "$layer_three")")
  done
  [ "${#mismatches[@]}" -eq 0 ] && { printf '一致'; return 0; }
  printf '食い違い(%s' "${mismatches[0]}"
  printf '; %s' "${mismatches[@]:1}"
  printf ')'
}

if command -v git >/dev/null 2>&1; then
  report_case 一致 "$(collation_verdict x.rs rust_collation_sample_lines rust_layer_two_output)" "$rust_collation_label"
  report_case 一致 "$(collation_verdict x.ts ts_collation_sample_lines ts_layer_two_output)" "$ts_collation_label"
  report_case 一致 "$(rewrite_collation_verdict)" "$ts_rewrite_label"
else
  report_unrunnable 一致 "git が無い" "$rust_collation_label"
  report_unrunnable 一致 "git が無い" "$ts_collation_label"
  report_unrunnable 一致 "git が無い" "$ts_rewrite_label"
fi

# 環境。入力は Write の表の 1 行目と同じ、抑制を足す Write。
fresh_project
suppression_payload="$(jq -n --arg f "$project_dir/a.ts" \
  '{tool_name: "Write", tool_input: {file_path: $f, content: "// eslint-disable-next-line no-console\nconsole.log(1);\n"}}')"
# 足すコマンドは無い。空の引数を渡すのは、引数を取る関数を引数無しで呼ぶ形を shellcheck が SC2119 で止めるため。
hook_only_path ""
report_case pass "$(expected_decision pass "$(judge_payload "$hook" "$suppression_payload" "$limited_path")")" \
  "python3 が無ければ（抑制を含む編集も）通す"

place_failing_python lint-suppression-violations.py
# 抑制の無い内容で走らせる。抑制があると、検出器が落ちなくても通常の判定で deny になり、このケースが落ちない。
fresh_project
clean_payload="$(jq -n --arg f "$project_dir/a.ts" '{tool_name: "Write", tool_input: {file_path: $f, content: "const a = 1;\n"}}')"
report_case deny "$(expected_decision deny "$(judge_payload "$hook" "$clean_payload" "$failing_python_dir:$PATH")")" "検出器が異常終了したら止める"
crash_reason="$(printf '%s' "$clean_payload" | PATH="$failing_python_dir:$PATH" bash "$hook" | deny_reason)"
crash_found="載らない"
[[ "$crash_reason" == *"異常終了"* ]] && crash_found="載る"
report_case 載る "$crash_found" "検出器が異常終了したときの deny の理由に「異常終了」を載せる"
# 拡張子で絞る前に検出器を起動すると、落ちる検出器が deny を出す。`README.rst` は `.rs` で始まる拡張子。
for outside_name in a.js README.rst a.md; do
  fresh_project
  outside_payload="$(jq -n --arg f "$project_dir/$outside_name" '{tool_name: "Write", tool_input: {file_path: $f, content: "const a = 1;\n"}}')"
  report_case pass "$(expected_decision pass "$(judge_payload "$hook" "$outside_payload" "$failing_python_dir:$PATH")")" \
    "検出器が落ちる環境でも対象外の拡張子（${outside_name}）は通す"
done

report_planted_python_cases "$hook" "$suppression_payload"

fresh_project
report_stdio_encoding_cases "$hook" <<ENCODING_CASES
deny|非 ASCII を含む抑制を足す Write を止める|$(jq -nc --arg f "$project_dir/a.ts" '{tool_name: "Write", tool_input: {file_path: $f, content: "// eslint-disable-next-line no-console -- 理由\nconsole.log(\"あ\");\n"}}')
pass|非 ASCII を含む抑制の無い Write は通す|$(jq -nc --arg f "$project_dir/a.ts" '{tool_name: "Write", tool_input: {file_path: $f, content: "const a = \"あ\";\n"}}')
ENCODING_CASES

exit "$cases_failed"

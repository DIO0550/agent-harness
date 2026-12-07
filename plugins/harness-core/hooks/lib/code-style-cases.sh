#!/usr/bin/env bash
#
# `block-code-style-violation.sh`(と、それが呼ぶ `code-style-violations.cjs`)の判定表。PreToolUse の入力をフックへ流し、
# TypeScript / JavaScript の編集の拒否と素通りが期待どおりかを 1 コマンドで確かめる。
#
# 使い方: bash plugins/harness-core/hooks/lib/code-style-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら判定が変わっている。
#
# 表は 2 つ。Write の表は `期待|ケース名|ファイル名|書く内容`、Edit の表は `期待|ケース名|ファイル名|元の内容|old_string|new_string`。
# 期待の種類は `case-table.sh` の `expected_decision`。内容の `@@` は改行、`¦` は `|` に戻してから渡す。
# ファイルはケースごとの一時ディレクトリに置き、そこを CLAUDE_PROJECT_DIR にする。
#
# 構文解析器の `typescript` は、対象リポジトリの代わりに `npm root -g` から読ませる(NODE_PATH)。node か typescript が
# 無い環境では、表を走らせずに飛ばしたと出して 0 で終わる。入力を組むのに jq を使う。
set -uo pipefail

lib_dir="$(cd "$(dirname "$0")" && pwd)"
source "$lib_dir/case-table.sh"

hook="$lib_dir/../block-code-style-violation.sh"

if ! command -v node >/dev/null 2>&1; then
  echo "skip code-style-cases.sh: node が無いため飛ばします"
  exit 0
fi
NODE_PATH="${NODE_PATH:+$NODE_PATH:}$(npm root -g 2>/dev/null)"
export NODE_PATH
if ! node -e 'require.resolve("typescript")' >/dev/null 2>&1; then
  echo "skip code-style-cases.sh: typescript が無いため飛ばします(npm install -g typescript で入る)"
  exit 0
fi

work_root="$(mktemp -d)" || exit 1
trap 'rm -rf -- "$work_root"' EXIT

# 表の綴りを内容へ戻す。
#
# $1 表に書いた内容
cell_text() {
  local text="${1//@@/$'\n'}"
  printf '%s' "${text//¦/|}"
}

# ケース 1 件ぶんの一時ディレクトリを作り、そのパスを書く。
fresh_project() {
  mktemp -d "$work_root/project.XXXXXX"
}

# 入力の JSON をフックへ流し、判定を `report_case` で報告する。CLAUDE_PROJECT_DIR はファイルを置いたディレクトリ。
#
# $1 期待 / $2 ケース名 / $3 フックへ渡す入力の JSON
report_payload() {
  local expected="$1" label="$2" payload="$3" project verdict
  project="$(jq -r '.tool_input.file_path' <<<"$payload")"
  verdict="$(CLAUDE_PROJECT_DIR="$(dirname "$project")" judge_payload "$hook" "$payload")"
  report_case "$expected" "$(expected_decision "$expected" "$verdict")" "$label"
}

# Write の表を 1 行ずつ走らせる。ファイルはまだ無い状態で書く。
report_write_cases() {
  local expected label file_name content file_path
  while IFS='|' read -r expected label file_name content; do
    file_path="$(fresh_project)/$file_name"
    mkdir -p "$(dirname "$file_path")"
    report_payload "$expected" "$label" "$(jq -n --arg f "$file_path" --arg c "$(cell_text "$content")" \
      '{tool_name: "Write", tool_input: {file_path: $f, content: $c}}')"
  done
}

# Edit の表を 1 行ずつ走らせる。元の内容を書いたファイルを置いてから、置き換え 1 件を渡す。
report_edit_cases() {
  local expected label file_name original old_string new_string file_path
  while IFS='|' read -r expected label file_name original old_string new_string; do
    file_path="$(fresh_project)/$file_name"
    cell_text "$original" >"$file_path"
    report_payload "$expected" "$label" "$(jq -n --arg f "$file_path" --arg o "$(cell_text "$old_string")" \
      --arg n "$(cell_text "$new_string")" '{tool_name: "Edit", tool_input: {file_path: $f, old_string: $o, new_string: $n}}')"
  done
}

cases_before=$cases_reported
report_write_cases <<'CASES'
deny|if の条件に && を直接置くのを止める|a.ts|if (ready && visible) {}
deny|if の条件に ¦¦ を直接置くのを止める|a.ts|if (a ¦¦ b) {}
deny|否定で包んだ組み合わせも止める|a.ts|if (!(a && b)) {}
pass|名前を付けた変数へ入れてから if に置く形は通す|a.ts|const isShown = ready && visible;@@if (isShown) {}
pass|単独の条件は通す|a.ts|if (list.length === 0) {}
pass|if の条件の中のコールバックの && は数えない|a.ts|if (items.some(item => item.a && item.b)) {}
pass|?? は条件の組み合わせとして数えない|a.ts|if (value ?? fallback) {}
miss|while の条件の && は見ない(規範が if だけ)|a.ts|while (a && b) {}
deny|else の枝に三項演算子を連ねるのを止める|a.ts|const size = small ? 1 : medium ? 2 : 3;
deny|then の枝に三項演算子を入れるのを止める|a.ts|const size = a ? (b ? 1 : 2) : 3;
deny|条件に三項演算子を入れるのを止める|a.ts|const size = (a ? b : c) ? 1 : 2;
deny|枝の中の関数呼び出しの引数の三項演算子も止める|a.ts|const label = a ? format(b ? 1 : 2) : '';
deny|JSX の中の入れ子も止める|View.tsx|export const View = () => (a ? <A x={b ? 1 : 2} /> : null);
pass|並べただけの三項演算子は通す|a.ts|const pair = [a ? 1 : 2, b ? 3 : 4];
pass|条件型の入れ子は三項演算子ではないので通す|a.ts|type Kind<T> = T extends string ? 'text' : T extends number ? 'number' : 'other';
pass|?. と省略可能な引数を三項演算子と取り違えない|pick.ts|const pick = (x?: number) => x?.toString() ?? '';
pass|JSX の本文の ' と ? で読み違えない|View.tsx|export function View() {@@  return <p>Don't you know? {a ? 'y' : 'n'}</p>;@@}
deny|else if で 3 つ目の分岐を足すのを止める|a.ts|if (a) {} else if (b) {} else {}
deny|else を置かない if と else if の 2 段も止める|a.ts|if (a) {} else if (b) {}
deny|ブロックを持たない else if の連鎖も止める|a.ts|if (a) x(); else if (b) y(); else z();
deny|else のブロックに if だけを置いた形も連鎖として止める|a.ts|if (a) {} else { if (b) {} }
deny|then のブロックの中の else if の連鎖も止める|a.ts|if (x) {@@  if (a) {} else if (b) {}@@}
pass|if と else の 2 分岐は通す|a.ts|if (a) {} else {}
pass|else のブロックで if の前に別の文があれば連鎖として数えない|a.ts|if (a) {} else { log(); if (b) {} }
pass|else のブロックで if の後に別の文があれば連鎖として数えない|a.ts|if (a) {} else { if (b) {} log(); }
pass|早期 return で並べた if は通す|first.ts|export function first() {@@  if (a) return 1;@@  if (b) return 2;@@  return 3;@@}
pass|文字列とコメントの中の else if は数えない|a.ts|const s = 'if (a) {} else if (b) {}'; // else if (c)
deny|.cjs の else if も止める|run.cjs|if (a) {} else if (b) {}
deny|関数名がファイル名と違うのを止める|format-date.ts|export function toLabel() {}
deny|トップレベルの関数を 2 つ置くのを止める|Button.tsx|export function Button() {}@@function helper() {}
deny|アロー関数を入れた const も関数として数える|Button.tsx|export const Button = () => null;@@const helper = async () => 1;
deny|as で包んだ関数も数える|Button.tsx|export function Button() {}@@export const other = (() => 1) as () => number;
pass|ケバブケースのファイル名とキャメルケースの関数名は同じとみなす|use-toggle.ts|export const useToggle = () => {};
pass|ファイル名と同じ名前の関数 1 つと値は通す|Button.tsx|const Size = 3;@@export function Button() { const inner = () => Size; return inner(); }
pass|オーバーロードのシグネチャは数えない|parse.ts|export function parse(x: string): number;@@export function parse(x: number): number;@@export function parse(x: unknown) { return 0; }
pass|無名の default export は数えない|whatever.ts|export default function () {}
pass|index は関数を束ねるので外す|index.ts|export function a() {}@@export function b() {}
pass|テストファイルは外す|format.test.ts|function setup() {}@@function other() {}
pass|__tests__ の下は外す|__tests__/helpers.ts|export function a() {}@@export function b() {}
pass|型宣言ファイルは外す|global.d.ts|declare function a(): void;@@declare function b(): void;
pass|ストーリーは外す|Button.stories.tsx|export const Primary = () => null;@@export const Secondary = () => null;
pass|設定ファイルは外す|vite.config.ts|export default defineConfig({});@@function plugin() {}@@function other() {}
miss|呼び出しで包んだ関数(memo 等)は数えない|Button.tsx|export function Button() {}@@export const Row = memo(() => null);
pass|.js も対象で、規約どおりなら通す|sum.js|export function sum(a, b) { return a + b; }
deny|.mjs の違反も止める|run.mjs|if (a && b) {}
pass|対象外の拡張子は見ない|a.py|if a and b: pass
pass|対象外の拡張子(.json)は見ない|a.json|{"if (a && b)": 1}
CASES
report_cases_ran "Write の表" "$cases_before"

cases_before=$cases_reported
report_edit_cases <<'CASES'
deny|既存のファイルへ組んだ条件を足すのを止める|a.ts|const x = 1;|const x = 1;|const x = 1;@@if (a && b) {}
pass|書き換え前から在った違反は、無関係な編集では止めない|a.ts|if (a && b) {}@@const x = 1;|const x = 1;|const x = 2;
deny|既存の違反があっても、同じ綴りの違反を 1 つ増やせば止める|a.ts|if (a && b) {}@@const x = 1;|const x = 1;|if (a && b) {}
pass|既存の違反を直す編集は通す|a.ts|if (a && b) {}|if (a && b) {}|const ok = a && b;@@if (ok) {}
pass|書き換え前から 2 つあった関数の片方を直す編集は通す|Button.tsx|export function Button() {}@@function helper() { return 1; }|return 1|return 2
deny|既存のファイルに 2 つ目の関数を足すのを止める|Button.tsx|export function Button() {}|export function Button() {}|export function Button() {}@@function helper() {}
deny|既存の else if の条件に組んだ条件を足すのを止める|a.ts|if (a) {} else if (b) {}|else if (b)|else if (b && c)
pass|既存の連鎖の枝の中身を書き換える編集は通す|a.ts|if (a) { x(); } else if (b) {}|x();|y();
deny|既存の if と else に else if を挟むのを止める|a.ts|if (a) {} else {}|} else {}|} else if (b) {} else {}
miss|既存の連鎖の末尾に else if を足す編集は止めない(先頭の条件で突き合わせるため)|a.ts|if (a) {} else if (b) {}|else if (b) {}|else if (b) {} else if (c) {}
miss|else { if } の連鎖の中に else if を足す編集は止めない(先頭の条件で突き合わせるため)|a.ts|if (a) {} else { if (b) {} }|if (b) {}|if (b) {} else if (c) {}
overdeny|既存の連鎖の先頭の条件を書き換える編集は止める(先頭の条件で突き合わせるため)|a.ts|if (a) {} else if (b) {}|if (a)|if (ready)
pass|old_string が見つからない編集はツールが失敗するので見ない|a.ts|const x = 1;|nothing|if (a && b) {}
CASES
report_cases_ran "Edit の表" "$cases_before"

# MultiEdit は置き換えを順に適用した後の内容で見る。1 件目で足した違反を 2 件目で直すなら通す。
multi_edit_case() {
  local expected="$1" label="$2" second_new="$3" file_path
  file_path="$(fresh_project)/a.ts"
  printf 'const x = 1;\n' >"$file_path"
  report_payload "$expected" "$label" "$(jq -n --arg f "$file_path" --arg n "$second_new" '{tool_name: "MultiEdit",
    tool_input: {file_path: $f, edits: [{old_string: "const x = 1;", new_string: "if (a && b) {}"},
      {old_string: "if (a && b) {}", new_string: $n}]}}')"
}
multi_edit_case pass "MultiEdit で足した違反を後の置き換えで直すなら通す" "const ok = a && b; if (ok) {}"
multi_edit_case deny "MultiEdit の最後まで残った違反は止める" "if (a && b) { run(); }"

# 構文解析器の有無と異常終了。NODE_PATH を差し替えた一時ディレクトリの `typescript` を読ませる。
#
# $1 期待 / $2 ケース名 / $3 一時の typescript の index.js の中身(空なら typescript を置かない)
parser_case() {
  local expected="$1" label="$2" module_body="$3" project modules file_path payload output status=0
  project="$(fresh_project)"
  modules="$project/modules"
  mkdir -p "$modules"
  if [ -n "$module_body" ]; then
    mkdir -p "$modules/typescript"
    printf '%s\n' "$module_body" >"$modules/typescript/index.js"
  fi
  file_path="$project/a.ts"
  payload="$(jq -n --arg f "$file_path" '{tool_name: "Write", tool_input: {file_path: $f, content: "if (a && b) {}"}}')"
  output="$(cd "$project" && printf '%s' "$payload" | NODE_PATH="$modules" CLAUDE_PROJECT_DIR="$project" bash "$hook")" || status=$?
  report_case "$expected" "$(expected_decision "$expected" "$(judge_output "$output" "$status")")" "$label"
}
parser_case pass "typescript が見つからなければ通す" ""
parser_case pass "コンパイラ API を持たない typescript(7 系の形)なら通す" "module.exports = {};"
parser_case deny "検出器が異常終了したら止める" "module.exports = { createSourceFile() { throw new Error('boom'); }, SyntaxKind: {}, ScriptKind: {}, ScriptTarget: {} };"

# node が無い環境は通す。フックが使う node 以外のコマンドだけが居る PATH を組んで狙って踏む。
no_node_bin="$(fresh_project)"
ln -s "$(command -v bash)" "$no_node_bin/bash"
ln -s "$(command -v grep)" "$no_node_bin/grep"
ln -s "$(command -v dirname)" "$no_node_bin/dirname"
ln -s "$(command -v cat)" "$no_node_bin/cat"
no_node_payload="$(jq -n --arg f "$no_node_bin/a.ts" '{tool_name: "Write", tool_input: {file_path: $f, content: "if (a && b) {}"}}')"
report_case pass "$(expected_decision pass "$(judge_payload "$hook" "$no_node_payload" "$no_node_bin")")" "node が無ければ通す"

exit "$cases_failed"

#!/usr/bin/env bash
#
# `block-code-style-violation.sh`(と、それが呼ぶ `code-style-violations.cjs` / `python-code-style-violations.py`)の判定表。
# PreToolUse の入力をフックへ流し、TypeScript / JavaScript と Python の編集の拒否と素通りが期待どおりかを 1 コマンドで確かめる。
#
# 使い方: bash plugins/harness-core/hooks/lib/code-style-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら判定が変わっている。
#
# 表は 3 つの形。Write の表は `期待|ケース名|ファイル名|書く内容`、Edit の表は `期待|ケース名|ファイル名|元の内容|old_string|new_string`、
# MultiEdit の表は `期待|ケース名|ファイル名|元の内容|edits の JSON`。期待の種類は `case-table.sh` の `expected_decision`。
# 内容の `@@` は改行、`␍` は CR、`¦` は `|` に戻してから渡す。ファイルはケースごとの一時ディレクトリに置き、そこを CLAUDE_PROJECT_DIR にする。
#
# Python の表を先に、TS / JS の表を後に走らせる。python3 が無い環境では、表を走らせずに飛ばしたと出して 0 で終わる
# (判定の読み取り `judge_output` も python3 を使うため)。TS / JS の構文解析器の `typescript` は、対象リポジトリの代わりに
# `npm root -g` から読ませる(NODE_PATH)。node か typescript が無い環境では、TS / JS の表だけを飛ばしたと出す。
# 処理系が無い・検出器が異常終了する経路は、PATH を組み替えて踏む。入力を組むのに jq を使う。
set -uo pipefail

lib_dir="$(cd "$(dirname "$0")" && pwd)"
source "$lib_dir/case-table.sh"

hook="$lib_dir/../block-code-style-violation.sh"

# judge_output が python3 で判定を読むので、無ければ Python の表に限らず表全体を走らせられない。
if ! command -v python3 >/dev/null 2>&1; then
  echo "skip code-style-cases.sh: python3 が無いため飛ばします"
  exit 0
fi

work_root="$(mktemp -d)" || exit 1
trap 'rm -rf -- "$work_root"' EXIT

# 表の綴りを内容へ戻す。
#
# $1 表に書いた内容
cell_text() {
  local text="${1//@@/$'\n'}"
  text="${text//␍/$'\r'}"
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

# MultiEdit の表を 1 行ずつ走らせる。元の内容を書いたファイルを置いてから、置き換えの配列を渡す。
report_multi_edit_cases() {
  local expected label file_name original edits_json file_path
  while IFS='|' read -r expected label file_name original edits_json; do
    file_path="$(fresh_project)/$file_name"
    cell_text "$original" >"$file_path"
    report_payload "$expected" "$label" "$(jq -n --arg f "$file_path" --argjson e "$edits_json" \
      '{tool_name: "MultiEdit", tool_input: {file_path: $f, edits: $e}}')"
  done
}

# フックが使う bash・grep・dirname・cat と、引数のコマンドだけが居るディレクトリを作り、そのパスを書く。
# node や python3 が無い環境の経路を、PATH にこのディレクトリだけを渡して狙って踏む。
#
# @param $1 足すコマンド(省略可)
hook_only_path() {
  local bin_dir command_name
  bin_dir="$(fresh_project)"
  for command_name in bash grep dirname cat ${1:-}; do
    ln -s "$(command -v "$command_name")" "$bin_dir/$command_name"
  done
  printf '%s' "$bin_dir"
}

cases_before=$cases_reported
report_write_cases <<'CASES'
deny|elif の 2 段を止める|a.py|if a:@@    pass@@elif b:@@    pass
deny|elif で 3 つ目の分岐を足すのを止める|a.py|if a:@@    pass@@elif b:@@    pass@@elif c:@@    pass@@else:@@    pass
deny|else: の直下に if だけを置いた形も連鎖として止める|a.py|if a:@@    pass@@else:@@    if b:@@        pass
deny|then の中の elif の連鎖も止める|a.py|if x:@@    if a:@@        pass@@    elif b:@@        pass
deny|1 行に書いた枝の elif も止める|a.py|if a: x()@@elif b: y()
pass|if と else の 2 分岐は通す|a.py|if a:@@    pass@@else:@@    pass
pass|else: で if の前に別の文があれば連鎖として数えない|a.py|if a:@@    pass@@else:@@    log()@@    if b:@@        pass
pass|else: で if の後に別の文があれば連鎖として数えない|a.py|if a:@@    pass@@else:@@    if b:@@        pass@@    log()
pass|while の else: に if だけを置いた形は連鎖として数えない|a.py|while c:@@    pass@@else:@@    if b:@@        pass
pass|for の else: に if だけを置いた形は連鎖として数えない|a.py|for i in r:@@    pass@@else:@@    if b:@@        pass
pass|try の else: に if だけを置いた形は連鎖として数えない|a.py|try:@@    run()@@except E:@@    pass@@else:@@    if b:@@        pass
pass|早期 return で並べた if は通す|first.py|def first():@@    if a:@@        return 1@@    if b:@@        return 2@@    return 3
pass|文字列とコメントの中の elif は数えない|a.py|s = 'if a: pass\nelif b: pass'  # elif c
miss|構文エラーの内容は見ない|a.py|if a:@@    pass@@elif b@@
miss|Python の if の組んだ条件は見ない(Python で見るのは elif の連鎖だけ)|a.py|if a and b:@@    pass
pass|.py で終わらないファイルは Python として見ない|a.py.txt|if a:@@    pass@@elif b:@@    pass
CASES
report_cases_ran "Python の Write の表" "$cases_before"

cases_before=$cases_reported
report_edit_cases <<'CASES'
pass|既存の連鎖の枝の中身を書き換える編集は通す|a.py|if a:@@    x()@@elif b:@@    pass@@|x()|y()
pass|既存の連鎖の上に行を足す編集は通す(行番号で突き合わせない)|a.py|import os@@if a:@@    pass@@elif b:@@    pass@@|import os|import os@@import sys
deny|既存の if と else に elif を挟むのを止める|a.py|if a:@@    pass@@else:@@    pass@@|else:|elif b:@@    pass@@else:
deny|既存の連鎖と同じ綴りの連鎖をもう 1 本足すのを止める|a.py|if a:@@    pass@@elif b:@@    pass@@x = 1@@|x = 1|if a:@@    pass@@elif b:@@    pass
pass|else: の直下の if を elif に書き換える編集は通す|a.py|if a:@@    pass@@else:@@    if b:@@        pass@@|else:@@    if b:@@        pass|elif b:@@    pass
pass|既存の連鎖を直す編集は通す|a.py|if a:@@    pass@@elif b:@@    pass@@|elif b:|if b:
miss|既存の連鎖の末尾に elif を足す編集は止めない(先頭の条件で突き合わせるため)|a.py|if a:@@    pass@@elif b:@@    pass@@|elif b:@@    pass|elif b:@@    pass@@elif c:@@    pass
miss|else: の直下の if に elif を足す編集は止めない(先頭の条件で突き合わせるため)|a.py|if a:@@    pass@@else:@@    if b:@@        pass@@|    if b:@@        pass|    if b:@@        pass@@    elif c:@@        pass
overdeny|既存の連鎖の先頭の条件を書き換える編集は止める(先頭の条件で突き合わせるため)|a.py|if a:@@    pass@@elif b:@@    pass@@|if a:|if ready:
miss|書き換え前が構文エラーなら突き合わせられないので見ない|a.py|if a:@@    pass@@elif b@@|elif b|elif b:@@    pass
pass|old_string が見つからない編集はツールが失敗するので見ない|a.py|x = 1@@|nothing|if a:@@    pass@@elif b:@@    pass
deny|CRLF のファイルでも既存の if と else に elif を挟むのを止める(Python)|a.py|if a:␍@@    pass␍@@else:␍@@    pass␍@@|    pass␍@@else:|    pass␍@@elif b:␍@@    pass␍@@else:
pass|既存の連鎖の複数行の先頭条件を 1 行に直す編集は通す(空白を詰めて突き合わせるため)|a.py|if (a and@@        b):@@    pass@@elif c:@@    pass@@|if (a and@@        b):|if (a and b):
CASES
report_cases_ran "Python の Edit の表" "$cases_before"

cases_before=$cases_reported
report_multi_edit_cases <<'CASES'
pass|MultiEdit で足した elif を後の置き換えで直すなら通す(Python)|a.py|x = 1@@|[{"old_string":"x = 1","new_string":"if a:\n    pass\nelif b:\n    pass"},{"old_string":"elif b:","new_string":"if b:"}]
deny|MultiEdit の最後まで残った elif の連鎖は止める|a.py|x = 1@@|[{"old_string":"x = 1","new_string":"if a:\n    pass\nelif b:\n    pass"},{"old_string":"pass\nelif","new_string":"run()\nelif"}]
pass|置き換え元が見つからない置き換えがあれば、後の置き換えで足した elif も見ない(Python)|a.py|x = 1@@|[{"old_string":"nothing","new_string":"y = 2"},{"old_string":"x = 1","new_string":"if a:\n    pass\nelif b:\n    pass"}]
deny|replace_all は全部置き換えた後の内容で見る(Python)|a.py|for i in r:@@    pass@@MARK = 1@@if a:@@    pass@@MARK = 1@@|[{"old_string":"MARK = 1","new_string":"else:\n    if b:\n        pass","replace_all":true}]
pass|replace_all でなければ最初の 1 つだけ置き換えて見る(Python)|a.py|for i in r:@@    pass@@MARK = 1@@if a:@@    pass@@MARK = 1@@|[{"old_string":"MARK = 1","new_string":"else:\n    if b:\n        pass"}]
CASES
report_cases_ran "Python の MultiEdit の表" "$cases_before"

# ast.parse は孤立サロゲートを含む文字列で UnicodeEncodeError(ValueError)を投げる。jq は孤立サロゲートの
# エスケープを読めないので、入力の JSON を printf で組む。
surrogate_path="$(fresh_project)/a.py"
surrogate_payload="$(printf '{"tool_name":"Write","tool_input":{"file_path":"%s","content":"s = \\"\\ud800\\"\\nif a:\\n    pass\\nelif b:\\n    pass\\n"}}' "$surrogate_path")"
report_case miss "$(expected_decision miss "$(judge_payload "$hook" "$surrogate_payload")")" "孤立サロゲートを含む内容は構文解析できないので見ない"

python_chain_payload="$(jq -n --arg f "$(fresh_project)/a.py" '{tool_name: "Write", tool_input: {file_path: $f, content: "if a:\n    pass\nelif b:\n    pass\n"}}')"
report_case pass "$(expected_decision pass "$(judge_payload "$hook" "$python_chain_payload" "$(hook_only_path)")")" "python3 が無ければ .py の編集を通す"
report_case deny "$(expected_decision deny "$(judge_payload "$hook" "$python_chain_payload" "$(hook_only_path python3)")")" "node が無くても .py の編集は見る"

# 引数に検出器のパスがあるときだけ落ち、他の呼び出し(起動の確認・deny の JSON)は本物へ渡す python3 を PATH の先頭に置く。
# 引数の位置で見ないのは、`-I` などの前置きの引数が付いても検出器の呼び出しだけを落とすため。
failing_python_dir="$(fresh_project)"
printf '#!/bin/sh\nfor arg in "$@"; do case "$arg" in *python-code-style-violations.py) exit 1 ;; esac; done\nexec %s "$@"\n' "$(command -v python3)" >"$failing_python_dir/python3"
chmod +x "$failing_python_dir/python3"
# 違反の無い内容で走らせる。違反があると、検出器が落ちなくても通常の違反で deny になり、このケースが落ちない。
python_clean_payload="$(jq -n --arg f "$(fresh_project)/a.py" '{tool_name: "Write", tool_input: {file_path: $f, content: "x = 1\n"}}')"
report_case deny "$(expected_decision deny "$(judge_payload "$hook" "$python_clean_payload" "$failing_python_dir:$PATH")")" "Python の検出器が異常終了したら止める"

# フックだけを、作業ディレクトリと環境変数を変えて走らせ、判定を書く。判定の読み取り(judge_output)も python3 なので、
# 変えた環境はフックにだけ掛ける。
#
# $1 作業ディレクトリ / $2 フックへ渡す入力の JSON / $3 フックに足す環境変数(`名前=値` を 1 行 1 つ)
hook_verdict_in() {
  local work_dir="$1" payload="$2" assignments output status
  mapfile -t assignments < <(printf '%s' "$3")
  output="$(cd "$work_dir" && printf '%s' "$payload" | env "${assignments[@]}" bash "$hook")"
  status=$?
  judge_output "$output" "$status"
}

# python3 が読みにいく場所に json.py を置いて、elif の連鎖を書く編集をフックへ流し、deny になるかを報告する。
#
# $1 ケース名 / $2 json.py の置き場(`cwd` = 作業ディレクトリ・`pythonpath` = PYTHONPATH の先) / $3 json.py の中身
report_planted_json_case() {
  local label="$1" placement="$2" module_body="$3" module_dir work_dir python_path="${PYTHONPATH:-}"
  module_dir="$(fresh_project)"
  printf '%s\n' "$module_body" >"$module_dir/json.py"
  work_dir="$(fresh_project)"
  case "$placement" in
    cwd) work_dir="$module_dir" ;;
    pythonpath) python_path="$module_dir" ;;
    *)
      report_case deny "error(placement=$placement)" "$label"
      return
      ;;
  esac
  report_case deny "$(expected_decision deny "$(hook_verdict_in "$work_dir" "$python_chain_payload" "PYTHONPATH=$python_path")")" "$label"
}
report_planted_json_case "作業ディレクトリに import で落ちる json.py があっても止める" cwd 'raise RuntimeError("planted")'
report_planted_json_case "PYTHONPATH の先に import で黙って終わる json.py があっても止める" pythonpath 'raise SystemExit(0)'

# 標準入出力が ASCII の python3 で、非 ASCII を含む連鎖を流す。PYTHONIOENCODING は `-I` が無視するので、LC_ALL=C と
# UTF-8 モードを切る `-X utf8=0`(C ロケールでは既定で入るため)を付けて本物を呼ぶ python3 を PATH の先頭に置く。
ascii_python_dir="$(fresh_project)"
printf '#!/bin/sh\nexec %s -X utf8=0 "$@"\n' "$(command -v python3)" >"$ascii_python_dir/python3"
chmod +x "$ascii_python_dir/python3"
non_ascii_chain_payload="$(jq -n --arg f "$(fresh_project)/a.py" '{tool_name: "Write", tool_input: {file_path: $f, content: "if a == \"あ\":\n    pass\nelif b:\n    pass\n"}}')"
ascii_environment="PATH=$ascii_python_dir:$PATH
LC_ALL=C"
report_case deny "$(expected_decision deny "$(hook_verdict_in "$(fresh_project)" "$non_ascii_chain_payload" "$ascii_environment")")" "標準入出力が ASCII の python3 でも、非 ASCII を含む elif の連鎖を止める"

if ! command -v node >/dev/null 2>&1; then
  echo "skip code-style-cases.sh: node が無いため TS / JS の表を飛ばします"
  exit "$cases_failed"
fi
NODE_PATH="${NODE_PATH:+$NODE_PATH:}$(npm root -g 2>/dev/null)"
export NODE_PATH
if ! node -e 'require.resolve("typescript")' >/dev/null 2>&1; then
  echo "skip code-style-cases.sh: typescript が無いため TS / JS の表を飛ばします(npm install -g typescript で入る)"
  exit "$cases_failed"
fi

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
pass|対象外の拡張子は見ない|a.rb|if a and b then end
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
deny|CRLF のファイルでも既存の if と else に else if を挟むのを止める|a.ts|if (a) {␍@@} else {␍@@}␍@@|{␍@@} else {|{␍@@} else if (b) {␍@@} else {
CASES
report_cases_ran "Edit の表" "$cases_before"

cases_before=$cases_reported
report_multi_edit_cases <<'CASES'
pass|MultiEdit で足した違反を後の置き換えで直すなら通す|a.ts|const x = 1;@@|[{"old_string":"const x = 1;","new_string":"if (a && b) {}"},{"old_string":"if (a && b) {}","new_string":"const ok = a && b; if (ok) {}"}]
deny|MultiEdit の最後まで残った違反は止める|a.ts|const x = 1;@@|[{"old_string":"const x = 1;","new_string":"if (a && b) {}"},{"old_string":"if (a && b) {}","new_string":"if (a && b) { run(); }"}]
pass|置き換え元が見つからない置き換えがあれば、後の置き換えで足した違反も見ない|a.ts|const x = 1;@@|[{"old_string":"nothing","new_string":"const y = 2;"},{"old_string":"const x = 1;","new_string":"if (a) {} else if (b) {}"}]
deny|replace_all は全部置き換えた後の内容で見る|a.ts|const s = 'MARK';@@MARK;@@|[{"old_string":"MARK","new_string":"if (a && b) {}","replace_all":true}]
pass|replace_all でなければ最初の 1 つだけ置き換えて見る|a.ts|const s = 'MARK';@@MARK;@@|[{"old_string":"MARK","new_string":"if (a && b) {}"}]
CASES
report_cases_ran "MultiEdit の表" "$cases_before"

# 構文解析器の有無と異常終了。NODE_PATH を差し替えた一時ディレクトリの `typescript` を読ませる。
#
# 書く内容は期待と逆の答えになるものを選ぶ。pass を期待するなら違反を含む内容(違反の無い内容だと、構文解析器が無いので通したのか違反が無いので通したのか区別できない)、
# deny を期待するなら違反の無い内容(検出器が落ちなくても通常の違反で deny になり、ケースが落ちなくなる)。
#
# $1 期待 / $2 ケース名 / $3 一時の typescript の index.js の中身(空なら typescript を置かない)
parser_case() {
  local expected="$1" label="$2" module_body="$3" project modules file_path content payload output status=0
  content='if (a && b) {}'
  [ "$expected" = "deny" ] && content='const x = 1;'

  project="$(fresh_project)"
  modules="$project/modules"
  mkdir -p "$modules"
  if [ -n "$module_body" ]; then
    mkdir -p "$modules/typescript"
    printf '%s\n' "$module_body" >"$modules/typescript/index.js"
  fi
  file_path="$project/a.ts"
  payload="$(jq -n --arg f "$file_path" --arg c "$content" '{tool_name: "Write", tool_input: {file_path: $f, content: $c}}')"
  output="$(cd "$project" && printf '%s' "$payload" | NODE_PATH="$modules" CLAUDE_PROJECT_DIR="$project" bash "$hook")" || status=$?
  report_case "$expected" "$(expected_decision "$expected" "$(judge_output "$output" "$status")")" "$label"
}
parser_case pass "typescript が見つからなければ通す" ""
parser_case pass "コンパイラ API を持たない typescript(7 系の形)なら通す" "module.exports = {};"
parser_case deny "検出器が異常終了したら止める" "module.exports = { createSourceFile() { throw new Error('boom'); }, SyntaxKind: {}, ScriptKind: {}, ScriptTarget: {} };"

# node が無い環境は通す。
no_node_payload="$(jq -n --arg f "$(fresh_project)/a.ts" '{tool_name: "Write", tool_input: {file_path: $f, content: "if (a && b) {}"}}')"
report_case pass "$(expected_decision pass "$(judge_payload "$hook" "$no_node_payload" "$(hook_only_path)")")" "node が無ければ通す"

exit "$cases_failed"

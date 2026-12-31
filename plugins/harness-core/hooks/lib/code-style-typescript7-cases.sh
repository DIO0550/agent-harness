#!/usr/bin/env bash
#
# `block-code-style-violation.sh` が、TypeScript 7 の入ったリポジトリでも TS / JS の違反を止めるかの判定表。
# 7.1.2 での報告が 6 系と同じになるかと、使えない版(7.0 系・OS 用の実行ファイルが無い・読み込みで落ちる)を飛ばして次の候補へ進むかを見る。
#
# 使い方: bash plugins/harness-core/hooks/lib/code-style-typescript7-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。6 系の `typescript` と、別名 `typescript7` の 7.1.2 を `npm root -g` から読む。2 つは 1 つのコマンドで入れる
# (別々に入れると `tsc` がぶつかって落ちる): npm install -g --ignore-scripts typescript@6.0.3 typescript7@npm:typescript@7.1.2
# python3・node・どちらかの版が無いか、`typescript` が `createSourceFile` を持たなければ、表を走らせず `report_unrunnable` で報告する。

set -uo pipefail

lib_dir="$(cd "$(dirname "$0")" && pwd)"
source "$lib_dir/case-table.sh" || exit 1

hook="$lib_dir/../block-code-style-violation.sh"
unset NODE_PATH

for tool in python3 node; do
  command -v "$tool" >/dev/null 2>&1 && continue
  report_unrunnable 走る "$tool が無い" "code-style-typescript7-cases.sh の表全体"
  exit "$cases_failed"
done
global_modules="$(npm root -g 2>/dev/null)"
for package in typescript typescript7; do
  [ -f "$global_modules/$package/package.json" ] && continue
  report_unrunnable 走る "$package が無い" "code-style-typescript7-cases.sh の表全体(入れ方は冒頭)"
  exit "$cases_failed"
done
if ! node -e 'process.exit(typeof require(process.argv[1]).createSourceFile === "function" ? 0 : 1)' "$global_modules/typescript" >/dev/null 2>&1; then
  report_unrunnable 走る "typescript が createSourceFile を持たない" "code-style-typescript7-cases.sh の表全体(6 系の入れ方は冒頭)"
  exit "$cases_failed"
fi

work_root="$(mktemp -d)" || exit 1
trap 'rm -rf -- "$work_root"' EXIT

source "$lib_dir/edit-tool-fixtures.sh" || exit 1

# `typescript` を 1 つだけ置いた node_modules。表の列はこのフォルダの名前で版を指す。
kinds="$work_root/kinds"
mkdir -p "$kinds"/{6,7.1,7.0,実行ファイル無し,APIの読み込みで落ちる,読み込みで落ちる,解析で落ちる} \
  "$kinds"/{7.0,読み込みで落ちる,解析で落ちる}/typescript || exit 1
ln -s "$global_modules/typescript" "$kinds/6/typescript"
ln -s "$global_modules/typescript7" "$kinds/7.1/typescript"
printf '%s\n' '{"name":"typescript","version":"7.0.2","exports":{".":"./version.cjs","./unstable/sync":"./version.cjs"}}' \
  >"$kinds/7.0/typescript/package.json"
printf '%s\n' 'module.exports = { version: "7.0.2" };' >"$kinds/7.0/typescript/version.cjs"
# symlink ではなく写すのは、node が symlink の先をたどり、隣の OS 用のパッケージを見つけるため。
cp -R "$global_modules/typescript7" "$kinds/実行ファイル無し/typescript" || exit 1
rm -rf -- "$kinds/実行ファイル無し/typescript/node_modules"
cp -R "$kinds/実行ファイル無し/typescript" "$kinds/APIの読み込みで落ちる/typescript" || exit 1
printf '%s\n' "throw new Error('boom');" >"$kinds/APIの読み込みで落ちる/typescript/dist/api/sync/api.js"
printf '%s\n' "throw new Error('boom');" >"$kinds/読み込みで落ちる/typescript/index.js"
printf '%s\n' "module.exports = { createSourceFile() { throw new Error('boom'); }, SyntaxKind: {}, ScriptKind: {}, ScriptTarget: {} };" \
  >"$kinds/解析で落ちる/typescript/index.js"

# 標準入力の JSON をフックへ流し、判定を書く。
#
# @param $1 リポジトリの根(CLAUDE_PROJECT_DIR と作業ディレクトリ) / $2 NODE_PATH(空なら渡さない)
# @returns `judge_output` と同じ。ただし、検出器の異常終了による deny は `異常終了`
verdict_in() {
  local output status
  output="$(cd "$1" && env ${2:+"NODE_PATH=$2"} CLAUDE_PROJECT_DIR="$1" bash "$hook")"
  status=$?
  [[ "$output" == *異常終了* ]] && { printf '異常終了'; return 0; }
  judge_output "$output" "$status"
}

# `NODE_PATH` の列(`,` 区切りの版の名前)を NODE_PATH の値にして書く。
node_path_of() {
  local kind joined=""
  for kind in ${1//,/ }; do
    joined="${joined:+$joined:}$kinds/$kind"
  done
  printf '%s' "$joined"
}

# 列は `期待|ケース名|編集先に近いフォルダの版|リポジトリの根の版|NODE_PATH の版|内容`。版が空なら置かない。
cases_before=$cases_reported
while IFS='|' read -r expected label near root node_path content; do
  fresh_project
  mkdir -p "$project_dir/pkg/src" || exit 1
  [ -z "$near" ] || ln -s "$kinds/$near" "$project_dir/pkg/node_modules"
  [ -z "$root" ] || ln -s "$kinds/$root" "$project_dir/node_modules"
  payload="$(jq -n --arg f "$project_dir/pkg/src/a.ts" --arg c "$content" '{tool_name: "Write", tool_input: {file_path: $f, content: $c}}')"
  report_case "$expected" "$(verdict_in "$project_dir" "$(node_path_of "$node_path")" <<<"$payload")" "$label"
done <<'CASES'
deny|リポジトリに 7.1.2 だけがあるとき、違反を止める||7.1||if (a && b) {}
pass|リポジトリに 7.1.2 だけがあるとき、違反の無い編集は通す||7.1||const x = 1;
deny|リポジトリが 7.0 系で NODE_PATH に 6 系があるとき、違反を止める||7.0|6|if (a && b) {}
deny|NODE_PATH の 1 つ目が 7.0 系で 2 つ目が 6 系のとき、違反を止める|||7.0,6|if (a && b) {}
deny|近いフォルダが 7.0 系で根が 6 系のとき、違反を止める|7.0|6||if (a && b) {}
deny|7.1.2 に OS 用の実行ファイルが無く NODE_PATH に 6 系があるとき、違反を止める||実行ファイル無し|6|if (a && b) {}
pass|7.1.2 に OS 用の実行ファイルが無く NODE_PATH に 6 系があるとき、違反の無い編集は通す||実行ファイル無し|6|const x = 1;
pass|OS 用の実行ファイルが無い 7.1.2 だけのとき、違反があっても通す||実行ファイル無し||if (a && b) {}
deny|7.1.2 の API の読み込みが例外を投げ NODE_PATH に 6 系があるとき、違反を止める||APIの読み込みで落ちる|6|if (a && b) {}
pass|API の読み込みが例外を投げる 7.1.2 だけのとき、違反があっても通す||APIの読み込みで落ちる||if (a && b) {}
pass|7.0 系だけのとき、違反があっても通す||7.0||if (a && b) {}
deny|リポジトリに 7.1.2、NODE_PATH に解析で落ちる版があるとき、リポジトリの版で違反を止める||7.1|解析で落ちる|if (a && b) {}
deny|近いフォルダの版が読み込みで例外を投げ根が 6 系のとき、根の版で違反を止める|読み込みで落ちる|6||if (a && b) {}
pass|近いフォルダの版が読み込みで例外を投げ根が 6 系のとき、違反の無い編集は通す|読み込みで落ちる|6||const x = 1;
異常終了|近いフォルダが 7.0 系で根の版が読み込みで例外を投げるとき、検査できないので止める|7.0|読み込みで落ちる||const x = 1;
CASES
report_cases_ran "どの版で検査するかの表" "$cases_before"

export NODE_PATH="$kinds/7.1"

cases_before=$cases_reported
report_reason_cases <<'CASES'
7.1.2 でも、絵文字と日本語の後の if の組んだ条件を同じ行・綴りで報告する|a.ts|const s = "😀あ";@@if (a && b) {}|combined-if-condition|:2: if (a && b) — 条件を名前の付いた変数へ入れる
7.1.2 でも、JSX の三項演算子の入れ子を同じ行・綴りで報告する|a.tsx|const x = 1;@@const v = a ? <A /> : b ? <B /> : null;|combined-ternary|:2: b ? <B /> : null — 三項演算子の中に三項演算子を置かない
7.1.2 でも、.js の else if の連鎖を同じ行・綴りで報告する|a.js|const x = 1;@@if (a) {} else if (b) {}|else-if-chain|:2: if (a) … else if — else if を連ねない
7.1.2 でも、ファイル名と違う関数名を同じ行・綴りで報告する|a.ts|const x = 1;@@export function first() {}|one-function-per-file|:2: first — 1 ファイルの関数は 1 つで、関数名 = ファイル名にする
7.1.2 でも、4 段目のネストを同じ行・綴りで報告する|a.ts|const x = 1;@@if (a) {@@  if (b) {@@    if (c) {@@      if (d) {}@@    }@@  }@@}|nesting-depth|:5: if (d) — ブロックのネストは 3 段まで
7.1.2 でも、4 つの引数を同じ行・綴りで報告する|f.ts|const x = 1;@@export function f(this: Window, a: number, b = 2, { c }, ...d) {}|parameter-count|:2: f(a, b, {…}, ...d) — 引数は 3 つまで
7.1.2 でも、グルーピングの入れ子を同じ行・綴りで報告する|a.test.ts|describe('a', () => {@@  describe.each([[1]])('n=%i', n => {});@@});|test-nesting|:2: describe.each('n=%i') — グルーピングの中にグルーピングを置かない
CASES
report_cases_ran "7.1.2 での報告の表" "$cases_before"

bom=$'\xEF\xBB\xBF'
cases_before=$cases_reported
report_reason_cases <<CASES
7.1.2 でも、先頭に BOM のある内容の if の組んだ条件を同じ行・綴りで報告する|a.ts|${bom}const x = 1;@@if (a && b) {}|combined-if-condition|:2: if (a && b) — 条件を名前の付いた変数へ入れる
CASES
report_write_cases <<CASES
pass|7.1.2 でも、先頭に BOM のある内容の、ファイル名と同じ名前の関数は通す|first.ts|${bom}const first = () => 1;
CASES
report_cases_ran "BOM のある内容の表" "$cases_before"

# jq は孤立サロゲートのエスケープを読めないので、入力の JSON を printf で組む。
cases_before=$cases_reported
while IFS='|' read -r expected label statement; do
  fresh_project
  payload="$(printf '{"tool_name":"Write","tool_input":{"file_path":"%s","content":"const s = \\"\\ud800\\";\\n%s"}}' "$project_dir/a.ts" "$statement")"
  report_case "$expected" "$(verdict_in "$project_dir" "$NODE_PATH" <<<"$payload")" "$label"
done <<'CASES'
deny|7.1.2 でも、孤立サロゲートを含む内容の違反を止める|if (a && b) {}
pass|7.1.2 でも、孤立サロゲートを含む内容の違反の無い編集は通す|const x = 1;
CASES
report_cases_ran "孤立サロゲートを含む内容の表" "$cases_before"

exit "$cases_failed"

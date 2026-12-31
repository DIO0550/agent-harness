#!/usr/bin/env bash
#
# TypeScript / JavaScript・Python・Rust のファイルへの Edit / Write / MultiEdit が、次の違反を新しく持ち込むなら拒否する PreToolUse フック
# (rules/naming/naming.md「条件を組んだ式に名前を付ける」「ファイル名」と rules/coding/coding.md「ルール」のネストの上限・「関数のシグネチャ」の引数の上限と
# rules/testing/testing.md「テストの書き方: ネスト禁止」)。
# Python で見るのは下の 3 つ目(連鎖)・5 つ目(ネスト)・6 つ目(引数)だけ、Rust で見るのは 1 つ目から 3 つ目だけ(三項演算子は Rust では
# 値として使う if に当たる)。
#
# - `if` の条件に `&&` / `||` で組んだ式をそのまま置く
# - 三項演算子の中に三項演算子を置く(入れ子・連鎖)
# - `else` に `if` を続ける(`else if` / `elif` の連鎖・`if` 1 文だけを包んだ `else { if … }` / `else:` の直下の `if`)
# - トップレベルの関数を 2 つ以上置く・関数名をファイル名と違う名前にする
# - ブロックのネストを 4 段目に入れる
# - 引数を 4 つ以上取る関数を置く
# - テストのファイルで、グルーピング(describe など)の中にグルーピングを置く
#
# 何を違反とみなすか・どのファイルを 1 ファイル 1 関数から外すか・どのファイルをテストとみなすかは、../library/typescript/githooks/code-style-violations-of.cjs(TS / JS。
# 検出器 lib/code-style-violations.cjs が読み、push 前の検査と共有する)と検出器 lib/python-code-style-violations.py(Python)・lib/rust-code-style-violations.py(Rust)の doc と定数だけが持つ。ここは拡張子で検出器を選び、入力を渡して、報告を deny の JSON にするだけ。
#
# TS / JS の構文解析には対象リポジトリに入っている `typescript` を使い、Python は python3 の `ast` を、Rust は python3 で書いた字句解析を使う。検出器を走らせる処理系
# (node / python3)が使えない・使える `typescript` が無いなら通し、検出器が異常終了したら止める(`block-issue-assign.sh` と同じ非対称)。
#
# 他のフックと部品を共有しない(hooks/README.md「配線」の `lib/case-table.sh` の行)。
set -uo pipefail

hook_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script_detector="$hook_dir/lib/code-style-violations.cjs"
python_detector="$hook_dir/lib/python-code-style-violations.py"
rust_detector="$hook_dir/lib/rust-code-style-violations.py"
rust_path_pattern='"file_path"[[:space:]]*:[[:space:]]*"[^"]*\.rs"'
python_path_pattern='"file_path"[[:space:]]*:[[:space:]]*"[^"]*\.py"'
# 綴りの一覧は ../library/typescript/githooks/script-kind-name-of.cjs の `ScriptKindByExtension` より広くてよい(検出器が絞る)。
script_path_pattern='"file_path"[[:space:]]*:[[:space:]]*"[^"]*\.([cm]?[jt]s|[jt]sx)"'

# 入力のパスの拡張子から、検出器を走らせる処理系を書く。
#
# @param $1 PreToolUse の入力
# @returns `python3`(Python・Rust) / `node`。対象の拡張子でなければ何も書かない
runtime_of() {
  [[ "$1" =~ $python_path_pattern ]] && printf 'python3'
  [[ "$1" =~ $rust_path_pattern ]] && printf 'python3'
  [[ "$1" =~ $script_path_pattern ]] && printf 'node'
  return 0
}

# 入力のパスの拡張子から、走らせる検出器のパスを書く。
#
# @param $1 PreToolUse の入力
# @returns 検出器のパス。対象の拡張子でなければ何も書かない
detector_of() {
  [[ "$1" =~ $python_path_pattern ]] && printf '%s' "$python_detector"
  [[ "$1" =~ $rust_path_pattern ]] && printf '%s' "$rust_detector"
  [[ "$1" =~ $script_path_pattern ]] && printf '%s' "$script_detector"
  return 0
}

# 処理系が検出器を走らせるときに付ける引数を書く。
#
# python3 は `-I` で走らせる(`print_deny` も同じ)。付けないと、検出器は PYTHON* の環境変数(PYTHONPATH 等)が指すモジュールを、
# `-c` で走らせる `print_deny` はそれに加えて作業ディレクトリ(対象リポジトリ)のモジュールを先に読む。読んだ `json.py` が
# import で黙って終わるだけで検出器は違反を見ずに、落ちるだけで `print_deny` は deny の JSON を組めずに素通りする。
#
# @param $1 `runtime_of` が書いた処理系
runtime_flags() {
  case "$1" in
    python3) printf '%s' '-I' ;;
  esac
}

# 検出器を走らせ、最後まで走ったなら標準出力をそのまま書く。
#
# 検出器は違反を見つけたときだけ `[` で始まる報告の行を出して exit 1 で終わる。node も python3 も捕まえていない例外で
# exit 1 で終わるので、報告の行を出さずに 1 で終わったものを「走り切れなかった」とする。
#
# @param $1 処理系 / $2 検出器のパス
# @returns 0 で終わった・報告の行を出して 1 で終わったなら 0、使える `typescript` が無い(exit 3)なら 3、それ以外は 1
detector_report() {
  local runtime="$1" detector="$2" flag output status=0
  flag="$(runtime_flags "$runtime")"
  output="$("$runtime" ${flag:+"$flag"} "$detector")" || status=$?
  [ "$status" -eq 3 ] && return 3
  [ "$status" -eq 0 ] && return 0
  [ "$status" -eq 1 ] || return 1
  grep -q '^\[' <<<"$output" || return 1
  printf '%s' "$output"
}

# deny の JSON を標準出力へ書く。jq の無い環境でも組めるよう、検出器と同じ処理系で組む。
#
# python3 の枝は、理由を UTF-8 として読み、JSON を ASCII だけで書く。ロケールで標準入出力が UTF-8 でなくても
# (LC_ALL=C で UTF-8 モードが無い等)、日本語の理由で読み書きが落ちて素通りしないため。
#
# @param $1 処理系 / $2 deny の理由
print_deny() {
  case "$1" in
    python3)
      printf '%s' "$2" | python3 -I -c '
import json, sys
output = {"hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason": sys.stdin.buffer.read().decode("utf-8")}
print(json.dumps({"hookSpecificOutput": output}))
' ;;
    node)
      printf '%s' "$2" | node -e '
const reason = require("node:fs").readFileSync(0, "utf8");
const output = { hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: reason };
console.log(JSON.stringify({ hookSpecificOutput: output }));
' ;;
  esac
}

input="$(cat)"

runtime="$(runtime_of "$input")"
[ -n "$runtime" ] || exit 0
"$runtime" --version >/dev/null 2>&1 || exit 0
detector="$(detector_of "$input")"
flags="$(runtime_flags "$runtime")"

status=0
report="$(printf '%s' "$input" | detector_report "$runtime" "$detector" 2>/dev/null)" || status=$?
[ "$status" -eq 3 ] && exit 0
if [ "$status" -ne 0 ]; then
  print_deny "$runtime" "コード規約の検査(${detector})が異常終了したため、検査できませんでした。検査していない編集を通さないよう止めました。

標準入力にこの呼び出しの PreToolUse の JSON を渡して \`${runtime} ${flags:+$flags }${detector}\` を走らせ、検出器が落ちた原因を直してください。"
  exit 0
fi
grep -q '^\[' <<<"$report" || exit 0

print_deny "$runtime" "この編集はコード規約の違反を新しく持ち込むため、止めました(書き換え前から在った違反は数えていません)。

${report}

直し方:
- combined-if-condition: 組んだ条件を、何を判定しているかを表す名前の変数へ入れてから \`if\` に置く(Rust で clippy の \`collapsible_if\` に従って入れ子を \`if a && b\` へ畳むと止まるので、名前の付いた変数へ入れる)
- combined-ternary: 2 つ目の分岐は早期 return / 名前を付けた変数へ分ける(Rust の値として使う if の入れ子は、名前を付けた変数か関数へ出す。ブロックの末尾へ移す・\`{ … }\` で包むと見なくなるが、直したことにはならない。\`{ … }\` で包んでよいのは、match の腕・クロージャの本体に直接書いた値を返さない if だけ)
- else-if-chain: 早期 return で \`if\` を並べるか、直和の値なら \`switch\` / \`match\` の網羅へ分ける(Python の \`elif\` と、\`else:\` の直下に \`if\` だけを置いた形も同じ。\`else\` の無い \`if\` / \`else if\` の 2 段と、\`if\` 1 文だけを包んだ \`else { if … }\` も止まる。対称な 2 分岐の \`if\` / \`else\` は通る)
- one-function-per-file: 関数ごとにファイルを分け、ファイル名を関数名にする(例外は検出器の \`OneFunctionExemptions\`)
- nesting-depth: 上限は見直す場所の印。先に除ける場合を早期 return / continue で抜け、残る分岐は条件の整理か直和の型で減らし、それでも深ければ名前が付く単位で関数へ切り出す。深い部分をそのまま別の関数へ移す・条件を \`&&\` で畳むだけでは、直したことにならない(数え直す境界は検出器の doc)
- parameter-count: 常に一緒に渡る値をまとめた型を作って名前を付け、1 つで受け取る。1 件ずつ受け取って呼び出し側でループしているなら、反復を関数の内側へ移す(数える引数は検出器の doc)
- test-nesting: 内側のグルーピングをカテゴリのファイル({対象}.{カテゴリ}.test.<拡張子>)へ分け、ファイル直下にテストを並べる(グルーピングとみなす呼び出しは検出器の doc)

規範は rules/naming/naming.md「条件を組んだ式に名前を付ける」「ファイル名」と rules/coding/coding.md「ルール」「関数のシグネチャ」と rules/testing/testing.md「テストの書き方: ネスト禁止」。"

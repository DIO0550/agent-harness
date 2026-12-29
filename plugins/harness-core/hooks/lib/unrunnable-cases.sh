#!/usr/bin/env bash
#
# 判定表が道具やロケールの欠けで走らせられない行の判定表。道具を欠けさせて code-style の表と文字コードを変えた行を走らせ、
# 環境変数 `CI` が空なら skip の行を出して 0 で終わり、空でなければ NG の行を出して 0 以外で終わるかを確かめる。
# ただし python3 が無いときの文字コードを変えた行は、`CI` が空でも NG の行を出して 0 以外で終わるかを確かめる。
# 道具を外すのに使う `path_without` が、相対・空の項目がある PATH でも、外すコマンドだけを外すかも確かめる。
#
# 使い方: bash plugins/harness-core/hooks/lib/unrunnable-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら扱いが変わっている。

# bash -c へ渡す本文の `$1` などは、その先のシェルで展開させる。
# shellcheck disable=SC2016
set -uo pipefail

lib_dir="$(cd "$(dirname "$0")" && pwd)"
source "$lib_dir/case-table.sh" || exit 1

work_root="$(mktemp -d)" || exit 1
trap 'rm -rf -- "$work_root"' EXIT

# 本物の node を外して npm を消す形で typescript を欠けさせないのは、node の無い手元では node の分岐へ進み、
# NODE_PATH や ~/.node_modules に typescript がある手元では読めてしまうため。
failing_node_dir="$work_root/failing-node"
mkdir -p "$failing_node_dir"
printf '#!/bin/sh\nexit 1\n' >"$failing_node_dir/node"
chmod +x "$failing_node_dir/node"

# 道具を欠けさせた PATH を書く。
#
# @param $1 欠けさせる道具(`typescript` は `exit 1` だけの偽の node を先頭に置き、それ以外は PATH から外す)
path_lacking() {
  case "$1" in
    typescript) printf '%s:%s' "$failing_node_dir" "$PATH" ;;
    *) path_without "$1" "$work_root" ;;
  esac
}

# 判定表の出力と終了コードを、NG で落としたか(`落とす`)skip で通したか(`飛ばす`)に読み替えて書く。
# NG / skip の行の中から語を探す(ok の行のケース名に同じ語があっても拾わない)。
#
# @param $1 判定表の出力 / $2 終了コード / $3 欠けたものを表す語(`typescript が無い` など)
# @returns 語を含む NG の行だけがあり 0 でも 3 でもない終了コードで終われば `落とす`、語を含む skip の行だけがあり 0 で終われば
#          `飛ばす`、それ以外は `exit=<終了コード>(<見つかった行の種類>)`。文字コードを変えた行の本文が 3 で終わったときもこれになる
#          (3 の意味は `stdio-encoding-report-cases.sh` の `encoding_report_outcome`)
skip_verdict() {
  local output="$1" status="$2" missing="$3" ng_line skip_line exit_kind=nonzero
  ng_line="$(grep '^NG ' <<<"$output" | grep -m1 -F -e "$missing")"
  skip_line="$(grep '^skip ' <<<"$output" | grep -m1 -F -e "$missing")"
  [ "$status" -eq 0 ] && exit_kind=zero
  [ "$status" -eq 3 ] && exit_kind=mismatched
  case "$exit_kind ${ng_line:+NG}${skip_line:+skip}" in
    "nonzero NG") printf '落とす' ;;
    "zero skip") printf '飛ばす' ;;
    *) printf 'exit=%s(%s)' "$status" "${ng_line:+NG の行}${skip_line:+skip の行}" ;;
  esac
}

cases_before=$cases_reported
while IFS='|' read -r expected ci tool missing label; do
  output="$(cd "$work_root" && env CI="$ci" PATH="$(path_lacking "$tool")" \
    bash "$lib_dir/code-style-cases.sh" 2>&1)"
  status=$?
  report_case "$expected" "$(skip_verdict "$output" "$status" "$missing")" "$label"
done <<'CASES'
落とす|true|typescript|typescript が無い|CI があるとき、typescript を読めなければ code-style の TS / JS の表を飛ばさず NG にする
落とす|1|typescript|typescript が無い|CI が true 以外の値でも空でなければ、typescript を読めないとき code-style の TS / JS の表を NG にする
落とす|true|node|node が無い|CI があるとき、node が無ければ code-style の TS / JS の表を飛ばさず NG にする
落とす|true|python3|python3 が無い|CI があるとき、python3 が無ければ code-style の表全体を飛ばさず NG にする
飛ばす||typescript|typescript が無い|CI が空なら、typescript を読めないとき code-style の TS / JS の表を飛ばして 0 で終わる
飛ばす||node|node が無い|CI が空なら、node が無いとき code-style の TS / JS の表を飛ばして 0 で終わる
飛ばす||python3|python3 が無い|CI が空なら、python3 が無いとき code-style の表全体を飛ばして 0 で終わる
CASES
report_cases_ran "code-style の表を走らせられない行" "$cases_before"

# 文字コードを変えた行は、何もせず通すフックを `report_stdio_encoding_cases` へ渡して走らせる。
passing_hook="$work_root/passing-hook.sh"
printf 'exit 0\n' >"$passing_hook"
cases_before=$cases_reported
while IFS='|' read -r expected ci tool missing label; do
  output="$(cd "$work_root" && env CI="$ci" PATH="$(path_lacking "$tool")" bash -c \
    'source "$1"; report_stdio_encoding_cases "$2" <<<"pass|何もせず通すフックを通す|{}"; [ "$?" = "$cases_failed" ] || exit 3; exit "$cases_failed"' \
    _ "$lib_dir/case-table.sh" "$passing_hook" 2>&1)"
  status=$?
  report_case "$expected" "$(skip_verdict "$output" "$status" "$missing")" "$label"
done <<'CASES'
落とす|true|localedef|ロケールを作れない|CI があるとき、EUC-JP のロケールを作れなければ EUC-JP の行を NG にする
飛ばす||localedef|ロケールを作れない|CI が空なら、EUC-JP のロケールを作れないとき EUC-JP の行を飛ばして 0 で終わる
落とす||python3|python3 が無い|CI が空でも、python3 が無ければ文字コードを変えた行を NG にする
CASES
report_cases_ran "ロケールか python3 が無くて走らせられない行" "$cases_before"

# `path_without` を走らせる置き場。相対・空の項目がここを指す。
item_root="$work_root/path-items"
mkdir -p "$item_root/bin" "$item_root/other" || exit 1
for command_path in bin/kept bin/dropped other/kept kept dropped; do
  printf '#!/bin/sh\n' >"$item_root/$command_path" || exit 1
  chmod +x "$item_root/$command_path" || exit 1
done

# `kept` と `dropped` のうち、PATH から見つかるものを書く。
#
# @param $1 探す PATH / $2 探すときの作業ディレクトリ
# @returns 見つかった名前を `,` でつないだもの。無ければ `無し`
commands_found_in() {
  local name found=""
  for name in kept dropped; do
    (cd "$2" && PATH="$1" type -P "$name" >/dev/null) && found="${found:+$found,}$name"
  done
  printf '%s' "${found:-無し}"
}

# 表は `PATH の頭に足すもの|PATH の末尾に足すもの|ケース名`。
cases_before=$cases_reported
while IFS='|' read -r path_head path_tail label; do
  path_left="$(cd "$item_root" && PATH="$path_head$PATH$path_tail" path_without dropped "$work_root")"
  report_case "同じ場所:kept 別の場所:kept" \
    "同じ場所:$(commands_found_in "$path_left" "$item_root") 別の場所:$(commands_found_in "$path_left" /)" "$label"
done <<'CASES'
bin:||外すコマンドを持つ相対の項目があるとき、同じ場所のほかのコマンドは残り、外すコマンドだけが外れる
other:||外すコマンドを持たない相対の項目は、別の場所で走らせても同じ場所を指す
.:||`.` の項目があるとき、同じ場所のほかのコマンドは残り、外すコマンドだけが外れる
:||先頭に空の項目があるとき、作業ディレクトリのほかのコマンドは残り、外すコマンドだけが外れる
/nonexistent::||途中に空の項目があるとき、作業ディレクトリのほかのコマンドは残り、外すコマンドだけが外れる
|:|末尾に空の項目があるとき、作業ディレクトリのほかのコマンドは残り、外すコマンドだけが外れる
CASES
report_cases_ran "相対・空の項目がある PATH からコマンドを外す行" "$cases_before"

exit "$cases_failed"

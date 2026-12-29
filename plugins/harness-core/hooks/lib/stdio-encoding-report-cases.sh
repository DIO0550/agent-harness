#!/usr/bin/env bash
#
# 判定表の補助 `report_stdio_encoding_cases`(`case-table.sh`)の判定表。置き場づくりの道具や localedef を偽物に替え、
# 決まった理由で止める・常に通す・UTF-8 のときだけ止める・UTF-8 以外のときだけ止める・UTF-8 のときだけ異常終了する・
# UTF-8 以外のときだけ異常終了する・UTF-8 のときは異常終了しそれ以外は決まった理由で止める偽のフックを
# 渡して、補助が黙って ok にせず NG を出すか(どの語で出すか)、出してはいけないときに ok のまま終わるかを確かめる。
# 補助と `report_cases_ran` の戻り値が `cases_failed` と食い違わないかも見る。
#
# 使い方: bash plugins/harness-core/hooks/lib/stdio-encoding-report-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら扱いが変わっている。

# 書き出す偽のコマンドと bash -c へ渡す本文の `$` は、その先のシェルで展開させる。
# shellcheck disable=SC2016
set -uo pipefail

lib_dir="$(cd "$(dirname "$0")" && pwd)"
source "$lib_dir/case-table.sh" || exit 1

work_root="$(mktemp -d)" || exit 1
trap 'rm -rf -- "$work_root"' EXIT

# 偽のフック。どれも python3 を `-I` で呼ぶ本物のフックと同じ形で、標準出力の文字コードを見て止めるか・異常終了するかを決める。
# python3 へ渡す本文を ASCII に限るのは、標準入出力が ASCII の python3 は非 ASCII のコマンドラインを読めずに 1 で終わるため(実測)。
hooks_dir="$work_root/hooks"
mkdir -p "$hooks_dir" || exit 1

# 偽のフックを 1 本書く。
#
# @param $1 フックの名前(表の 3 列目) / $2 止める条件 / $3 1 で終わる条件(省けば終わらない。止める条件より先に見る)
#        条件は python の式で、`utf8` が標準出力の文字コードが UTF-8 かを表す
write_encoding_hook() {
  local name="$1" deny_when="$2" exit_when="${3:-False}"
  cat >"$hooks_dir/$name.sh" <<SH || exit 1
python3 -I -c '
import json, sys
utf8 = sys.stdout.encoding.lower().replace("-", "") == "utf8"
if $exit_when:
    sys.exit(1)
if $deny_when:
    print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "deny",
                      "permissionDecisionReason": "denied by a fake hook"}}))
'
SH
}
write_encoding_hook always 'True'
write_encoding_hook never 'False'
write_encoding_hook utf8_only 'utf8'
write_encoding_hook non_utf8_only 'not utf8'
write_encoding_hook utf8_exit 'False' 'utf8'
write_encoding_hook deny_or_utf8_exit 'True' 'utf8'
write_encoding_hook non_utf8_exit 'False' 'not utf8'

# 偽の道具の組。ディレクトリ名が表の 2 列目で、PATH の先頭に置く。`chmod` / `mkdir` / `cat` は何もせず 1 で終わる。
# `localedef-fails` の `localedef` は本物でロケールを作ってから 1 で終わる(警告で 0 以外を返す形)。`localedef-empty` の
# `localedef` は中身の無い `LC_CTYPE` だけを置いて 0 で終わる(ロケールのファイルはあるが使えない形)。本物のパスは本文へ埋めず
# 環境変数で渡す(理由は `case-table.sh` の `place_encoding_pythons`)。
tools_dir="$work_root/tools"
for tool_set in chmod mkdir cat localedef-fails localedef-empty; do
  mkdir -p "$tools_dir/$tool_set" || exit 1
done
for tool in chmod mkdir cat; do
  printf '#!/bin/sh\nexit 1\n' >"$tools_dir/$tool/$tool" || exit 1
done
printf '#!/bin/sh\n"${REAL_LOCALEDEF:?}" "$@"\nexit 1\n' >"$tools_dir/localedef-fails/localedef" || exit 1
printf '#!/bin/sh\nfor target; do :; done\nmkdir -p "$target" && : >"$target/LC_CTYPE"\n' \
  >"$tools_dir/localedef-empty/localedef" || exit 1
chmod +x "$tools_dir/chmod/chmod" "$tools_dir/mkdir/mkdir" "$tools_dir/cat/cat" \
  "$tools_dir/localedef-fails/localedef" "$tools_dir/localedef-empty/localedef" || exit 1
real_localedef="$(command -v localedef)" || real_localedef=""

# EUC-JP のロケールをこの手元で作れ、python3 がそのロケールで EUC-JP として書くか。できなければ EUC-JP の行は skip になり、
# `通す` を期待するケースは見られない。
locale_probe="$work_root/locale-probe"
locale_available=""
mkdir -p "$locale_probe" || exit 1
[ -n "$real_localedef" ] &&
  "$real_localedef" -i ja_JP -f EUC-JP "$locale_probe/ja_JP.eucJP" >/dev/null 2>&1
env LOCPATH="$locale_probe" LC_ALL=ja_JP.eucJP python3 -I -X utf8=0 -c \
  'import codecs, sys; sys.exit(codecs.lookup(sys.stdout.encoding).name != "euc_jp")' 2>/dev/null &&
  locale_available=1

# 補助を走らせ終えた出力と終了コードを、NG で落としたか・skip で飛ばしたか・ok のまま通したかに読み替えて書く。
#
# @param $1 補助の出力 / $2 終了コード(3 は、補助の戻り値と `cases_failed` が食い違ったことを表す)
# @returns NG の行があり 0 でも 3 でもない終了コードで終われば `落とす(<最初の NG の行の got>)`(`got=` の無い行は、1 件も走っていない行なら
#          `落とす(空振り)`)、NG の行が無く skip の行があり 0 で終われば `飛ばす`、どちらも無く 0 で終われば `通す`、
#          それ以外は `exit=<終了コード>(<見つかった行の種類>)`
encoding_report_outcome() {
  local output="$1" status="$2" ng_line skip_line got exit_kind=nonzero
  ng_line="$(grep -m1 '^NG ' <<<"$output")"
  skip_line="$(grep -m1 '^skip ' <<<"$output")"
  [ "$status" -eq 0 ] && exit_kind=zero
  [ "$status" -eq 3 ] && exit_kind=mismatched
  case "$exit_kind ${ng_line:+NG}${skip_line:+skip}" in
    "nonzero NG" | "nonzero NGskip") ;;
    "zero skip") printf '飛ばす'; return 0 ;;
    "zero ") printf '通す'; return 0 ;;
    *) printf 'exit=%s(%s)' "$status" "${ng_line:+NG の行}${skip_line:+skip の行}"; return 0 ;;
  esac
  if [[ "$ng_line" == *" got="* ]]; then
    got="${ng_line#* got=}"
    printf '落とす(%s)' "${got%%  *}"
    return 0
  fi
  [[ "$ng_line" == *"1 件も走っていない"* ]] && { printf '落とす(空振り)'; return 0; }
  printf '落とす(%s)' "$ng_line"
}

# 表は `期待|偽の道具の組(無ければ -)|偽のフック|ケース名|補助へ渡す表の行(空なら行を渡さない)`。
# 補助を呼ぶ前に 1 件報告しておくのは、`cases_reported` が 0 のままだと、補助が回す前の件数を控えずに 0 と比べても空の表を
# NG にできてしまうため。
cases_before=$cases_reported
while IFS='|' read -r expected tool_set hook label table_row; do
  if [ "$expected" = 通す ] && [ -z "$locale_available" ]; then
    report_unrunnable "$expected" ロケールを作れない "$label"
    continue
  fi
  tool_path="$PATH"
  [ "$tool_set" = - ] || tool_path="$tools_dir/$tool_set:$PATH"
  output="$(cd "$work_root" && env CI= REAL_LOCALEDEF="$real_localedef" PATH="$tool_path" bash -c \
    'source "$1"; report_case pass pass 補助を呼ぶ前の1件; if [ -n "$3" ]; then report_stdio_encoding_cases "$2" <<<"$3"; else report_stdio_encoding_cases "$2" </dev/null; fi; [ "$?" = "$cases_failed" ] || exit 3; exit "$cases_failed"' \
    _ "$lib_dir/case-table.sh" "$hooks_dir/$hook.sh" "$table_row" 2>&1)"
  status=$?
  report_case "$expected" "$(encoding_report_outcome "$output" "$status")" "$label"
done <<'CASES'
通す|-|always|置き場を作れて、どの文字コードでも同じ理由で止めるなら、deny の行を ok のまま通す|deny|同じ理由で止める|{}
落とす(error(置き場づくり))|chmod|always|python3 のラッパを実行できるようにできなければ、フックを走らせず error(置き場づくり) の NG にする|deny|同じ理由で止める|{}
落とす(error(置き場づくり))|mkdir|always|ロケールの置き場を作れなければ、フックを走らせず error(置き場づくり) の NG にする|deny|同じ理由で止める|{}
落とす(error(置き場づくり))|cat|never|python3 のラッパの本文を書けなければ、フックを走らせず error(置き場づくり) の NG にする|pass|常に通す|{}
落とす(基準が deny の pass)|-|utf8_only|pass の行でも、UTF-8 のときだけ止まるなら基準との食い違いとして NG にする|pass|UTF-8 のときだけ止めるフックを通す|{}
落とす(error(基準=error(exit=1)))|-|utf8_exit|基準が異常終了するなら、pass の行も NG にする|pass|UTF-8 のときだけ異常終了するフックを通す|{}
落とす(error(基準=error(exit=1)))|-|deny_or_utf8_exit|基準が異常終了するなら、deny の行も NG にする|deny|UTF-8 のときだけ異常終了し、それ以外は同じ理由で止める|{}
落とす(基準が pass の deny)|-|non_utf8_only|UTF-8 のときは通り、文字コードを変えると止まるなら、基準の失敗ではなく対象の deny として NG にする|pass|UTF-8 以外のときだけ止めるフックを通す|{}
落とす(error(exit=1))|-|non_utf8_exit|UTF-8 のときは通り、文字コードを変えると異常終了するなら、その終了コードの error の NG にする|pass|UTF-8 以外のときだけ異常終了するフックを通す|{}
落とす(空振り)|-|always|先に報告したケースがあっても、表の行が 1 件も無ければ NG にする|
通す|localedef-fails|always|localedef が 0 以外で終わってもロケールができていれば、EUC-JP の行を飛ばさず走らせる|deny|同じ理由で止める|{}
飛ばす|localedef-empty|always|ロケールのファイルができても python3 が EUC-JP で書けなければ、EUC-JP の行を走らせず飛ばす|deny|同じ理由で止める|{}
CASES
report_cases_ran "標準入出力の文字コードを変えた表の補助のケース" "$cases_before"

output="$(bash -c 'source "$1"; report_cases_ran 表 ""; [ "$?" = "$cases_failed" ] || exit 3; exit "$cases_failed"' \
  _ "$lib_dir/case-table.sh" 2>&1)"
status=$?
report_case "落とす(NG   表 を回す前の件数が数値ではない(空))" "$(encoding_report_outcome "$output" "$status")" \
  "回す前の件数が空なら、\`report_cases_ran\` は NG を出して 1 を返す"

exit "$cases_failed"

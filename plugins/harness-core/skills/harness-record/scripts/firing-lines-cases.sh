#!/usr/bin/env bash
#
# `firing-lines.sh` の判定表。発火ログを本物の `record-firings.sh` に書かせてから変換し、出た行と終了コードが期待どおりかを
# 1 コマンドで確かめる。2 本はログのパスを各自で組み立てるので、その綴りが揃っていることもここで守る。
#
# 使い方: bash plugins/harness-core/skills/harness-record/scripts/firing-lines-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら判定が変わっている。
#
# 期待は `one_line` が書く 1 行。報告は `hooks/lib/case-table.sh` の `report_case` だけを使う。

# 期待の中のバッククォートは記録の Markdown の字句で、展開させない。
# shellcheck disable=SC2016
set -uo pipefail

scripts_dir="$(cd "$(dirname "$0")" && pwd)"
script="$scripts_dir/firing-lines.sh"
plugin_root="$(cd "$scripts_dir/../../.." && pwd)"
# shellcheck source=../../../hooks/lib/case-table.sh
source "$plugin_root/hooks/lib/case-table.sh" || exit 1

work="$(mktemp -d)" || exit 1
trap 'rm -rf "$work"' EXIT
mkdir "$work/tmp" "$work/fakes" || exit 1
export TMPDIR="$work/tmp"

# セッションの出来事を、起きた順に `record-firings.sh` へ流す。
#
# @param $1 セッションの ID
# @param $2 以降 出来事。`session` はセッションの開始、`agent:<名前>` はサブエージェントの起動、それ以外はスキルの起動
record_events() {
  local session="$1" event fields
  shift
  for event in "$@"; do
    case "$event" in
      session) fields='"hook_event_name":"SessionStart"' ;;
      agent:*) fields='"hook_event_name":"PostToolUse","tool_name":"Agent","tool_input":{"subagent_type":"'"${event#agent:}"'"}' ;;
      *) fields='"hook_event_name":"PostToolUse","tool_name":"Skill","tool_input":{"skill":"'"$event"'"}' ;;
    esac
    printf '{"session_id":"%s",%s}' "$session" "$fields" | bash "$plugin_root/hooks/record-firings.sh"
  done
}

# 出力と終了コードを 1 行にまとめて書く。
#
# @param $1 出力。改行は ` / ` に、空なら `空` に置き換える
# @param $2 終了コード。` exit=<終了コード>` で続ける
one_line() {
  local output="${1:-空}"
  printf '%s exit=%s' "${output//$'\n'/ / }" "$2"
}

# 発火ログを変換した結果を `one_line` の形で書く。
#
# @param $1 セッションの ID
converted() {
  local output
  output="$(bash "$script" "$1")"
  one_line "$output" "$?"
}

unmeasured='- 発火: 計測対象外(フック不発) exit=0'

record_events only-heading session
report_case '- 発火: 無し exit=0' "$(converted only-heading)" "見出しだけのログは「無し」になる"

record_events another session agent:code-reviewer
record_events mixed session agent:planner arena arena
report_case '- 発火: `planner` 1回 / - 発火: `arena` 2回 exit=0' "$(converted mixed)" \
  "スキルとエージェントの発火を、名前ごとに回数をまとめて初めて出た順に並べる"

record_events prefixed session harness-core:arena arena
report_case '- 発火: `arena` 2回 exit=0' "$(converted prefixed)" "前置き harness-core: の付いた起動と素の名前の起動が、1 つの名前にまとまる"

record_events missing-but-similar session arena
report_case "$unmeasured" "$(converted missing)" "別の ID のログがあっても、指定した ID のログが無ければ計測対象外になる"

: >"$TMPDIR/agent-harness-firings-empty.log"
report_case "$unmeasured" "$(converted empty)" "空のログは計測対象外になる"

record_events no-heading arena
report_case "$unmeasured" "$(converted no-heading)" "発火の行があっても見出しが無ければ計測対象外になる"

record_events late-heading arena session
report_case "$unmeasured" "$(converted late-heading)" "見出しが先頭に無ければ計測対象外になる"

# ID が空の入力は、フックが `unknown` のログへ書く。
record_events "" session arena
report_case "$unmeasured" "$(converted "")" "ID が空なら、見出しも発火もある unknown のログを読まない"

record_events resumed session arena session arena
report_case '- 発火: `arena` 2回 exit=0' "$(converted resumed)" "途中で再開して見出しが 2 つあるログも、発火をまとめて数える"

record_events many-names session zeta agent:planner alpha arena commit
report_case '- 発火: `zeta` 1回 / - 発火: `planner` 1回 / - 発火: `alpha` 1回 / - 発火: `arena` 1回 / - 発火: `commit` 1回 exit=0' \
  "$(converted many-names)" "名前が 5 つあっても、初めて出た順に並べる"

record_events same-name session arena agent:arena
report_case '- 発火: `arena` 2回 exit=0' "$(converted same-name)" "同じ名前のスキルとエージェントは、1 つの名前にまとめる"

printf '\tsession\tno-time\n\tskill\tarena\n' >"$TMPDIR/agent-harness-firings-no-time.log"
report_case '- 発火: `arena` 1回 exit=0' "$(converted no-time)" "時刻の列が空のログも、見出しと発火を読む"

# TMPDIR が無いときの置き場所は本物の /tmp なので、ほかの実行と重ならない ID にし、書く前に片付けを仕掛ける。
default_place_session="firing-lines-cases-$$"
trap 'rm -rf "$work"; rm -f "/tmp/agent-harness-firings-$default_place_session.log"' EXIT
(unset TMPDIR; record_events "$default_place_session" session arena)
report_case '- 発火: `arena` 1回 exit=0' "$(unset TMPDIR; converted "$default_place_session")" \
  "TMPDIR が無くても、フックが書いたログを読む"

printf '#!/bin/sh\nexit 1\n' >"$work/fakes/awk"
chmod +x "$work/fakes/awk"
record_events broken session arena
got="$(PATH="$work/fakes:$PATH" converted broken)"
[ "${got##* }" = exit=0 ] || got="${got% *} 失敗"
report_case "空 失敗" "$got" "集計に失敗したら、何も書かずに 0 以外で終わる"

# 変換した行を貼った記録を、写した `count.sh` に数えさせる。
#
# @returns 計測できた記録の本数と、名前ごとの回数を、`one_line` の形で書く
shrink_counts() {
  local records="$work/repo/harness/records" number session output status
  mkdir -p "$records"
  cp "$plugin_root/../../harness/records/count.sh" "$records/"
  for number in 1 2 3 4 5 6 7 8 9 10 11; do
    session=mixed
    [ "$number" -ne 10 ] || session=only-heading
    [ "$number" -ne 11 ] || session=missing
    bash "$script" "$session" >"$records/pr-$number.md"
  done
  output="$(HARNESS_CORE_ROOT="$plugin_root" bash "$records/count.sh" --shrink)"
  status=$?
  output="$(sed -n -e 's/^ *発火を計測できた記録: /計測 /p' \
    -e '/計測した記録での発火回数:/,/発火 0 の/s/^ *\([a-z-]*\)  *\([0-9]* 回\)$/\1 \2/p' <<<"$output")"
  one_line "$output" "$status"
}

report_case "計測 10 本 / arena 18 回 / planner 9 回 exit=0" "$(shrink_counts)" \
  "count.sh --shrink が、出した行から計測できた記録の本数と名前ごとの回数を読む"

exit "$cases_failed"

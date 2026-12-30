#!/usr/bin/env bash
#
# 1 つのセッションの発火ログを、記録の「発火」に貼る行へ変換する。`harness-record` の Step 1 が呼ぶ。
# ログは `hooks/record-firings.sh` が書いた `${TMPDIR:-/tmp}/agent-harness-firings-<session_id>.log`。
#
# 使い方: bash firing-lines.sh <session_id>   # ID が分からなければ空文字を渡す(計測対象外になる)
#
# 標準出力(どれか 1 つの形):
#   - 発火: `<名前>` <回数>回             1 行に 1 つ。スキルとエージェントを名前ごとにまとめ、初めて出た順に並べる
#   - 発火: 無し                          見出しだけで、発火の行が無い
#   - 発火: 計測対象外(フック不発)        ログが無いか、1 行目が見出し(2 列目が `session`)でない
#
# @returns 行を書けたら 0(計測対象外も含む)。集計に失敗したら標準出力に何も出さず 0 以外
set -uo pipefail

unmeasured='- 発火: 計測対象外(フック不発)'
log_file="${TMPDIR:-/tmp}/agent-harness-firings-${1:-}.log"
if [ ! -f "$log_file" ]; then
  printf '%s\n' "$unmeasured"
  exit 0
fi

lines="$(awk -F '\t' -v unmeasured="$unmeasured" '
  NR == 1 && $2 == "session" { headed = 1 }
  $2 == "skill" || $2 == "agent" {
    if (!($3 in fired)) names[++kinds] = $3
    fired[$3]++
  }
  END {
    if (!headed) { print unmeasured; exit }
    if (!kinds) print "- 発火: 無し"
    for (i = 1; i <= kinds; i++) printf "- 発火: `%s` %d回\n", names[i], fired[names[i]]
  }
' <"$log_file")" || exit 1
printf '%s\n' "$lines"

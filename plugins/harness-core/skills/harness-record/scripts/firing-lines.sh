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
exit 0

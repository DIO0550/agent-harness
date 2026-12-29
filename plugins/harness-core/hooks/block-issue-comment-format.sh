#!/usr/bin/env bash
#
# 自リポジトリの Issue コメントの先頭 2 行(見出しとセッション URL)を検査する PreToolUse フック
# (`implementation-flow` の issue-comment-format.md)。呼び出しの読み方と書式は lib/issue-comment-format-violations.py が持つ。
#
# python3 が使えなければ通し、検出器が異常終了したら止める(`block-issue-without-flow-kind.sh` と同じ非対称)。
# python3 は 3 か所とも `-I` で走らせる(検出器と deny の出力の理由は block-code-style-violation.sh の `runtime_flags`)。
#
# 他のフックと部品を共有しない(hooks/README.md「配線」の `lib/case-table.sh` の行)。
set -uo pipefail

input="$(cat)"
[[ "$input" == *issue* ]] || exit 0

hook_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
detector="$hook_dir/lib/issue-comment-format-violations.py"

# python3 が実際に起動できるか。`command -v` は、PATH に居るが起動すると落ちる python3 も見つけてしまう。
python3_usable() {
  python3 -I -c '' >/dev/null 2>&1
}

# 検出器を走らせ、最後まで走ったなら標準出力をそのまま書く。0 で終わったもの・`[` で始まる報告の行を出して
# 1 で終わったものだけを「走り切った」とする(理由は block-issue-without-flow-kind.sh の同じ関数)。
#
# @param $@ 検出器へ渡す引数
# @returns 走り切ったなら 0、それ以外は 1
detector_report() {
  local output status=0 ran_through=0
  output="$(python3 -I "$detector" "$@")" || status=$?
  [ "$status" -eq 0 ] && ran_through=1
  [ "$status" -eq 1 ] && grep -q '^\[' <<<"$output" && ran_through=1
  [ "$ran_through" -eq 1 ] || return 1
  printf '%s' "$output"
}

# deny の JSON を標準出力へ書く。jq の無い環境では exit 127 で素通りになるので、python3 で組む。
#
# $1 deny の理由
print_deny() {
  printf '%s' "$1" | python3 -I -c '
import json, sys
output = {"hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason": sys.stdin.buffer.read().decode("utf-8")}
print(json.dumps({"hookSpecificOutput": output}))
'
}

python3_usable || exit 0

# origin は対象リポジトリ(CLAUDE_PROJECT_DIR)から読む(理由は block-issue-without-flow-kind.sh の同じ箇所)。
# fetch が使う最初の URL を、insteadOf の適用前に読む。接続用の書き換えで検査対象を変えないため。
IFS= read -r -d '' origin_url < <(git -C "${CLAUDE_PROJECT_DIR:-.}" config --null --get-all remote.origin.url 2>/dev/null) || true

if ! report="$(printf '%s' "$input" | detector_report --origin-url "${origin_url:-}" 2>/dev/null)"; then
  print_deny "Issue コメントの書式の検査(${detector})が異常終了したため、検査できませんでした。検査していない投稿を通さないよう止めました。"
  exit 0
fi
[ -n "$report" ] || exit 0
print_deny "$report"

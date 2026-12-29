#!/usr/bin/env bash
#
# 自リポジトリの Issue に assignee を付ける呼び出し(`mcp__github__issue_write` の `assignees` /
# `gh issue create --assignee` / `gh issue edit --add-assignee` / `gh api` の assignees)を拒否する PreToolUse フック
# (`rules/process/process.md`「Issue に紐づいて起動したら、セッションの URL を Issue に残す」。`parallel-issue-work`)。
#
# どの形を assign とみなすかは、検出器 lib/issue-assign-violations.py の docstring だけが持つ。ここは入力を
# 渡して、報告を deny の JSON にするだけ。
#
# python3 が使えなければ通し、検出器が異常終了したら止める(`block-issue-without-flow-kind.sh` と同じ非対称)。
# python3 は 3 か所とも `-I` で走らせる(検出器と deny の出力の理由は block-code-style-violation.sh の `runtime_flags`)。
#
# 他のフックと部品を共有しない(hooks/README.md「配線」の `lib/case-table.sh` の行)。
set -uo pipefail

hook_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
detector="$hook_dir/lib/issue-assign-violations.py"

# python3 が実際に起動できるか。`command -v` は、PATH に居るが起動すると落ちる python3 も見つけてしまう。
python3_usable() {
  python3 -I -c '' >/dev/null 2>&1
}

# 検出器を走らせ、最後まで走ったなら標準出力をそのまま書く。
#
# 検出器は違反を見つけたときだけ `[` で始まる報告の行を出して exit 1 で終わる。Python は捕まえていない例外
# (traceback)でも exit 1 で終わるので、報告の行を出さずに 1 で終わったもの・0 と 1 以外で終わったものを
# 「走り切れなかった」とする。
#
# @param $@ 検出器へ渡す引数
# @returns 0 で終わった・報告の行を出して 1 で終わったなら 0、それ以外は 1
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

input="$(cat)"

# assign の入力は、どの形でも `issue` を含む(ツール名・サブコマンド・エンドポイント)。`assignee` だけで絞ると
# `gh issue create -a` を取りこぼす。検出器より広く絞り、無関係な呼び出しで python3 を起動しない。
[[ "$input" == *issue* ]] || exit 0

python3_usable || exit 0

# origin は対象リポジトリ(CLAUDE_PROJECT_DIR)から読む。理由は block-issue-without-flow-kind.sh の同じ箇所。
origin_url="$(git -C "${CLAUDE_PROJECT_DIR:-.}" remote get-url origin 2>/dev/null || true)"

if ! report="$(printf '%s' "$input" | detector_report --origin-url "$origin_url" 2>/dev/null)"; then
  print_deny "Issue の assign の検査(${detector})が異常終了したため、検査できませんでした。検査していない assign を通さないよう止めました。

標準入力にこの呼び出しの PreToolUse の JSON を渡して \`python3 -I ${detector} --origin-url <origin の URL>\` を走らせ、検出器が落ちた原因を直してください。"
  exit 0
fi
grep -q '^\[' <<<"$report" || exit 0

print_deny "Issue に assignee を付ける呼び出しのため、止めました。

${report}"

#!/usr/bin/env bash
#
# `hooks/hooks.json` の配線の判定表。期待する (イベント; matcher; スクリプト) の組を下の表に持ち、hooks.json から
# 取り出した組と過不足なく照合する。あわせて、`hooks/` 直下のスクリプトがすべて配線されていること・command が
# 指すスクリプトが実在すること・command の形を確かめる。
#
# 使い方: bash plugins/harness-core/hooks/lib/hooks-wiring-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら配線が変わっている。
#
# 他の判定表は JSON を実物のフックへ直接流すので、配線が切れていても表だけは全件通る。綴りがあるかを grep で
# 見るだけでは、別のイベントや広い matcher へ移してあっても通ってしまうので、イベントと matcher の完全一致で
# 組を見る。`claude plugin validate --strict` は、command が存在しないスクリプトを指していても通す。
#
# 報告は `lib/case-table.sh` の `report_case`。hooks.json の読み取りに python3 を使う。
set -uo pipefail

lib_dir="$(cd "$(dirname "$0")" && pwd)"
source "$lib_dir/case-table.sh" || exit 1
hooks_dir="$(cd "$lib_dir/.." && pwd)"
plugin_root="$(cd "$hooks_dir/.." && pwd)"

# 期待する配線。1 行 1 組で `イベント|matcher|スクリプト`。matcher を持たないイベントは空にする。
wiring="$(cat <<'WIRING'
PreToolUse|Bash|hook-canary.sh
SessionStart||session-url-notice.sh
SessionStart||wire-githooks.sh
SessionStart||record-firings.sh
PreToolUse|Bash|block-git-during-verification-agent.sh
PreToolUse|Bash|block-git-add-all.sh
PreToolUse|Bash|block-commit-md-heading.sh
PreToolUse|Bash|block-run-without-install.sh
PreToolUse|Task|Agent|track-verification-agent-activity.sh
PreToolUse|Edit|Write|block-parent-session-edit.sh
PreToolUse|Edit|Write|MultiEdit|NotebookEdit|block-protected-branch-edit.sh
PreToolUse|Edit|Write|MultiEdit|block-code-style-violation.sh
PreToolUse|Edit|Write|MultiEdit|block-lint-suppression.sh
PreToolUse|Bash|mcp__github__issue_write|block-issue-without-flow-kind.sh
PreToolUse|Bash|mcp__github__issue_write|block-issue-assign.sh
PreToolUse|Bash|mcp__github__add_issue_comment|mcp__github__update_issue_comment|block-issue-comment-format.sh
PostToolUse|Bash|mcp__github__merge_pull_request|post-merge-review.sh
PostToolUse|Skill|Task|Agent|record-firings.sh
PostToolUse|Task|Agent|track-verification-agent-activity.sh
PostToolUse|Edit|Write|MultiEdit|post-edit-rust.sh
WIRING
)"

# hooks.json を読み、照合の結果を `期待|判定|ケース名` の 1 行ずつで出す。matcher は `|` を含むので、表の行は
# 最初の `|` でイベント、最後の `|` でスクリプトを切り、間を matcher とする。
#
# 引数は hooks.json のパス、プラグインのルート、`hooks/` のパス。期待する配線は標準入力から読む。
wiring_reader="$(cat <<'PY'
import collections
import json
import os
import re
import sys

hooks_json, plugin_root, hooks_dir = sys.argv[1:4]
COMMAND_FORM = re.compile(r'^bash "\$\{CLAUDE_PLUGIN_ROOT\}/hooks/([A-Za-z0-9_.-]+\.sh)"$')
PLUGIN_PATH = re.compile(r'\$\{CLAUDE_PLUGIN_ROOT\}/([^"\s]+\.sh)')

expected = []
for line in sys.stdin.read().splitlines():
    if not line:
        continue
    event, rest = line.split("|", 1)
    matcher, script = rest.rsplit("|", 1)
    expected.append((event, matcher, script))

with open(hooks_json, encoding="utf-8") as f:
    hooks = json.load(f)["hooks"]

commands = []
for event, entries in hooks.items():
    for entry in entries:
        for hook in entry.get("hooks", []):
            commands.append((event, entry.get("matcher", ""), hook.get("command", "")))

wired = collections.Counter()
for event, matcher, command in commands:
    form = COMMAND_FORM.match(command)
    if form:
        wired[(event, matcher, form.group(1))] += 1


def place(event, matcher):
    return f"{event}（matcher 無し）" if matcher == "" else f"{event} の {matcher}"


for event, matcher, script in expected:
    count = wired[(event, matcher, script)]
    got = "missing" if count == 0 else "wired" if count == 1 else "duplicated"
    print(f"wired|{got}|{place(event, matcher)} から {script} がちょうど 1 回呼ばれている")

wired_scripts = {script for (_, _, script) in wired}
scripts = sorted(name for name in os.listdir(hooks_dir) if name.endswith(".sh"))
unwired = [name for name in scripts if name not in wired_scripts]
print(f"0|{len(unwired)}|hooks/ 直下の *.sh はすべて hooks.json から呼ばれている")

absent = []
for _, _, command in commands:
    for path in PLUGIN_PATH.findall(command):
        if not os.path.isfile(os.path.join(plugin_root, path)):
            absent.append(path)
print(f"0|{len(absent)}|command が指すスクリプトはすべて実在する")

unexpected = [key for key in wired if key not in set(expected)]
print(f"0|{len(unexpected)}|表に無い組が hooks.json に無い（二重配線・matcher の拡大）")

malformed = [command for _, _, command in commands if not COMMAND_FORM.match(command)]
print(f'0|{len(malformed)}|command はすべて bash "${{CLAUDE_PLUGIN_ROOT}}/hooks/<名前>.sh" の形')
PY
)"

verdicts="$(printf '%s\n' "$wiring" | python3 -c "$wiring_reader" "$hooks_dir/hooks.json" "$plugin_root" "$hooks_dir" 2>&1)"
status=$?

if [ "$status" -ne 0 ]; then
  printf 'NG   hooks.json を読めなかった(exit=%s)\n%s\n' "$status" "$verdicts"
  exit 1
fi

cases_before=$cases_reported
while IFS='|' read -r expected decision label; do
  [ -n "$label" ] || continue
  report_case "$expected" "$decision" "$label"
done <<<"$verdicts"
report_cases_ran hooks-wiring "$cases_before"

exit "$cases_failed"

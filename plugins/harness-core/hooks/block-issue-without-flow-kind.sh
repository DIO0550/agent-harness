#!/usr/bin/env bash
#
# Issue を作る呼び出し(`gh issue create` / `gh api` の issues への POST / `mcp__github__issue_write` の create)が、
# 作業の種類か本文の共通節が揃っていなければ拒否する PreToolUse フック(`implementation-flow` フェーズ 1「種類の確定」の手順 4)。
#
# 何を満たせば通すか・どの形を作成とみなすか・行の書式は、検出器 lib/issue-flow-kind-violations.py の
# docstring と定数だけが持つ。ここは入力を渡して、報告を deny の JSON にするだけ。
#
# python3 が使えなければ通し、検出器が異常終了したら止める。使えないのは環境の側で、止めても直す手が無い。
# 異常終了は検出器の側で、通すと検査していない作成が黙って通る。
# python3 は 3 か所とも `-I` で走らせる(検出器と deny の出力の理由は block-code-style-violation.sh の `runtime_flags`)。
#
# 他のフックと部品を共有しない(hooks/README.md「配線」の `lib/case-table.sh` の行)。
set -uo pipefail

hook_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
detector="$hook_dir/lib/issue-flow-kind-violations.py"

# python3 が実際に起動できるか。`command -v` は、PATH に居るが起動すると落ちる python3 も見つけてしまう。
# 起動できないときは `print_deny` も JSON を組めずに通るので、この確かめを消しても判定は変わらない
# (判定表の 91 はどちらでも通る)。消さないのは、通す理由を「検査できなかった」の deny と取り違えないため。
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

# 作成の入力は、どの形でも `issue` を含む(ツール名・サブコマンド・エンドポイント)。検出器より広く絞り、
# 無関係な呼び出しで python3 を起動しない。
[[ "$input" == *issue* ]] || exit 0

python3_usable || exit 0

# origin は対象リポジトリ(CLAUDE_PROJECT_DIR)から読む。プラグインのフックはプラグインのフォルダに置かれ、置き場所の
# origin は対象リポジトリのものではない。複数のリポジトリを並べて開く起動では git でない親ディレクトリになって
# 空になり、検出器はすべてを自分のリポジトリとして厳しい側へ倒す。CLAUDE_PROJECT_DIR が空なら作業ディレクトリへ逃がす
# (空なら通す block-parent-session-edit.sh と逆)。origin が読めないと厳しい側へ倒れるので、手で動かしたときは
# 作業ディレクトリの origin のほうが実際の宛先と合う。プラグインのフックで空になる起動は観測していない
# (harness/case-law/process.md「起動の形で発火が割れた対照」の後の値の表)。
origin_url="$(git -C "${CLAUDE_PROJECT_DIR:-.}" remote get-url origin 2>/dev/null || true)"

if ! report="$(printf '%s' "$input" | detector_report --origin-url "$origin_url" 2>/dev/null)"; then
  print_deny "Issue 作成の検査(${detector})が異常終了したため、検査できませんでした。検査していない作成を通さないよう止めました。

標準入力にこの呼び出しの PreToolUse の JSON を渡して \`python3 -I ${detector} --origin-url <origin の URL>\` を走らせ、検出器が落ちた原因を直してください。"
  exit 0
fi
grep -q '^\[' <<<"$report" || exit 0

print_deny "Issue の作成条件を満たしていないため、止めました。

${report}"

#!/usr/bin/env bash
#
# TS / JSX(`.ts` `.tsx` `.mts` `.cts` `.jsx`)と Rust(`.rs`)のファイルへの Edit / Write / MultiEdit が、lint の抑制
# (`biome-ignore` / `eslint-disable` / `oxlint-disable` の類と、lint の水準を `allow` / `expect` / `warn` にする属性)を
# 新しく足すなら拒否する PreToolUse フック(`rules/typescript/typescript.md`「書き方」・`rules/react/react.md`「effect」・`rules/rust/rust.md`「禁止事項」)。
# 書き換え前から在った抑制は数えない。規範を書き出していない(スタックを選んでいない)リポジトリでも止める。
#
# どの綴りを抑制とみなすか・書き換え前の抑制とどう突き合わせるかは、検出器 lib/lint-suppression-violations.py の docstring だけが持つ。
# ここは拡張子で絞り、入力を渡して、報告を deny の JSON にするだけ。
#
# python3 が使えなければ通し、検出器が異常終了したら止める(`block-issue-assign.sh` と同じ非対称)。
# python3 は 3 か所とも `-I` で走らせる(検出器と deny の出力の理由は block-code-style-violation.sh の `runtime_flags`)。
#
# 他のフックと部品を共有しない(hooks/README.md「配線」の `lib/case-table.sh` の行)。
set -uo pipefail

hook_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
detector="$hook_dir/lib/lint-suppression-violations.py"
# 拡張子の一覧は検出器の `SCRIPT_EXTENSIONS` / `RUST_EXTENSIONS` と同じ。広げると無関係な編集で python3 を起動し、狭めると取りこぼす。
path_pattern='"file_path"[[:space:]]*:[[:space:]]*"[^"]*\.([cm]?ts|tsx|jsx|rs)"'

# python3 が実際に起動できるか。`command -v` は、PATH に居るが起動すると落ちる python3 も見つけてしまう。
python3_usable() {
  python3 -I -c '' >/dev/null 2>&1
}

# 検出器を走らせ、最後まで走ったなら標準出力をそのまま書く。
#
# 検出器は抑制を見つけたときだけ `[` で始まる報告の行を出して exit 1 で終わる。Python は捕まえていない例外
# (traceback)でも exit 1 で終わるので、報告の行を出さずに 1 で終わったもの・0 と 1 以外で終わったものを
# 「走り切れなかった」とする。
#
# @returns 0 で終わった・報告の行を出して 1 で終わったなら 0、それ以外は 1
detector_report() {
  local output status=0 ran_through=0
  output="$(python3 -I "$detector")" || status=$?
  [ "$status" -eq 0 ] && ran_through=1
  [ "$status" -eq 1 ] && grep -q '^\[' <<<"$output" && ran_through=1
  [ "$ran_through" -eq 1 ] || return 1
  printf '%s' "$output"
}

# deny の JSON を標準出力へ書く。jq の無い環境では exit 127 で素通りになるので、python3 で組む。
# 理由を UTF-8 として読み、JSON を ASCII だけで書く(ロケールで標準入出力が UTF-8 でなくても落ちないため)。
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

[[ "$input" =~ $path_pattern ]] || exit 0

python3_usable || exit 0

if ! report="$(printf '%s' "$input" | detector_report 2>/dev/null)"; then
  print_deny "lint の抑制の検査(${detector})が異常終了したため、検査できませんでした。検査していない編集を通さないよう止めました。

標準入力にこの呼び出しの PreToolUse の JSON を渡して \`python3 -I ${detector}\` を走らせ、検出器が落ちた原因を直してください。"
  exit 0
fi
grep -q '^\[' <<<"$report" || exit 0

print_deny "この編集は lint の抑制を新しく足すため、止めました(書き換え前から在った抑制は数えていません)。

${report}

直し方: 抑制せず、lint が指す箇所のコードを直す(Rust で \`dead_code\` が出るなら、テストからしか使わない公開 API を lib と bin に分ける)。
規範は rules/typescript/typescript.md「書き方」・rules/react/react.md「effect」・rules/rust/rust.md「禁止事項」(このリポジトリに書き出していなくても止める)。"

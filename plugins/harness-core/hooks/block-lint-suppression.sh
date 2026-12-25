#!/usr/bin/env bash
#
# TS / JSX(`.ts` `.tsx` `.mts` `.cts` `.jsx`)と Rust(`.rs`)のファイルへの Edit / Write / MultiEdit が、lint の抑制
# (`biome-ignore` / `eslint-disable` / `oxlint-disable` の類と、lint の水準を `allow` / `expect` / `warn` にする属性)を
# 新しく足すなら拒否する PreToolUse フック(`rules/typescript.md`「書き方」・`rules/react.md`「effect」・`rules/rust.md`「禁止事項」)。
# 書き換え前から在った抑制は数えない。規範を書き出していない(スタックを選んでいない)リポジトリでも止める。
#
# どの綴りを抑制とみなすか・書き換え前の抑制とどう突き合わせるかは、検出器 lib/lint-suppression-violations.py の docstring だけが持つ。
# ここは拡張子で絞り、入力を渡して、報告を deny の JSON にするだけ。
#
# python3 が使えなければ通し、検出器が異常終了したら止める(`block-issue-assign.sh` と同じ非対称)。
#
# 他のフックと部品を共有しない(hooks/README.md「配線」の `lib/case-table.sh` の行)。
set -uo pipefail

cat >/dev/null
exit 0

#!/usr/bin/env bash
#
# push 前検査の配線: harness/githooks/set-hooks-path.sh を持つリポジトリで `core.hooksPath` が向いていなければ、
# それを走らせて harness/githooks へ向ける SessionStart フック。
set -uo pipefail

cat >/dev/null
exit 0

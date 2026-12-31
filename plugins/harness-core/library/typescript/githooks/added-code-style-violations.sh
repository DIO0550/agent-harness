#!/usr/bin/env bash
#
# TS / JS で、base との差分で足したコード規約の違反が無いかの検査(`rules/naming/naming.md`「条件を組んだ式に名前を付ける」
# 「ファイル名」・`rules/coding/coding.md`「ルール」「関数のシグネチャ」・`rules/testing/testing.md`「テストの書き方: ネスト禁止」)の
# 骨組み。まだ何も調べず、何も出さずに exit 0 で終わる。
#
# 使い方: bash harness/githooks/typescript/added-code-style-violations.sh   (引数は取らない)
set -uo pipefail

exit 0

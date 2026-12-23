#!/usr/bin/env bash
#
# 実装の検証で呼ぶエージェントを、コミット済みの差分に当てて選ぶ。`implementation-flow` のフェーズ 6 が呼ぶ。
# 呼ぶ条件は隣の `reviewer-conditions.txt` が持ち、対象リポジトリの `harness/flow/reviewer-conditions.txt` があれば後ろに続けて読む。
# 条件の書式は `reviewer-conditions.txt` の冒頭。
#
# 使い方: bash select-reviewers.sh <比較の基準>   # 対象リポジトリの中で。基準は PR のマージ先(origin/main など)
#
# 比べるのは、基準と HEAD の共通の祖先から HEAD まで。移動したファイルは移す前と後の両方のパスを見る。
#
# 標準出力(1 行に 1 つ。4 体は必ずどれかの行に出る):
#   第 1 段: <名前>      並べて起動する(comment-reviewer は必ず出る)
#   第 2 段: <名前>      第 1 段の後に単独で起動する(test-reviewer だけ)
#   呼ばない: <名前>
#   上書き: <パス>       対象リポジトリの条件を読んだとき
#
# @returns 選べたら 0。選べなければ標準出力に何も出さず、理由を標準エラーへ書いて 2
exit 0

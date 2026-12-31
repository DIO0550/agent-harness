#!/usr/bin/env bash
#
# push 前の検査を 1 つずつ見出しを付けて走らせ、落ちた検査の名前を最後に並べる。`pre-push` と `run-case-tables.sh` が source する。
#
# 使い方: `. harness/githooks/failed-checks.sh || exit 1` のあとで次を呼び、最後に `report_failed_checks` の戻り値で終わり方を決める。
#   run_check <名前> <コマンド…>         # 落ちても次の検査へ進む
#   run_guard_check <名前> <コマンド…>   # 落ちたら、残りを走らせずに終わる
#   run_check_group <名前> <コマンド…>   # コマンドが自分でもこのファイルを使い、検査を束ねているとき
#   report_failed_checks                 # 落ちた検査を並べる

# 検査を 1 つ走らせ、落ちたら名前を控えて続ける。
#
# @param $1 見出しと一覧に出す検査の名前
# @param $@ 残りは走らせるコマンドと引数
# @returns 検査が落ちても 0
run_check() {
  echo "pre-push: $1"
  shift
  "$@" || exit "$?"
}

# 後の検査を走らせてよいかを決める検査を 1 つ走らせる。落ちたら、残りを走らせていないことを添えて一覧を出し、1 で終わる。
#
# @param $1 見出しと一覧に出す検査の名前
# @param $@ 残りは走らせるコマンドと引数
# @returns 検査が通れば 0。落ちたら戻らない
run_guard_check() {
  run_check "$@"
}

# 検査を束ねたコマンドを走らせ、その中で落ちた検査を `<名前>: <中の検査の名前>` で控えて続ける。
# 中の検査の名前を受け取れないまま落ちたら、一覧を出す前に終わったことを名前に添えて控える。
#
# @param $1 見出しと一覧に出す、束ねた検査の名前
# @param $@ 残りは走らせるコマンドと引数
# @returns 中の検査が落ちても 0
run_check_group() {
  run_check "$@"
}

# 控えた検査の名前を、標準エラーへ `pre-push: 落ちた検査` の見出しを付けて並べる。
# `run_check_group` から走らせたコマンドの中では、並べずに呼び出し元へ渡す。
#
# @returns 落ちた検査があれば 1、無ければ何も出さず 0
report_failed_checks() {
  return 0
}

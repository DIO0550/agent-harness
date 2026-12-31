#!/usr/bin/env bash
#
# push 前の検査を 1 つずつ見出しを付けて走らせ、落ちた検査の名前を最後に並べる。`pre-push` と `run-case-tables.sh` が source する。
#
# 使い方: `. harness/githooks/failed-checks.sh || exit 1` のあとで次を呼び、最後に `report_failed_checks` の戻り値で終わり方を決める。
#   run_check <名前> <コマンド…>         # 落ちても次の検査へ進む
#   run_guard_check <名前> <コマンド…>   # 落ちたら、残りを走らせずに終わる
#   run_check_group <名前> <コマンド…>   # コマンドが自分でもこのファイルを使い、検査を束ねているとき
#   report_failed_checks                 # 落ちた検査を並べる
# 渡すコマンドは別プロセスで走るものだけにする。シェル関数を渡すと、`||` の左で走るので中の `set -e` が効かない。

newline=$'\n'

# 落ちた検査の名前。1 行に 1 つで、どの行も改行で終わる。
failed_checks=""

# 落ちた検査の名前を呼び出し元へ渡す fd。`run_check_group` から走らされたときだけ空でない。
failed_checks_fd="${FAILED_CHECKS_FD:-}"
# 残すと、検査の中で走る別の `pre-push` まで一覧を出さずに fd へ書こうとし、その一覧が消える。
unset FAILED_CHECKS_FD

# 検査を 1 つ走らせ、落ちたら名前を控えて続ける。
#
# @param $1 見出しと一覧に出す検査の名前
# @param $@ 残りは走らせるコマンドと引数
# @returns 検査が落ちても 0
run_check() {
  local name="$1"
  shift
  echo "pre-push: $name"
  # fd 3 を渡すと、検査が残した子プロセスが開いたままにし、`run_check_group` がその終わりまで待つ。
  "$@" 3>&- || failed_checks+="$name$newline"
}

# 後の検査を走らせてよいかを決める検査を 1 つ走らせる。落ちたら、残りを走らせていないことを添えて一覧を出し、1 で終わる。
#
# @param $1 見出しと一覧に出す検査の名前
# @param $@ 残りは走らせるコマンドと引数
# @returns 検査が通れば 0。落ちたら戻らない
run_guard_check() {
  local earlier_failed_checks="$failed_checks"
  run_check "$@"
  [ "$failed_checks" != "$earlier_failed_checks" ] || return 0
  failed_checks="${failed_checks%"$newline"}（ここで止めたので、残りは走らせていない）$newline"
  report_failed_checks || exit 1
}

# 検査を束ねたコマンドを走らせ、その中で落ちた検査を `<名前>: <中の検査の名前>` で控えて続ける。
# 中の検査の名前を受け取れないまま落ちたら、一覧を出す前に終わったことを名前に添えて控える。
#
# @param $1 見出しと一覧に出す、束ねた検査の名前
# @param $@ 残りは走らせるコマンドと引数
# @returns 中の検査が落ちても 0
run_check_group() {
  local name="$1" inner_failed_checks inner_name passed=true
  shift
  echo "pre-push: $name"
  # 名前だけを fd 3 から変数へ受け、検査の標準出力は fd 4 を通してそのまま流す。
  { inner_failed_checks="$(FAILED_CHECKS_FD=3 "$@" 3>&1 >&4 4>&-)" || passed=false; } 4>&1
  [ "$passed" = false ] || return 0
  if [ -z "$inner_failed_checks" ]; then
    failed_checks+="${name}（落ちた検査の一覧を出す前に終わった）$newline"
    return 0
  fi
  while IFS= read -r inner_name; do
    failed_checks+="$name: $inner_name$newline"
  done <<<"$inner_failed_checks"
}

# 控えた検査の名前を、標準エラーへ `pre-push: 落ちた検査` の見出しを付けて並べる。
# `run_check_group` から走らせたコマンドの中では、並べずに呼び出し元へ渡す。
#
# @returns 落ちた検査があれば 1、無ければ何も出さず 0
report_failed_checks() {
  local name
  [ -n "$failed_checks" ] || return 0
  if [ -n "$failed_checks_fd" ]; then
    printf '%s' "$failed_checks" >&"$failed_checks_fd"
    return 1
  fi
  {
    echo "pre-push: 落ちた検査"
    while IFS= read -r name; do
      printf '  - %s\n' "$name"
    done <<<"${failed_checks%"$newline"}"
  } >&2
  return 1
}

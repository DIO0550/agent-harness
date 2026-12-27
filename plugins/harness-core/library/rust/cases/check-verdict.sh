# shellcheck shell=bash
#
# library の各スタックの `cases/` の判定表が共有する、検査を 1 回走らせて判定の語を書く関数 `check_verdict`。source して使う。

# 検査を走らせ、標準出力・標準エラー・終了コードから判定の語を標準出力へ書く。
#
#   pass                           exit 0 で、標準出力・標準エラーとも空
#   pass(出力あり)                 exit 0 で、標準出力か標準エラーに何か出た
#   deny                           exit 1 で見出しを出し、見出しを除いた違反の行の集合が期待と一致する
#   deny(違反の行が違う: …)        exit 1 で見出しを出し、違反の行の集合が期待と違う(… は実際の行を ` / ` で繋いだもの)
#   unavailable                    exit 2 で標準出力が空、期待の理由の式がすべて標準エラーのどこかの行に当たる
#   unavailable(理由が違う: …)     exit 2 で標準出力が空、当たらない式がある(… は標準エラーを ` / ` で繋いだもの)
#   error(exit=N)                  それ以外(見出しの無い exit 1・標準出力のある exit 2・0〜2 以外の終了コード)
#   error(mktemp)                  標準エラーを受ける一時ファイルを作れなかった
#
# @param $1 違反を報告するときの見出しの拡張正規表現(`grep -E` に渡す)
# @param $2 期待。deny なら違反の行(1 行 1 件)、unavailable なら標準エラーに当たるはずの拡張正規表現(1 行 1 件)。pass では見ない
# @param $3 以降 検査を走らせるコマンド
check_verdict() {
  local heading="$1" expected="$2" stdout status stderr_file stderr actual wanted reason missing=no
  # awk のプログラムの `$0` は awk に展開させる。
  # shellcheck disable=SC2016
  local joined_lines='NR > 1 { printf " / " } { printf "%s", $0 }'
  shift 2
  stderr_file="$(mktemp)" || { printf 'error(mktemp)'; return 0; }
  stdout="$("$@" 2>"$stderr_file")"
  status=$?
  stderr="$(cat "$stderr_file")"
  rm -f -- "$stderr_file"
  case "$status" in
    0)
      [ -z "$stdout$stderr" ] && { printf 'pass'; return 0; }
      printf 'pass(出力あり)'
      return 0
      ;;
    1)
      grep -qE -- "$heading" <<<"$stdout" || { printf 'error(exit=1)'; return 0; }
      actual="$(grep -vE -- "$heading" <<<"$stdout" | grep -v '^$' | LC_ALL=C sort)"
      wanted="$(printf '%s\n' "$expected" | grep -v '^$' | LC_ALL=C sort)"
      [ "$actual" = "$wanted" ] && { printf 'deny'; return 0; }
      printf 'deny(違反の行が違う: %s)' "$(printf '%s\n' "$actual" | awk "$joined_lines")"
      return 0
      ;;
    2)
      [ -z "$stdout" ] || { printf 'error(exit=2)'; return 0; }
      while IFS= read -r reason; do
        [ -n "$reason" ] || continue
        grep -qE -- "$reason" <<<"$stderr" || missing=yes
      done <<<"$expected"
      [ "$missing" = no ] && { printf 'unavailable'; return 0; }
      printf 'unavailable(理由が違う: %s)' "$(printf '%s\n' "$stderr" | awk "$joined_lines")"
      return 0
      ;;
  esac
  printf 'error(exit=%s)' "$status"
}

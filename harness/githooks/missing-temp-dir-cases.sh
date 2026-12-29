#!/usr/bin/env bash
#
# 一時フォルダを作れないとき、判定表が何も消さず・書き換えずに 0 以外で終わることの判定表。
#
# 使い方: bash harness/githooks/missing-temp-dir-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` の `続けた(<コマンド>)` は、作れなかった後に最初に打とうとしたコマンド。
#
# 判定表は空の囮のフォルダを作業ディレクトリにし、消す・書くコマンドを偽物に差し替えて走らせる。偽物は、作れなかった後に呼ばれたら
# 何もせずに名前を控えて判定表を止める。本物で走らせると、退行したときに `/` の下(root なら `/bin/gh` など)まで作るか上書きするため。
# 偽物に差し替えるのは下の `for name in` に並べたコマンドだけで、`>` や python3 など、ほかの手段での書き込みは止めない。止める相手も
# 直接の親だけ(`$(…)` の中で呼ばれればそのサブシェルだけ)。走らせる表を足す前に、作れなかった後の最初の書き込みを偽物が止められることを
# 読んで確かめる。
set -uo pipefail

repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=../../plugins/harness-core/hooks/lib/case-table.sh
. "$repo_root/plugins/harness-core/hooks/lib/case-table.sh" || exit 1

work="$(mktemp -d)" || exit 1
trap 'rm -rf -- "${work:?}"' EXIT
mkdir "$work/fakes" "$work/decoy" "$work/control" || exit 1

# `MADE_LIMIT` 回までは本物で作り、その後は、最後の引数の名前(引数が無ければ `引数無し`)を控えて失敗する。
cat >"$work/fakes/mktemp" <<'FAKE' || exit 1
#!/usr/bin/env bash
echo made >>"$RUN_DIR/calls"
if [ "$(grep -c '' "$RUN_DIR/calls")" -gt "$MADE_LIMIT" ]; then
  last_argument=引数無し
  [ "$#" -eq 0 ] || last_argument="${*: -1}"
  echo "${last_argument##*/}" >>"$RUN_DIR/refused"
  exit 1
fi
PATH="$REAL_PATH"
exec "${0##*/}" "$@"
FAKE

# 作れなかった後に呼ばれたら、名前を控えて呼び出し元を止める。それより前と、作れた一時フォルダを消す `rm`・読むだけの
# `git rev-parse` は本物へ渡す。KILL で止めるのは、TERM を無視する環境では判定表が最後まで走るため。
cat >"$work/fakes/writer" <<'FAKE' || exit 1
#!/usr/bin/env bash
name="${0##*/}"
harmless=false
case "$name ${*: -1}" in "rm $RUN_DIR/"*) harmless=true ;; esac
[ "$name ${1:-}" = "git rev-parse" ] && harmless=true
if [ "$harmless" = false ] && [ -e "$RUN_DIR/refused" ]; then
  echo "$name" >>"$RUN_DIR/continued"
  kill -s KILL "$PPID"
  exit 1
fi
PATH="$REAL_PATH"
exec "$name" "$@"
FAKE
for name in rm mkdir git ln cp mv touch chmod gh; do
  cp "$work/fakes/writer" "$work/fakes/$name" || exit 1
done
chmod +x "$work/fakes/"* || exit 1

# 一時フォルダを決めた数だけ作れた後は作れない環境で、判定表を走らせる。
#
# @param $1 作れる数
# @param $2 判定表のパス(リポジトリルートからの相対パス)
# @returns `exit=<終了コード> 断った(<最初に断った呼び出しの最後の引数の名前>) 続けない`。作れなかった後に消す・書くコマンドを
#          打とうとしたら、`続けない` の代わりに `続けた(<最初に打とうとしたコマンド>)`。作るのに 1 度も失敗していなければ
#          `error(失敗していない)`
table_result() {
  local run_dir status continued=続けない
  run_dir="$(mktemp -d "$work/run.XXXXXX")" || exit 1
  # `TMPDIR` が symlink 越しだと、実パスに直してから使う判定表の `rm` を、偽物が作れた一時フォルダのものと見分けられない。
  run_dir="$(cd "$run_dir" && pwd -P)" || exit 1
  # 外側の `{ }` ごと標準エラーを捨てるのは、KILL で止めたときにこのシェルが書く `Killed` の行も消すため。
  {
    (cd "$work/decoy" && env RUN_DIR="$run_dir" TMPDIR="$run_dir" MADE_LIMIT="$1" REAL_PATH="$PATH" PATH="$work/fakes:$PATH" \
      bash "$repo_root/$2" >/dev/null)
    status=$?
  } 2>/dev/null
  [ -e "$run_dir/refused" ] || { printf 'error(失敗していない)'; return 0; }
  [ ! -e "$run_dir/continued" ] || continued="続けた($(head -n 1 "$run_dir/continued"))"
  printf 'exit=%s 断った(%s) %s' "$status" "$(head -n 1 "$run_dir/refused")" "$continued"
}

cases_before=$cases_reported
# 断った名前まで見るのは、狙った行より前か後の行で失敗しても、同じ `exit=1 続けない` になるため。
while IFS='|' read -r limit refused table label; do
  report_case "exit=1 断った($refused) 続けない" "$(table_result "$limit" "$table")" "$label"
done <<'CASES'
0|-d|plugins/harness-core/skills/arena/scripts/check-candidates-cases.sh|一時フォルダを 1 つも作れないとき、試作の検査の判定表は何も消さずに終わる
0|-d|.github/scripts/check-plugin-version-bump-cases.sh|一時フォルダを 1 つも作れないとき、版の上げ忘れの判定表は何も書かずに終わる
0|-d|plugins/harness-core/skills/implementation-flow/scripts/select-reviewers-cases.sh|一時フォルダを 1 つも作れないとき、検証エージェントの選び方の判定表は何も書かずに終わる
0|-d|plugins/harness-core/skills/implementation-flow/scripts/diff-line-mutations-cases.sh|一時フォルダを 1 つも作れないとき、差分の行の変異の判定表は何も書かずに終わる
0|引数無し|.github/scripts/check-pr-closing-issue-cases.sh|一時ファイルを 1 つも作れないとき、閉じる Issue の検査の判定表は何も書かずに終わる
1|repo.XXXX|plugins/harness-core/skills/arena/scripts/check-candidates-cases.sh|ケースのフォルダを作れないとき、試作の検査の判定表は何も書かずに終わる
1|repo.XXXX|.github/scripts/check-plugin-version-bump-cases.sh|ケースのフォルダを作れないとき、版の上げ忘れの判定表は何も書かずに終わる
1|repo.XXXX|plugins/harness-core/skills/implementation-flow/scripts/select-reviewers-cases.sh|ケースのフォルダを作れないとき、検証エージェントの選び方の判定表は何も書かずに終わる
1|repo.XXXX|plugins/harness-core/skills/implementation-flow/scripts/diff-line-mutations-cases.sh|ケースのフォルダを作れないとき、差分の行の変異の判定表は何も書かずに終わる
1|project.XXXXXX|plugins/harness-core/hooks/lib/code-style-cases.sh|ケースのフォルダを作れないとき、コード規約の判定表は何も書かずに終わる
1|project.XXXXXX|plugins/harness-core/hooks/lib/lint-suppression-cases.sh|ケースのフォルダを作れないとき、lint 抑制の判定表は何も書かずに終わる
CASES
report_cases_ran "一時フォルダを作れない表" "$cases_before"

# 一時フォルダ・ファイルを作る行と、そのうち、作れなければその場で止まる行・`case-table.sh` が NG にして報告する 2 行の形。作る行は、
# 前後が名前の続きでない `mktemp` で見る。パス付きは `bin/` の下だけを見て(偽物の置き場のパスには当てない)、`error(mktemp)` のような
# 語に続く括弧の中は見ない(失敗の表示の文言)。後ろの 2 つの形は決まった綴りだけを認めるので、別の綴りで止まる行や、行末のコメントか
# 文字列で名前に触れただけの行も「止まらない行」に数える(見落とすより安全な側)。行の形しか見ないので、止まる形の行を持つ関数を
# `$(…)` で受けて呼ぶ側が空のまま続く形は見つけない。
# `[m]` と書くのは、この 3 行自身を作る行に数えないため。grep と awk に渡すので、`\` を使わずに書く。
making_line='(^|[^[:alnum:]_./(-]|(^|[^[:alnum:]_])[(]|bin/)[m]ktemp([^[:alnum:]_./-]|$)'
stopping_line='^[[:space:]]*[[:alnum:]_]+="[$][(][m]ktemp( [^()]*)?[)]" [|][|] exit 1$'
reporting_line='^ *(planted_dir="[$][(][m]ktemp -d[)]" [|][|] planted_dir=""|root="[$][(][m]ktemp -d[)]" [|][|] [{] report_case pass "error[(][m]ktemp[)]" "[^"]*"; return 1; [}])$'

# 止まらない行を 1 行だけ持つ対照。これが並ばなければ、下の検査は何も拾えていない。名前を割って書くのは、この行自身を作る行に数えないため。
# shellcheck disable=SC2016
printf 'made="$(%s -d)"\n' 'mk''temp' >"$work/control/control-cases.sh" || exit 1

# 一時フォルダを作れなくても止まりも報告もしない行を持つ、判定表とその走行部・判定表が source する前提のファイル(`*-fixtures.sh`)を
# `<パス>(<行数>)` で並べる。リポジトリと対照の置き場を見る。コメントだけの行は見ない。
# git で引かない理由と `worktrees` を除く理由は `inherited-git-env-cases.sh` の `tables` にある。
# あちらと違い、書き出し先へ写す `scaffold/templates/` の判定表も見る。
tables_not_stopping() {
  local root
  for root in "$repo_root" "$work/control"; do
    (cd "$root" && grep -rE --include='*-cases.sh' --include='*-fixtures.sh' --include=case-table.sh --include=run-case-tables.sh \
      --exclude-dir=.git --exclude-dir=worktrees -- "$making_line" .)
  done |
    awk -v stopping="$stopping_line" -v reporting="$reporting_line" '
      { path = $0; sub(/:.*/, "", path); line = substr($0, length(path) + 2) }
      line ~ /^[[:space:]]*#/ { next }
      line ~ stopping || line ~ reporting { next }
      { count[substr(path, 3)]++ }
      END { for (path in count) print path "(" count[path] ")" }' |
    LC_ALL=C sort | paste -sd' ' -
}

report_case "control-cases.sh(1)" "$(tables_not_stopping)" \
  "一時フォルダを作れなくても止まりも報告もしない行は、対照に置いた 1 行のほかに無い"

exit "$cases_failed"

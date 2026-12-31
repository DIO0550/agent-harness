#!/usr/bin/env bash
#
# typescript の push 前の検査の入口(`library/typescript/githooks/pre-push-checks.sh`)の判定表。
#
# ケースごとに使い捨ての git リポジトリ(`$work/repo`)を組み直し、`harness/githooks/typescript/` に本物の入口と、偽の検査
# added-lint-suppressions.sh・added-code-style-violations.sh を置く。偽の検査は、受けた引数を記録ファイルへ `<検査の名前><引数>` の
# 1 行で書き、受けた `PRE_PUSH_BASE`・標準入力に行が届いたか・カレントを観測ファイルへ `base=` / `stdin=` / `cwd=` の行で書いて、
# 環境変数 `CHECK_STATUS` の終了コードで終わる。added-code-style-violations だけは、`CODE_STYLE_STATUS` があればその終了コードで終わる。
# 入口が何をどの引数で呼んだかと入口の終了コードを `calls=<記録を ; で繋いだもの> exit=<N>` で比べ、観測を見るケースは
# 末尾に ` <観測の行>` を足す。2 つの検査の観測が違えば、違う行を `,` で繋いで足す。
#
# 使い方: bash plugins/harness-core/library/typescript/cases/pre-push-checks-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら入口の呼び方が変わっている。
set -uo pipefail

cases_dir="$(cd "$(dirname "$0")" && pwd)"
source "$cases_dir/../../../hooks/lib/case-table.sh" || exit 1
entry="$cases_dir/../githooks/pre-push-checks.sh"
work="$(mktemp -d)" || exit 1
trap 'rm -rf -- "${work:?}"' EXIT

repo="$work/repo"
record="$work/calls"
observed="$work/observed"
hooks_dir="$repo/harness/githooks/typescript"

# 前のケースのリポジトリを消し、入口と偽の検査を置いた git リポジトリを作る(入口と検査は追跡しない)。
place_repo() {
  rm -rf "${repo:?}" || return 1
  mkdir -p "$hooks_dir" "$repo/src" || return 1
  git init -q "$repo" || return 1
  [ ! -f "$entry" ] || cp "$entry" "$hooks_dir/" || return 1
  cat >"$hooks_dir/added-lint-suppressions.sh" <<'FAKE'
#!/usr/bin/env bash
name="$(basename "$0" .sh)"
printf '%s\n' "$name${*:+ $*}" >>"$CHECK_RECORD"
stdin=empty
IFS= read -r _ && stdin=有
{
  printf 'base=%s\n' "${PRE_PUSH_BASE-(無し)}"
  printf 'stdin=%s\n' "$stdin"
  printf 'cwd=%s\n' "$(pwd -P)"
} >>"$CHECK_OBSERVED"
[ "$name" = added-code-style-violations ] && CHECK_STATUS="${CODE_STYLE_STATUS:-$CHECK_STATUS}"
exit "$CHECK_STATUS"
FAKE
  cp "$hooks_dir/added-lint-suppressions.sh" "$hooks_dir/added-code-style-violations.sh"
}

# 入口を走らせ、呼び出しと終了コードを書く。入口の標準入力には 1 行を流す。
#
# @param $1 入口を走らせるディレクトリ(絶対パス)
# @param $2 偽の検査の終了コード
# @param $3 末尾に足す観測の名前(`base` / `stdin` / `cwd`。空なら足さない)
# @param $@ 残りは入口へ渡す環境変数の `名前=値`(`CODE_STYLE_STATUS` で added-code-style-violations の終了コードだけを変える)
calls_of() {
  local directory="$1" status_to_return="$2" key="$3" status calls found
  shift 3
  : >"$record"
  : >"$observed"
  (cd "$directory" && printf 'refs/heads/main 0 refs/heads/main 0\n' |
    env CHECK_RECORD="$record" CHECK_OBSERVED="$observed" CHECK_STATUS="$status_to_return" "$@" \
      bash "$hooks_dir/pre-push-checks.sh" >/dev/null 2>&1)
  status=$?
  calls="$(paste -sd';' - <"$record")"
  printf 'calls=%s exit=%s' "$calls" "$status"
  [ -n "$key" ] || return 0
  found="$(grep "^$key=" "$observed" | sort -u | paste -sd, -)"
  printf ' %s' "${found:-$key=(呼ばれない)}"
}

# リポジトリの根の物理パスを書く。
repo_root() {
  (cd "$repo" && pwd -P)
}

both_checks='added-lint-suppressions;added-code-style-violations'
cases_before=$cases_reported

place_repo || exit 1
report_case "calls=$both_checks exit=0" "$(calls_of "$repo" 0 '')" \
  'P1 入口は added-lint-suppressions.sh と added-code-style-violations.sh をこの順に引数なしで 1 回ずつ呼び、どちらも 0 なら 0 で終わる'

place_repo || exit 1
report_case "calls=$both_checks exit=1" "$(calls_of "$repo" 1 '')" \
  'P2 2 つの検査が 1 で終われば入口も 1'

place_repo || exit 1
report_case "calls=$both_checks exit=2" "$(calls_of "$repo" 2 '')" \
  'P3 2 つの検査が 2 で終われば入口も 2'

place_repo || exit 1
report_case "calls=$both_checks exit=0 base=HEAD^1" "$(calls_of "$repo" 0 base 'PRE_PUSH_BASE=HEAD^1')" \
  'P4 PRE_PUSH_BASE をそのまま 2 つの検査へ渡す'

place_repo || exit 1
report_case "calls=$both_checks exit=0 stdin=empty" "$(calls_of "$repo" 0 stdin)" \
  'P5 標準入力を 2 つの検査へ渡さない（入口へ流した行がどちらの検査にも届かない）'

place_repo || exit 1
report_case "calls=$both_checks exit=0 cwd=$(repo_root)" "$(calls_of "$repo/src" 0 cwd)" \
  'P6 サブディレクトリから呼んでも、根をカレントにして 2 つの検査を呼ぶ'

place_repo || exit 1
mkdir -p "$work/outside" || exit 1
report_case 'calls= exit=2' "$(calls_of "$work/outside" 0 '' "GIT_CEILING_DIRECTORIES=$work")" \
  'P7 git の作業ツリーの外では検査を呼ばずに exit 2'

place_repo || exit 1
report_case "calls=$both_checks exit=1" "$(calls_of "$repo" 1 '' CODE_STYLE_STATUS=0)" \
  'P8 1 つ目が 1、2 つ目が 0 でも、両方を呼んで 1 で終わる'

place_repo || exit 1
report_case "calls=$both_checks exit=2" "$(calls_of "$repo" 1 '' CODE_STYLE_STATUS=2)" \
  'P9 1 つ目が 1、2 つ目が 2 なら、大きいほうの 2 で終わる'

place_repo || exit 1
report_case "calls=$both_checks exit=1" "$(calls_of "$repo" 0 '' CODE_STYLE_STATUS=1)" \
  'P10 1 つ目が 0、2 つ目が 1 なら 1 で終わる'

place_repo || exit 1
report_case "calls=$both_checks exit=2" "$(calls_of "$repo" 2 '' CODE_STYLE_STATUS=1)" \
  'P11 1 つ目が 2、2 つ目が 1 でも、両方を呼んで大きいほうの 2 で終わる'

report_cases_ran pre-push-checks "$cases_before"

exit "$cases_failed"

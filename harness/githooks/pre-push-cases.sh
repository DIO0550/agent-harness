#!/usr/bin/env bash
#
# 道具や origin/main が欠けて検査を飛ばしたときと、`CDPATH` を export した環境で走らせたときに、
# `pre-push` がどう終わるかの判定表。
# 本物の `pre-push` を一時リポジトリに写し、そこから呼ばれるスクリプトと道具は偽物に差し替えて走らせる。
# `pre-push` が source する `failed-checks.sh` は、偽物にせず本物を写す。
#
# 使い方: bash harness/githooks/pre-push-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。
set -uo pipefail

repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=../../plugins/harness-core/hooks/lib/case-table.sh
. "$repo_root/plugins/harness-core/hooks/lib/case-table.sh" || exit 1

bash_path="$(command -v bash)"
git_path="$(command -v git)"
work="$(mktemp -d)" || exit 1
trap 'rm -rf -- "${work:?}"' EXIT

repo="$work/repo"
{ mkdir -p "$repo/harness/githooks" "$repo/harness/records" "$repo/.github/scripts" && fixture_git "$repo" init -q &&
  fixture_git "$repo" commit -q --allow-empty -m base &&
  cp "$repo_root/harness/githooks/pre-push" "$repo/harness/githooks/pre-push"; } || exit 1
cp "$repo_root/harness/githooks/failed-checks.sh" "$repo/harness/githooks/failed-checks.sh" || exit 1
for script in harness/githooks/lint-shell-scripts.sh harness/records/count.sh harness/records/count-cases.sh \
  .github/scripts/check-plugin-version-bump.sh; do
  : >"$repo/$script" || exit 1
done

# `UNRUNNABLE_TOOL` が空でなければ、その道具が無くて走らせられない行を 1 つ報告する。
cat >"$repo/harness/githooks/run-case-tables.sh" <<'FAKE' || exit 1
[ -n "$UNRUNNABLE_TOOL" ] || exit 0
. "$CASE_TABLE" || exit 1
report_unrunnable 走る "$UNRUNNABLE_TOOL が無い" 道具を使う行
exit "$cases_failed"
FAKE

# bash と git は本物、ほかの道具は何もしない偽物を置いたディレクトリを作り、そのパスを書く。
#
# @param $1 置かない道具(空白区切り)
# @returns 作れなければ 0 以外
tools_without() {
  local missing=" $1 " bin name
  bin="$(mktemp -d "$work/bin.XXXXXX")" || exit 1
  ln -s "$bash_path" "$git_path" "$bin/" || return 1
  for name in shellcheck python3 jq claude; do
    [[ "$missing" == *" $name "* ]] && continue
    printf '#!%s\n' "$bash_path" >"$bin/$name" || return 1
    chmod +x "$bin/$name" || return 1
  done
  printf '%s' "$bin"
}

# 欠けさせたものと `PRE_PUSH_REQUIRE_ALL` の値を決めて `pre-push` を走らせる。
#
# @param $1 欠けさせるもの(空白区切り)。`node` は判定表の中の行だけが使う道具として欠けさせる
# @param $2 `PRE_PUSH_REQUIRE_ALL` の値(`無し` なら渡さない)
# @returns `exit=<終了コード>` に、出力に `<名前> が無い` と出た名前を空白区切りで続けたもの。準備に失敗したら `error(準備)`
ending_without() {
  local missing=" $1 " bin output status name unrunnable="" named=""
  local -a environment=()
  { bin="$(tools_without "$1")" && fixture_git "$repo" update-ref refs/remotes/origin/main HEAD; } ||
    { printf 'error(準備)'; return 0; }
  [[ "$missing" != *" origin/main "* ]] || fixture_git "$repo" update-ref -d refs/remotes/origin/main
  [[ "$missing" != *" node "* ]] || unrunnable=node
  [ "$2" = 無し ] || environment=("PRE_PUSH_REQUIRE_ALL=$2")
  # この表を走らせる側(CI や、変数を付けた pre-push)の値が残ると、変数を渡さないケースまで落ちる側に変わる。
  output="$(cd "$repo" && env -u CI -u PRE_PUSH_REQUIRE_ALL "${environment[@]}" UNRUNNABLE_TOOL="$unrunnable" \
    CASE_TABLE="$repo_root/plugins/harness-core/hooks/lib/case-table.sh" PATH="$bin" \
    "$bash_path" harness/githooks/pre-push 2>&1)"
  status=$?
  for name in shellcheck python3 jq claude origin/main node; do
    [[ "$output" != *"$name が無い"* ]] || named="$named $name"
  done
  printf 'exit=%s%s' "$status" "$named"
}

cases_before=$cases_reported
while IFS='|' read -r expected missing require_all label; do
  report_case "$expected" "$(ending_without "$missing" "$require_all")" "$label"
done <<'CASES'
exit=1 shellcheck|shellcheck|1|PRE_PUSH_REQUIRE_ALL=1 で shellcheck が無いとき、名前を出して落ちる
exit=1 python3|python3|1|PRE_PUSH_REQUIRE_ALL=1 で python3 が無いとき、python3 の名前だけを出して落ちる
exit=1 jq|jq|1|PRE_PUSH_REQUIRE_ALL=1 で jq が無いとき、名前を出して落ちる
exit=1 claude|claude|1|PRE_PUSH_REQUIRE_ALL=1 で claude が無いとき、名前を出して落ちる
exit=1 origin/main|origin/main|1|PRE_PUSH_REQUIRE_ALL=1 で origin/main が無いとき、名前を出して落ちる
exit=1 shellcheck claude|shellcheck claude|1|PRE_PUSH_REQUIRE_ALL=1 で shellcheck と claude が無いとき、両方の名前を出して落ちる
exit=1 node|node|1|PRE_PUSH_REQUIRE_ALL=1 で判定表が node の欠けで行を飛ばすとき、名前を出して落ちる
exit=2|shellcheck|true|PRE_PUSH_REQUIRE_ALL の値が 0 でも 1 でもないとき、受け付けずに落ちる
exit=0||1|PRE_PUSH_REQUIRE_ALL=1 でも、すべて揃っていれば通る
exit=0 shellcheck|shellcheck|無し|PRE_PUSH_REQUIRE_ALL を付けないとき、shellcheck が無ければ名前を出して通る
exit=0 jq|jq|無し|PRE_PUSH_REQUIRE_ALL を付けないとき、jq が無ければ名前を出して通る
exit=0 claude|claude|無し|PRE_PUSH_REQUIRE_ALL を付けないとき、claude が無ければ名前を出して通る
exit=0 origin/main|origin/main|無し|PRE_PUSH_REQUIRE_ALL を付けないとき、origin/main が無ければ名前を出して通る
exit=0 node|node|無し|PRE_PUSH_REQUIRE_ALL を付けないとき、判定表が node の欠けで行を飛ばせば名前を出して通る
exit=0 shellcheck|shellcheck|0|PRE_PUSH_REQUIRE_ALL=0 なら、付けないときと同じく名前を出して通る
CASES
report_cases_ran "pre-push-cases.sh" "$cases_before"

# 本物の count-cases.sh と同じく、自分の置き場を `cd` で解決する偽物。`$` は偽物が走るときに展開させる。
# shellcheck disable=SC2016
printf '%s\n' '[ "$(cd "${0%/*}" && pwd)" = "$PWD/harness/records" ]' >"$repo/harness/records/count-cases.sh" || exit 1
report_case exit=0 "$(CDPATH=.: ending_without '' 1)" "CDPATH を export した環境でも、検査の置き場の解決が変わらずに通る"
exit "$cases_failed"

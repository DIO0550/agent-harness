#!/usr/bin/env bash
#
# 落ちた検査があるときに、`pre-push` と `run-case-tables.sh` がどこまで走り、最後に何を並べて終わるかの判定表。
# 本物の `pre-push`・`run-case-tables.sh`・`failed-checks.sh` を一時リポジトリに写し、そこから呼ばれるスクリプトと道具は
# 偽物に差し替えて走らせる。
# `run-case-tables.sh` にまとまりの名前を渡したときに走る表と、`.github/workflows/case-tables.yml` のジョブが渡す名前の過不足も見る。
#
# 使い方: bash harness/githooks/failed-checks-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。
set -uo pipefail

repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=../../plugins/harness-core/hooks/lib/case-table.sh
. "$repo_root/plugins/harness-core/hooks/lib/case-table.sh" || exit 1

work="$(mktemp -d)" || exit 1
trap 'rm -rf -- "${work:?}"' EXIT

repo="$work/repo"
bin="$work/bin"
failing_ln="$work/failing-ln"
{ mkdir -p "$repo/harness/githooks" "$bin" "$failing_ln" && fixture_git "$repo" init -q &&
  fixture_git "$repo" commit -q --allow-empty -m base &&
  fixture_git "$repo" update-ref refs/remotes/origin/main HEAD; } || exit 1
for script in pre-push run-case-tables.sh failed-checks.sh; do
  cp "$repo_root/harness/githooks/$script" "$repo/harness/githooks/$script" || exit 1
done

# 検査と道具の偽物。走ったことと渡った `CI` を `RAN` に控え、環境変数で名指しされたときだけ次のことをする。
#   FAILING    空白区切りの名前に入っていれば落ちる
#   NESTING    中で別の `pre-push` を、検査が 1 つ落ちる形で走らせてから落ちる
#   LINGERING  自分が終わった後も残り、しばらくして `RAN` の隣に `.lingered` を置く子プロセスを起動する
cat >"$work/fake" <<'FAKE' || exit 1
#!/usr/bin/env bash
name="$0"
[[ "$name" != /* ]] || name="${name##*/}"
echo "$name ${CI:-無し}" >>"$RAN"
if [ "$name" = "${NESTING:-}" ]; then
  FAILING=harness/records/count.sh NESTING="" bash harness/githooks/pre-push
  exit 1
fi
if [ "$name" = "${LINGERING:-}" ]; then
  (sleep 10; : >"$RAN.lingered") &
fi
[[ " $FAILING " != *" $name "* ]]
FAKE

grep -ohE '[A-Za-z0-9_./-]+/[A-Za-z0-9_-]+\.sh' "$repo/harness/githooks/pre-push" "$repo/harness/githooks/run-case-tables.sh" |
  LC_ALL=C sort -u >"$work/scripts" || exit 1
while IFS= read -r script; do
  [ ! -e "$repo/$script" ] || continue
  { mkdir -p "$repo/${script%/*}" && cp "$work/fake" "$repo/$script"; } || exit 1
done <"$work/scripts"
for tool in shellcheck jq claude python3; do
  { cp "$work/fake" "$bin/$tool" && chmod +x "$bin/$tool"; } || exit 1
done
{ printf '#!/bin/sh\nexit 1\n' >"$failing_ln/ln" && chmod +x "$failing_ln/ln"; } || exit 1

# `run-case-tables.sh` が走らせる判定表のパス。
grep -oE '[A-Za-z0-9_./-]+-cases\.sh' "$repo/harness/githooks/run-case-tables.sh" | LC_ALL=C sort -u >"$work/tables" || exit 1

# 一時リポジトリでスクリプトを走らせ、出力を `$work/output` に、走った偽物を `$work/ran` に残す。
#
# 出力を `$(…)` で受けないのは、偽物が残した子プロセスが標準出力を開いている間、この表のほうが待ってしまうため。
# `CI` と `PRE_PUSH_REQUIRE_ALL` を外すのは、この表を走らせる側の値で結果が変わるため。
#
# @param $1 走らせるスクリプト(`harness/githooks/` の下の名前)
# @param $2 落とす偽物の名前(空白区切り)
# @param $@ 残りは足す環境変数(`名前=値`)
# @returns 走らせたスクリプトの終了コード
run_script() {
  local script="$1" failing="$2"
  shift 2
  : >"$work/ran"
  (cd "$repo" && env -u CI -u PRE_PUSH_REQUIRE_ALL FAILING="$failing" RAN="$work/ran" PATH="$bin:$PATH" "$@" \
    bash "harness/githooks/$script") >"$work/output" 2>&1
}

# `$work/output` から、見出しのすぐ下に並ぶ項目を取り出す。
#
# @param $1 見出しの行
# @returns 項目を `/` でつないだもの。無ければ `無し`
items_under() {
  local items
  items="$(awk -v heading="$1" '
    $0 == heading { listing = 1; next }
    listing && sub(/^  - /, "") { print; next }
    { listing = 0 }
  ' "$work/output" | paste -sd/ -)"
  printf '%s' "${items:-無し}"
}

# スクリプトを走らせ、終わり方を書く。引数は `run_script` と同じ。
#
# @returns `exit=<終了コード> 走った表=<走った判定表の種類の数。全部なら「すべて」> 一覧=<落ちた検査>`。
#          `PRE_PUSH_REQUIRE_ALL=1` を渡したときは ` 飛ばした=<飛ばした検査>` を続ける
ending_of() {
  local status ran
  run_script "$@"
  status=$?
  ran="$(cut -d' ' -f1 "$work/ran" | LC_ALL=C sort -u | grep -cFxf "$work/tables")"
  [ "$ran" != "$(grep -c '' "$work/tables")" ] || ran=すべて
  printf 'exit=%s 走った表=%s 一覧=%s' "$status" "$ran" "$(items_under 'pre-push: 落ちた検査')"
  [[ " $* " == *" PRE_PUSH_REQUIRE_ALL=1 "* ]] || return 0
  printf ' 飛ばした=%s' \
    "$(items_under 'pre-push: PRE_PUSH_REQUIRE_ALL=1 が付いているので、次の検査を飛ばしたままでは通しません')"
}

# 直前に走らせた偽物に渡った `CI` を書く。
#
# @param $1 偽物の名前
# @returns 渡った値。渡っていないか空なら `無し`、偽物が走っていなければ空
ci_given_to() {
  awk -v name="$1" '$1 == name { print $2 }' "$work/ran"
}

canary=plugins/harness-core/hooks/lib/canary-cases.sh
drift=plugins/harness-core/scaffold/lib/drift-cases.sh
git_env_guard=harness/githooks/inherited-git-env-cases.sh
temp_dir_guard=harness/githooks/missing-temp-dir-cases.sh
version_check=.github/scripts/check-plugin-version-bump.sh
stopped="（ここで止めたので、残りは走らせていない）"

report_case "exit=1 走った表=すべて 一覧=カナリアの判定表/harness-init の写しと原本の照合の判定表" \
  "$(ending_of run-case-tables.sh "$canary $drift")" \
  "判定表が 2 つ落ちるとき、残りも走らせて両方の名前を最後に並べる"

report_case "exit=1 走った表=1 一覧=呼び出し元の git の環境変数が渡ったときの判定表$stopped" \
  "$(ending_of run-case-tables.sh "$git_env_guard")" \
  "git の環境変数の番人が落ちるとき、残りを走らせず、止めたことを一覧に出す"

report_case "exit=1 走った表=2 一覧=一時フォルダを作れないときの判定表$stopped" \
  "$(ending_of run-case-tables.sh "$temp_dir_guard")" \
  "一時フォルダの番人が落ちるとき、残りを走らせず、止めたことを一覧に出す"

report_case "exit=1 走った表=すべて 一覧=常時ロードの行数の上限/マーケットプレイスのマニフェスト/プラグインのマニフェスト" \
  "$(ending_of pre-push "harness/records/count.sh claude")" \
  "pre-push の検査が 2 種類落ちるとき、残りも走らせて並べる"

report_case "exit=1 走った表=すべて 一覧=判定表: カナリアの判定表/判定表: harness-init の写しと原本の照合の判定表/プラグインの版の上げ忘れ" \
  "$(ending_of pre-push "$canary $drift $version_check")" \
  "判定表 2 つと版の検査が落ちるとき、pre-push の一覧に表の名前も出る"

report_case "exit=1 走った表=1 一覧=判定表: 呼び出し元の git の環境変数が渡ったときの判定表$stopped/プラグインの版の上げ忘れ" \
  "$(ending_of pre-push "$git_env_guard $version_check")" \
  "番人が落ちても、pre-push は判定表の後の検査を走らせる"

report_case "exit=1 走った表=0 一覧=判定表（落ちた検査の一覧を出す前に終わった）/プラグインの版の上げ忘れ" \
  "$(ending_of pre-push "$version_check" PATH="$failing_ln:$bin:$PATH")" \
  "判定表の準備（python3 の symlink）に失敗したとき、表を走らせず、一覧を出す前に終わったと出す"

run_script pre-push "" NESTING="$canary"
report_case 2 "$(grep -cx 'pre-push: 落ちた検査' "$work/output")" \
  "判定表の中で走った別の pre-push も、自分の一覧を出す（一覧の見出しの数）"

path_without_claude="$(PATH="$bin:$PATH" path_without claude "$work")" || exit 1
report_case "exit=1 走った表=すべて 一覧=記録の集計の判定表 飛ばした=マニフェストの検査（claude が無い）" \
  "$(ending_of pre-push harness/records/count-cases.sh PRE_PUSH_REQUIRE_ALL=1 PATH="$path_without_claude")" \
  "PRE_PUSH_REQUIRE_ALL=1 で飛ばした検査と落ちた検査があるとき、両方の一覧を出す"

report_case "exit=0 走った表=すべて 一覧=無し" "$(ending_of run-case-tables.sh "")" \
  "run-case-tables.sh は、すべて通れば一覧を出さずに 0 で終わる"

report_case "exit=0 走った表=すべて 一覧=無し" "$(ending_of pre-push "")" \
  "pre-push は、すべて通れば一覧を出さずに 0 で終わる"

# 最後の表に子プロセスを残させるのは、後に走るものを減らし、待たないのに `.lingered` が先に置かれるのを避けるため。
ending="$(ending_of pre-push "" LINGERING=harness/githooks/failed-checks-cases.sh)"
waited=無
[ ! -e "$work/ran.lingered" ] || waited=有
report_case "exit=0 走った表=すべて 一覧=無し 待った=無" "$ending 待った=$waited" \
  "判定表が残した子プロセスの終わりを待たない"

report_case "exit=1 走った表=0 一覧=無し" \
  "$(ending_of run-case-tables.sh "" PATH="$failing_ln:$bin:$PATH")" \
  "準備に失敗したとき、run-case-tables.sh は表を 1 つも走らせずに落ちる"

run_script pre-push "" PRE_PUSH_REQUIRE_ALL=1
report_case "判定表=true 後の検査=無し" \
  "判定表=$(ci_given_to "$canary") 後の検査=$(ci_given_to "$version_check")" \
  "PRE_PUSH_REQUIRE_ALL=1 で判定表に CI=true が渡り、後の検査へは漏れない"

everything_but_guards="$(grep -vxF -e "$git_env_guard" -e "$temp_dir_guard" "$work/scripts" | paste -sd' ' -) claude"
run_script pre-push "$everything_but_guards"
tables_total="$(grep -c '' "$work/tables")"
tables_ran="$(cut -d' ' -f1 "$work/ran" | LC_ALL=C sort -u | grep -cFxf "$work/tables")"
checks_ran="$(grep -c '' "$work/ran")"
checks_listed="$(grep -c '^  - ' "$work/output")"
passing_guards=2
report_case "走った表=$tables_total 一覧に無い検査=0" \
  "走った表=$tables_ran 一覧に無い検査=$((checks_ran - passing_guards - checks_listed))" \
  "番人のほかの検査がすべて落ちるとき、どれも最後まで走り、すべて一覧に出る"

run_script pre-push "" CI=true
report_case true "$(ci_given_to "$canary")" \
  "PRE_PUSH_REQUIRE_ALL を付けないとき、呼び出し元の CI が判定表に渡る"

run_script pre-push ""
report_case 3 "$(grep -cxE 'pre-push: (記録の集計の判定表|判定表|カナリアの判定表)' "$work/output")" \
  "検査の前に見出しを出す"

guard_after_failure="$(bash -c '
  . "$1" || exit 1
  run_check 前の検査 false
  run_guard_check 番人 true
  echo 続いた
' _ "$repo_root/harness/githooks/failed-checks.sh" 2>/dev/null | tail -n 1)"
report_case "続いた" "$guard_after_failure" "前の検査が落ちていても、番人が通れば止めない"

# `run-case-tables.sh` を引数付きで呼ぶスクリプトを、一時リポジトリの `harness/githooks/with-arguments.sh` に置く。
# `run_script` と `ending_of` は引数を渡せないので、これを走らせるスクリプトとして渡す。
#
# @param $@ `run-case-tables.sh` へ渡す引数(1 つ以上)
place_call_with_arguments() {
  { printf 'exec bash harness/githooks/run-case-tables.sh' && printf ' %q' "$@"; } \
    >"$repo/harness/githooks/with-arguments.sh" || exit 1
}

# 直前に走らせたスクリプトの出力から、番人のほかの検査の見出しを書く。
#
# @returns 1 行に 1 つの見出し。重なりは残す
headings_except_guards() {
  grep '^pre-push: ' "$work/output" |
    grep -vxF -e 'pre-push: 呼び出し元の git の環境変数が渡ったときの判定表' -e 'pre-push: 一時フォルダを作れないときの判定表'
}

place_call_with_arguments 知らない名前
report_case "exit=2 走った表=0 一覧=無し" "$(ending_of with-arguments.sh "")" \
  "知らないまとまりの名前を渡すと、表を 1 つも走らせずに 2 で終わる"
script_groups="$(sed -nE 's/^使い方: run-case-tables\.sh \[(.*)\]$/\1/p' "$work/output" | tr '|' '\n' | LC_ALL=C sort | paste -sd/ -)"

place_call_with_arguments ""
report_case "exit=2 走った表=0 一覧=無し" "$(ending_of with-arguments.sh "")" \
  "まとまりの名前に空文字を渡すと、表を 1 つも走らせずに 2 で終わる"

place_call_with_arguments hooks checks
report_case "exit=2 走った表=0 一覧=無し" "$(ending_of with-arguments.sh "")" \
  "まとまりの名前を 2 つ渡すと、表を 1 つも走らせずに 2 で終わる"

case_tables_workflow="$repo_root/.github/workflows/case-tables.yml"
mapfile -t ci_groups < <(sed -nE 's/^ *run: bash harness\/githooks\/run-case-tables\.sh *//p' "$case_tables_workflow" | LC_ALL=C sort)
report_case "$(printf '%s\n' "${ci_groups[@]}" | paste -sd/ -)" "${script_groups:-無し}" \
  "CI のジョブが渡すまとまりと、run-case-tables.sh の使い方に出るまとまりが、過不足なく一致する"

run_script run-case-tables.sh ""
headings_except_guards | LC_ALL=C sort >"$work/headings-of-all"
: >"$work/headings-by-group"
# まとまりは、CI が実際に渡す名前で確かめるため、使い方の出力ではなく CI のジョブから取る。
for group in "${ci_groups[@]}"; do
  place_call_with_arguments "$group"
  run_script with-arguments.sh ""
  headings_except_guards >>"$work/headings-by-group"
done
LC_ALL=C sort -o "$work/headings-by-group" "$work/headings-by-group"
report_case "見出し=$(grep -c '' "$work/headings-of-all") 食い違い=0" \
  "見出し=$(grep -c '' "$work/headings-by-group") 食い違い=$(diff "$work/headings-of-all" "$work/headings-by-group" | grep -c '^[<>]')" \
  "まとまりごとに走る検査を合わせると、番人のほかは、引数無しで走る検査と過不足も重なりも無く一致する"

reported_before_guards="$cases_reported"
for group in "${ci_groups[@]}"; do
  place_call_with_arguments "$group"
  report_case "exit=1 走った表=1 一覧=呼び出し元の git の環境変数が渡ったときの判定表$stopped" \
    "$(ending_of with-arguments.sh "$git_env_guard")" \
    "まとまり $group でも、git の環境変数の番人が落ちれば残りを走らせない"
  report_case "exit=1 走った表=2 一覧=一時フォルダを作れないときの判定表$stopped" \
    "$(ending_of with-arguments.sh "$temp_dir_guard")" \
    "まとまり $group でも、一時フォルダの番人が落ちれば残りを走らせない"
done
report_cases_ran "まとまりごとの番人" "$reported_before_guards"

real_gh_run=無
! grep -qE '^ *run: bash plugins/harness-core/hooks/lib/issue-flow-kind-real-gh-cases\.sh$' "$case_tables_workflow" || real_gh_run=有
report_case 有 "$real_gh_run" "CI が実物の gh の表も走らせる"

# まとまりの名前だけを足して `run_case_group` の枝を書き忘れると、番人のほかの表を 1 つも走らせずに 0 で終わる。
groups_without_tables=()
for group in "${ci_groups[@]}"; do
  place_call_with_arguments "$group"
  run_script with-arguments.sh ""
  [ -n "$(headings_except_guards)" ] || groups_without_tables+=("$group")
done
empty_groups="$(IFS=/ && printf '%s' "${groups_without_tables[*]}")"
report_case 無し "${empty_groups:-無し}" "どのまとまりでも、番人のほかに 1 つ以上の表が走る"

place_call_with_arguments hooks
hooks_ending="$(ending_of with-arguments.sh "$canary")"
# 走った表の数を比べないのは、まとまりに表を足すたびに落ちるのを避けるため。
report_case "exit=1 一覧=カナリアの判定表" "$(sed -E 's/ 走った表=[^ ]+//' <<<"$hooks_ending")" \
  "まとまりを渡しても、表が落ちれば一覧に並べて 1 で終わる"

exit "$cases_failed"

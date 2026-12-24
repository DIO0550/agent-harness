#!/usr/bin/env bash
#
# `comment-duplicate-issue-pr.sh` の判定表。`gh` をコメントの置き場を持つ偽物に差し替えて走らせ、終わった後の
# コメントの一覧・終了コード・警告の有無が期待どおりかを報告する。
#
# 使い方: bash .github/scripts/comment-duplicate-issue-pr-cases.sh
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら振る舞いが変わっている。jq が要る。
#
# クエリの欄名・トークンの権限・ワークフローの配線は覆えないので、CI で実際に走らせて確かめる。
set -uo pipefail

# 呼び出し元の git フックの環境から切り離す
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR

script="$(dirname "$0")/comment-duplicate-issue-pr.sh"
marker='<!-- harness-core: duplicate-issue-pr -->'
failed=0
work="$(mktemp -d)" || exit 1
trap 'rm -rf "${work:?}"' EXIT

# 偽の `gh`。owner/repo の PR 10 以外への問い合わせと書き込みは失敗にする。
# FAIL_KIND(QUERY / GET / POST / PATCH)の呼び出しを、最初の FAIL_TIMES 回だけ失敗させる。
# FAILED_POST_LANDS=1 なら、失敗を返した POST も置き場に載せる。FAILED_QUERY_ANSWERS=1 なら、失敗を返した QUERY も応答を出す。
mkdir "$work/bin"
cat >"$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
kind=GET filter='' body='' path='' paginate=false previous='' query_target=''
for argument in "$@"; do
  case "$argument" in
    graphql) kind=QUERY ;;
    POST | PATCH) kind="$argument" ;;
    --paginate) paginate=true ;;
    body=*) body="${argument#body=}" ;;
    owner=* | repo=* | number=*) query_target="$query_target $argument" ;;
    repos/*) path="$argument" ;;
  esac
  [ "$previous" = --jq ] && filter="$argument"
  previous="$argument"
done

store="$CASE_DIR/comments.json"
rewrite() { jq "$@" "$store" >"$store.next" && mv "$store.next" "$store"; }
append() { rewrite --arg body "$body" '. + [{id: 900, user: {login: "github-actions[bot]"}, body: $body}]'; }

echo "$kind" >>"$CASE_DIR/calls"
count="$(grep -c "^$kind\$" "$CASE_DIR/calls")"
fails_now=false
[ "$kind" = "${FAIL_KIND:-}" ] && [ "$count" -le "${FAIL_TIMES:-0}" ] && fails_now=true
if [ "$fails_now" = true ]; then
  [ "${FAILED_POST_LANDS:-}" = 1 ] && append
  [ "${FAILED_QUERY_ANSWERS:-}" = 1 ] && cat "$CASE_DIR/result-1.json"
  echo 'gh: HTTP 502' >&2
  exit 1
fi

case "$kind$query_target ${path%%\?*}" in
  'QUERY owner=owner repo=repo number=10 ' | 'GET repos/owner/repo/issues/10/comments' | 'POST repos/owner/repo/issues/10/comments') ;;
  'PATCH repos/owner/repo/issues/comments/'*) jq -e --arg id "${path##*/}" 'any(.[]; "\(.id)" == $id)' "$store" >/dev/null || exit 1 ;;
  *)
    echo 'gh: HTTP 404' >&2
    exit 1
    ;;
esac

case "$kind" in
  QUERY)
    answer="$CASE_DIR/result-$count.json"
    [ -f "$answer" ] || answer="$CASE_DIR/result-1.json"
    cat "$answer"
    ;;
  GET)
    visible=100
    [ "$paginate" = true ] && visible="$(jq length "$store")"
    jq --argjson visible "$visible" '.[:$visible]' "$store" | jq -r "$filter"
    ;;
  POST) append ;;
  PATCH) rewrite --arg id "${path##*/}" --arg body "$body" 'map(if "\(.id)" == $id then .body = $body else . end)' ;;
esac
STUB
chmod +x "$work/bin/gh"

# 問い合わせの応答を書く。
#
# @param $1 この PR の状態
# @param $2 この PR が閉じる Issue の配列
result_json() {
  jq -n --arg state "$1" --argjson issues "$2" \
    '{data: {repository: {pullRequest: {id: "self", state: $state, closingIssuesReferences: {nodes: $issues}}}}}'
}

# owner/repo の Issue を 1 件書く。
#
# @param $1 番号
# @param $2 状態
# @param $3 その Issue を閉じる PR の配列
issue() {
  jq -cn --argjson number "$1" --arg state "$2" --argjson prs "$3" \
    '{number: $number, state: $state, repository: {nameWithOwner: "owner/repo"}, closedByPullRequestsReferences: {nodes: $prs}}'
}

# Issue のリポジトリを other/repo に変えて書く。
#
# @param $1 Issue
in_other_repo() {
  jq -c '.repository.nameWithOwner = "other/repo"' <<<"$1"
}

# owner/repo の、この PR ではない PR を 1 件書く。
#
# @param $1 番号
# @param $2 状態
other_pr() {
  jq -cn --argjson number "$1" --arg state "$2" \
    '{id: "pr\($number)", number: $number, state: $state, repository: {nameWithOwner: "owner/repo"}}'
}

# 目印で始まる、書き換える前のコメントを 1 件書く。
#
# @param $1 コメントの id
# @param $2 投稿者
comment_by() {
  jq -cn --argjson id "$1" --arg login "$2" --arg body "$marker"$'\n元のまま' '{id: $id, user: {login: $login}, body: $body}'
}

# ケースのフォルダを作る。
#
# @param $1 問い合わせの応答
# @param $2 (任意)前からあるコメントの配列
new_case() {
  case_dir="$(mktemp -d "$work/case.XXXXXX")" || exit 1
  printf '%s' "$1" >"$case_dir/result-1.json"
  printf '%s' "${2:-[]}" >"$case_dir/comments.json"
}

# スクリプトを走らせ、終了コードを status に、出力をケースのフォルダに残す。
#
# @param $@ 足す・置き換える環境変数(`名前=値`)
run() {
  status=0
  env CASE_DIR="$case_dir" PATH="$work/bin:$PATH" DUPLICATE_ISSUE_PR_RETRY_WAIT=0 \
    FAIL_KIND='' FAIL_TIMES=0 FAILED_POST_LANDS='' FAILED_QUERY_ANSWERS='' GITHUB_REPOSITORY=owner/repo PR_NUMBER=10 "$@" \
    bash "$script" >"$case_dir/output" 2>&1 || status=$?
}

# 終わった後のコメントを `<id>:<箇条書きの行 / 解消 / 未確認 / 元のまま>` で並べて書く。
comments() {
  jq -r '
    def kind_of(phrase; kind): if contains(phrase) then kind else "" end;
    map("\(.id):" + (.body
      | ([split("\n")[] | select(startswith("- "))] | join(","))
        + kind_of("解消しました"; "解消") + kind_of("確かめていません"; "未確認") + kind_of("元のまま"; "元のまま")))
    | join(" / ") | if . == "" then "コメント無し" else . end' "$case_dir/comments.json"
}

# 終了コード・警告の有無・終わった後のコメントを 1 行で書く。
outcome() {
  local warning=''
  grep -q '^::warning::' "$case_dir/output" && warning=' 警告'
  printf 'exit=%s%s %s' "$status" "$warning" "$(comments)"
}

# @param $1 期待値
# @param $2 実際の値
# @param $3 ケース名
report() {
  if [ "$1" = "$2" ]; then
    printf 'ok   %s\n' "$3"
    return
  fi
  printf 'NG   expected=%s got=%s  %s\n' "$1" "$2" "$3"
  failed=1
}

self='{"id":"self","number":10,"state":"OPEN","repository":{"nameWithOwner":"owner/repo"}}'
same_number_elsewhere='{"id":"elsewhere","number":10,"state":"OPEN","repository":{"nameWithOwner":"other/repo"}}'
other="$(other_pr 11 OPEN)"
duplicated="$(result_json OPEN "[$(issue 1 OPEN "[$self,$other]")]")"
not_duplicated="$(result_json OPEN "[$(issue 1 OPEN "[$self]")]")"
no_closing_issue="$(result_json OPEN '[]')"
ours="$(comment_by 7 'github-actions[bot]')"
line='- owner/repo#1 を owner/repo#11 も閉じます'

new_case "$duplicated"
run
report "exit=0 900:$line" "$(outcome)" '同じ Issue を閉じる open の PR があれば、コメントを 1 件貼る'

first_issue="$(issue 1 OPEN "[$self,$other,$(other_pr 12 OPEN)]")"
second_issue="$(issue 2 OPEN "[$other]")"
new_case "$(result_json OPEN "[$first_issue,$second_issue]")"
run
report "exit=0 900:$line,- owner/repo#1 を owner/repo#12 も閉じます,- owner/repo#2 を owner/repo#11 も閉じます" "$(outcome)" \
  '相手と Issue が複数なら、組をすべて並べる'

new_case "$(result_json OPEN "[$(issue 1 OPEN "[$self,$(other_pr 12 MERGED),$(other_pr 13 CLOSED),$other]")]")"
run
report "exit=0 900:$line" "$(outcome)" 'マージ済み・閉じた PR は数えず、open の相手だけを知らせる'

new_case "$(result_json OPEN "[$(issue 1 CLOSED "[$self]")]")"
run
report 'exit=0 900:- owner/repo#1 は既に閉じています' "$(outcome)" '閉じる Issue が既に閉じていれば、相手がいなくても知らせる'

new_case "$(result_json OPEN "[$(issue 1 CLOSED "[$self,$other]")]")"
run
report "exit=0 900:- owner/repo#1 は既に閉じています,$line" "$(outcome)" '既に閉じた Issue を open の PR も閉じるなら、両方を知らせる'

issues_elsewhere="$(in_other_repo "$(issue 1 OPEN "[$self,$other]")"),$(in_other_repo "$(issue 2 CLOSED "[$self]")")"
new_case "$(result_json OPEN "[$issues_elsewhere]")"
run
report 'exit=0 900:- other/repo#1 を owner/repo#11 も閉じます,- other/repo#2 は既に閉じています' "$(outcome)" \
  '別のリポジトリの Issue は、そのリポジトリの名前で知らせる'

new_case "$(result_json OPEN "[$(issue 1 OPEN "[$self,$same_number_elsewhere]")]")"
run
report 'exit=0 900:- owner/repo#1 を other/repo#10 も閉じます' "$(outcome)" '別のリポジトリの、同じ番号の PR も相手に数える'

new_case "$duplicated"
run
# 文中のバッククォートは字句で、シェルに展開させない。
# shellcheck disable=SC2016
how_to_recheck='push するか、PR の本文を編集するか、ワークフロー `pr-closing-issue` 全体を再実行すると確かめ直します。'
recheck_guide=absent
jq -e --arg text "$how_to_recheck" '.[0].body | contains($text)' "$case_dir/comments.json" >/dev/null && recheck_guide=present
report present "$recheck_guide" 'コメントに、確かめ直すきっかけを書く'

new_case "$duplicated" "[$ours]"
run
report "exit=0 7:$line" "$(outcome)" '前のコメントがあれば、増やさずに書き換える'

new_case "$not_duplicated" "[$ours]"
run
report 'exit=0 7:解消' "$(outcome)" '重なりが消えたら、前のコメントを解消へ書き換える'

new_case "$no_closing_issue" "[$ours]"
run
report 'exit=0 7:未確認' "$(outcome)" '閉じる Issue を外したら、前のコメントを、確かめていないと書き換える'

new_case "$no_closing_issue"
run
report 'exit=0 コメント無し ログ=閉じる Issue が見えないので、重なりを確かめていない' "$(outcome) ログ=$(cat "$case_dir/output")" \
  '閉じる Issue も前のコメントも無ければ、貼らずに、確かめていないとログに出す'

new_case "$duplicated" "[$(comment_by 5 visitor)]"
run
report "exit=0 5:元のまま / 900:$line" "$(outcome)" '他人が同じ目印で始めたコメントは触らず、別に貼る'

quoting_marker="$(jq -cn --arg body $'元のまま\n'"$marker" '{id: 6, user: {login: "github-actions[bot]"}, body: $body}')"
new_case "$duplicated" "[$quoting_marker]"
run
report "exit=0 6:元のまま / 900:$line" "$(outcome)" 'bot の別のコメントは、途中に目印があっても触らない'

new_case "$not_duplicated" "[$ours,$(comment_by 8 'github-actions[bot]')]"
run
report 'exit=0 7:解消 / 8:解消' "$(outcome)" '自分のコメントが 2 件あれば、両方を書き換える'

after_hundred="$(jq -cn --argjson ours "$ours" '[range(100; 200) | {id: ., user: {login: "visitor"}, body: "x"}] + [$ours]')"
new_case "$duplicated" "$after_hundred"
run
report "101 件 7:$line" "$(jq length "$case_dir/comments.json") 件 $(comments | sed 's|.* / ||')" '101 件目にある自分のコメントも見つける'

new_case "$no_closing_issue"
printf '%s' "$duplicated" >"$case_dir/result-2.json"
run
report "exit=0 900:$line" "$(outcome)" '閉じる Issue がまだ見えなければ、待って取り直す'

new_case "$duplicated"
run FAIL_KIND=QUERY FAIL_TIMES=2
report "exit=0 900:$line" "$(outcome)" '問い合わせが 2 度失敗しても、やり直して貼る'

new_case "$duplicated" "[$ours]"
run FAIL_KIND=QUERY FAIL_TIMES=9
report 'exit=0 警告 7:元のまま' "$(outcome)" '問い合わせが何度やり直しても失敗したら、警告して赤にせず、前のコメントを残す'

new_case "$not_duplicated" "[$ours]"
run FAIL_KIND=QUERY FAIL_TIMES=9 FAILED_QUERY_ANSWERS=1
report 'exit=0 警告 7:元のまま' "$(outcome)" '問い合わせが失敗しながら応答を返しても、解消に書き換えない'

new_case '' "[$ours]"
run
report 'exit=0 警告 7:元のまま' "$(outcome)" '空の応答を「重なり無し」にしない'

new_case '{"data":{"repository":{"pullRequest":{"id":"self","state":"OPEN","closingIssuesReferences":null}}}}' "[$ours]"
run
report 'exit=0 警告 7:元のまま' "$(outcome)" '閉じる Issue の欄が null の応答を「重なり無し」にしない'

new_case "$(result_json OPEN '[null]')" "[$ours]"
run
report 'exit=0 警告 7:元のまま' "$(outcome)" '閉じる Issue の 1 件が null の応答を「重なり無し」にしない'

new_case "$(result_json OPEN "[$(issue 1 OPEN "[$self,null]")]")" "[$ours]"
run
report 'exit=0 警告 7:元のまま' "$(outcome)" '相手の PR の 1 件が null の応答を「重なり無し」にしない'

new_case "$duplicated" "[$ours]"
run FAIL_KIND=GET FAIL_TIMES=1
report "exit=0 7:$line" "$(outcome)" 'コメントの一覧の取得が 1 度失敗しても、2 件目を貼らない'

new_case "$duplicated"
run FAIL_KIND=POST FAIL_TIMES=9
report "exit=0 警告 コメント無し ログ=$line" "$(outcome) ログ=$(grep -m1 '^- ' "$case_dir/output")" \
  'コメントを書けないときは、警告して、見つけた行をログに残す'

new_case "$duplicated" "[$ours]"
run FAIL_KIND=PATCH FAIL_TIMES=9
report 'exit=0 警告 7:元のまま' "$(outcome)" 'コメントを書き換えられないときは、警告して赤にしない'

new_case "$duplicated"
run FAIL_KIND=POST FAIL_TIMES=1 FAILED_POST_LANDS=1
report "exit=0 900:$line" "$(outcome)" '失敗を返した投稿が実は載っていたら、2 件目を貼らない'

new_case "$duplicated"
run PR_NUMBER=
exit_kind=緑
[ "$status" = 0 ] || exit_kind=赤
report '赤 コメント無し' "$exit_kind $(comments)" 'PR 番号が渡されなければ、赤で止まる'

new_case "$not_duplicated"
run
report '重なり無し: owner/repo#1' "$(grep '重なり無し' "$case_dir/output")" '重なりが無ければ、確かめた Issue をログに出す'

new_case "$not_duplicated"
run
report 'exit=0 コメント無し' "$(outcome)" '重なりが無くコメントも無ければ、何も貼らない'

new_case "$(result_json MERGED "[$(issue 1 CLOSED "[$self]")]")" "[$ours]"
run
report 'exit=0 7:元のまま' "$(outcome)" 'マージ後に本文を編集しても、前のコメントを変えない'

new_case "$(result_json CLOSED "[$(issue 1 OPEN "[$self,$other]")]")"
run
report 'exit=0 コメント無し ログ=この PR が open でないので、重なりを確かめていない' "$(outcome) ログ=$(cat "$case_dir/output")" \
  '閉じた PR では、貼らずに、確かめていないとログに出す'

new_case "$(result_json DRAFT "[$(issue 1 OPEN "[$self]")]")" "[$ours]"
run
report 'exit=0 警告 7:元のまま' "$(outcome)" '知らない状態の PR は、警告して前のコメントを残す'

exit "$failed"

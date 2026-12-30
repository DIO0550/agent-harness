#!/usr/bin/env bash
#
# この PR がマージ時に閉じる Issue を持っているかを検査する。1 件も無ければ、閉じ忘れの案内を出して exit 1。
# 問い合わせ結果を読めなければ、閉じ忘れとは言わず、読めなかったものを標準エラーに出して exit 1。
# 変更したファイルを読むのは、閉じる Issue が 1 件も無いときだけ。
#
# **判定は本文の綴りではなく、GitHub の GraphQL `closingIssuesReferences` に聞く。**
# 自前の正規表現で本文を見ると、`Closes: #1` のように GitHub が実際にはリンクしない
# 綴りでも緑になり、閉じ忘れがそこで素通りする。規約が求めるのは本文へ
# `Closes #<番号>` と書くことだが(rules/process/process.md「着手した Issue は、その回で閉じる」)、
# この検査が見るのは綴りではなく閉じる Issue の有無なので、GitHub の UI から
# リンクした PR も通る。
#
# 閉じ忘れは push の時点でリポジトリに痕跡が残らない(PR がまだ無い)ので、git hooks には
# 置けない。CI だけが層として使える。
#
# 記録 PR は対象外。`harness-record` が出す記録は判断を持たず、対応する Issue も立てないので
# 閉じ忘れる Issue が存在しない。判定は「`harness/records/pr-<番号>.md` の新規 1 ファイルだけ」で、
# これが記録 PR の形であることは harness-core プラグインの `harness-record` スキル「Step 3」が持つ。
# **Step 3 の「差分は 1 ファイルだけ」を変えるときは、この条件も一緒に直す。**
#
# 環境変数 `GITHUB_OUTPUT` があれば、閉じる Issue の `flow:` のラベルを重複なしで `flow_labels=<空白区切り>` と書き足す。
# 1 つも無ければ `flow_labels=none`。空にしないのは、受け取る `check-first-stage-tests.sh` が「ラベルが無い」と
# 「渡っていない」を分けるため。
#
# 使い方:
#   bash .github/scripts/check-pr-closing-issue.sh              # GitHub へ問い合わせる(CI)
#   bash .github/scripts/check-pr-closing-issue.sh <file.json>  # 問い合わせ結果を差し替える(動作確認)
#
# **クエリ本体は CI でしか動かせない。** 判定表(`check-pr-closing-issue-cases.sh`)は
# 「問い合わせ結果 → 終了コードと案内」「問い合わせ結果 → ステップの出力のラベル」「5xx のときの再試行」「問い合わせの変数の型」の 4 つを
# `gh` の差し替えで覆うが、
# クエリのフィールド名・`permissions` の過不足が分かるのは CI で実際に叩いたときだけ。

# GraphQL の問い合わせの `$` は gh が渡す変数の字句で、シェルに展開させない。
# shellcheck disable=SC2016
set -euo pipefail

# PR が閉じる Issue と、変更したファイルを 1 度の問い合わせで取る。
# ファイルの件数は `totalCount` が正確に返すので、`nodes` は 1 件目の中身を見るためだけに取る。
#
# **間を空けて 3 回まで試す。** GitHub の API は一時的に 5xx を返す(この検査を入れた回に、
# PR の作成・更新が 500 / 502 で 5 回落ち、この検査自身も 502 で 1 度赤くなった)。
# 問い合わせが通らなかっただけで赤くすると、**閉じ忘れと区別が付かない赤**になり、
# 検査そのものが信用されなくなる。3 回とも駄目なら赤にする(握りつぶさない)。
# 失敗の種類では分けない。権限エラーのように再試行で変わらないものも結局赤になるので、
# 分けても結果が変わらず、`gh` のエラーは毎回ログに出る。
fetch_pull_request() {
  local attempt response
  for attempt in 1 2 3; do
    if response="$(gh api graphql \
      -f owner="${GITHUB_REPOSITORY%%/*}" \
      -f repo="${GITHUB_REPOSITORY##*/}" \
      -F number="${PR_NUMBER}" \
      -f query='
        query($owner: String!, $repo: String!, $number: Int!) {
          repository(owner: $owner, name: $repo) {
            pullRequest(number: $number) {
              closingIssuesReferences(first: 10) { nodes { number labels(first: 20) { nodes { name } } } }
              files(first: 1) { totalCount nodes { path changeType } }
            }
          }
        }')"; then
      printf '%s' "$response"
      return 0
    fi
    [ "$attempt" = 3 ] && break
    printf '問い合わせに失敗した(%s 回目)。待って再試行する\n' "$attempt" >&2
    sleep $((attempt * 5))
  done
  return 1
}

result_file="${1:-}"
if [ -n "$result_file" ]; then
  result="$(cat "$result_file")"
else
  : "${GITHUB_REPOSITORY:?owner/repo が要る}"
  : "${PR_NUMBER:?PR 番号が要る}"
  result="$(fetch_pull_request)"
fi

# 問い合わせ結果から何かを読めなかったことを標準エラーへ出し、exit 1 で終える。
#
# $1 読めなかったもの
exit_unreadable_result() {
  printf '問い合わせ結果から「%s」を読めないので確かめられない\n' "$1" >&2
  exit 1
}

closing_issues="$(
  jq -sr 'if length != 1 then error("JSON の値がちょうど 1 つでない") else .[0] end
          | .data.repository.pullRequest.closingIssuesReferences.nodes
          | if type == "array" and all(.[]; (.number | type) == "number") then . else error("閉じる Issue の形でない") end
          | map("#\(.number)") | join(" ")' <<<"$result"
)" || exit_unreadable_result '閉じる Issue'

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  flow_labels="$(
    jq -r '[.data.repository.pullRequest.closingIssuesReferences.nodes[].labels.nodes[]?.name | select(startswith("flow:"))]
           | unique | join(" ") | if . == "" then "none" else . end' <<<"$result"
  )"
  printf 'flow_labels=%s\n' "$flow_labels" >>"$GITHUB_OUTPUT"
fi

if [ -n "$closing_issues" ]; then
  echo "マージ時に閉じる Issue: ${closing_issues}"
  exit 0
fi

# 記録 PR ならそのファイルのパス、違えば空。`harness/records/pr-<番号>.md` の新規 1 ファイルだけがその形
record="$(
  jq -r 'def is_file: (.changeType | type) == "string" and (.path | type) == "string";
         def is_record: .changeType == "ADDED" and (.path | test("^harness/records/pr-[0-9]+\\.md$"));
         .data.repository.pullRequest.files
         | if (.totalCount | type) == "number" then . else error("件数が数でない") end
         | if .totalCount != 1 then empty else .nodes[0] end
         | if is_file then . else error("1 件目が変更したファイルの形でない") end
         | select(is_record) | .path' <<<"$result"
)" || exit_unreadable_result '変更したファイル'

if [ -n "$record" ]; then
  echo "記録 PR のため対象外: ${record}"
  exit 0
fi

cat <<'MESSAGE'
この PR がマージ時に閉じる Issue がありません。

PR 本文に `Closes #<Issue 番号>` を書いてください
(rules/process/process.md「着手した Issue は、その回で閉じる」)。
対応する Issue がまだ無いなら、先に立てます(implementation-flow フェーズ 1)。

対象外になるのは、`harness/records/pr-<番号>.md` の新規 1 ファイルだけを持つ記録 PR です。
MESSAGE
exit 1

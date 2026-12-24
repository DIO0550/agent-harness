#!/usr/bin/env bash
#
# この PR が閉じる Issue を別の open の PR も閉じるか、Issue が既に閉じていれば、この PR のコメントで知らせる。
# 重なりの有無と、問い合わせ・書き込みの失敗では赤にしない(失敗は `::warning::`)。
# フォークと Dependabot の PR はトークンが読み取り専用で書けないので、見つけた行はログにだけ残る。
#
# 前に書いた自分のコメントは、増やさず書き換える。重なりが消えても消さない。
#
# 見るのは、閉じる Issue と、Issue ごとの PR の、それぞれ先頭 100 件まで。本文を変えた直後は GitHub が古い関係を
# 返すことがあり、そのときは次に走るまで直らない。
#
# 1 ファイルに関数を複数置くのは、ワークフローがこの 1 本だけを呼び、ほかに使う所が無いため。
#
# 使い方: GH_TOKEN=… GITHUB_REPOSITORY=<owner>/<repo> PR_NUMBER=<番号> bash .github/scripts/comment-duplicate-issue-pr.sh
#   DUPLICATE_ISSUE_PR_RETRY_WAIT でやり直しの間隔(整数の秒。既定 10)を変えられる。

# クエリの `$` は gh が渡す変数の字句で、シェルに展開させない。
# shellcheck disable=SC2016
set -euo pipefail

: "${GITHUB_REPOSITORY:?owner/repo が要る}" "${PR_NUMBER:?PR 番号が要る}"
retry_wait="${DUPLICATE_ISSUE_PR_RETRY_WAIT:-10}"
max_attempts=3
marker='<!-- harness-core: duplicate-issue-pr -->'

# この PR の状態・閉じる Issue・Issue ごとの PR を、GraphQL の応答のまま書く。
fetch_pull_request() {
  gh api graphql -f owner="${GITHUB_REPOSITORY%%/*}" -f repo="${GITHUB_REPOSITORY##*/}" -F number="$PR_NUMBER" -f query='
    query($owner: String!, $repo: String!, $number: Int!) {
      repository(owner: $owner, name: $repo) {
        pullRequest(number: $number) {
          id
          state
          closingIssuesReferences(first: 100) {
            nodes {
              number
              state
              repository { nameWithOwner }
              closedByPullRequestsReferences(first: 100) {
                nodes { id number state repository { nameWithOwner } }
              }
            }
          }
        }
      }
    }'
}

# 知らせる行を書く。無ければ空。応答の配列に null があれば失敗する。
#
# 自分の PR は番号でなく id で除く。番号では、別のリポジトリの同じ番号の PR まで落ちる。
#
# @param $1 GraphQL の応答
findings_of() {
  jq -r '
    def ref: "\(.repository.nameWithOwner)#\(.number)";
    .data.repository.pullRequest as $pr
    | $pr.closingIssuesReferences.nodes[]
    | . as $issue
    | (select(.state == "CLOSED") | "- \(ref) は既に閉じています"),
      (.closedByPullRequestsReferences.nodes[]
        | if . == null then error("相手の PR に null がある") else . end
        | select(.id != $pr.id and .state == "OPEN")
        | "- \($issue | ref) を \(ref) も閉じます")' <<<"$1"
}

# 確かめた結果をログに出す。
#
# @param $1 GraphQL の応答
# @param $2 知らせる行。無ければ空
# @param $3 この PR が閉じる Issue の件数
log_result() {
  if [ "$3" = 0 ]; then
    echo '閉じる Issue が見えないので、重なりを確かめていない'
    return 0
  fi
  if [ -n "$2" ]; then
    printf '%s\n' "$2"
    return 0
  fi
  jq -r '[.data.repository.pullRequest.closingIssuesReferences.nodes[] | "\(.repository.nameWithOwner)#\(.number)"]
    | "重なり無し: " + join(" ")' <<<"$1"
}

# コメントの本文を書く。
#
# @param $1 知らせる行。無ければ空
# @param $2 この PR が閉じる Issue の件数
comment_body_of() {
  local message='解消しました。いまは、同じ Issue を閉じる別の open の PR も、既に閉じた Issue もありません。'
  [ "$2" != 0 ] || message='いまはこの PR が閉じる Issue が見えないため、重なりは確かめていません。'
  local heading='**閉じる Issue を確かめてください**'
  local next_step='同じ Issue を閉じる別の PR があれば、どちらを進めるかを決めてください。既に閉じた Issue なら、番号が正しいかと、この PR がまだ要るかを確かめてください。'
  [ -z "$1" ] || message="$heading"$'\n\n'"$next_step"$'\n\n'"$1"
  printf '%s\n%s\n\n%s\n' "$marker" "$message" \
    '相手の PR や Issue の状態が後で変わっても、このコメントは自動では変わりません。push するか、PR の本文を編集するか、ワークフロー `pr-closing-issue` 全体を再実行すると確かめ直します。'
}

# 自分のコメントの id を 1 行に 1 つ書く。
own_comment_ids() {
  gh api --paginate "repos/$GITHUB_REPOSITORY/issues/$PR_NUMBER/comments?per_page=100" \
    --jq ".[] | select(.user.login == \"github-actions[bot]\") | select(.body | startswith(\"$marker\")) | .id"
}

# 重なりを確かめて、コメントを今の結果に揃える。確かめられない・書けないときは 1 を返す。
# この PR が open でなければ何もしない。
#
# 失敗しうる呼び出しごとに `|| return 1` を付ける。`&&` の左で呼ぶので、`set -e` が中で効かない。
#
# @param $1 何回目か
sync_comment() {
  local result state closing_count findings body comment_ids id
  result="$(fetch_pull_request)" || return 1
  state="$(jq -r '.data.repository.pullRequest.state' <<<"$result")" || return 1
  case "$state" in
    OPEN) ;;
    MERGED | CLOSED)
      echo 'この PR が open でないので、重なりを確かめていない'
      return 0
      ;;
    *) return 1 ;;
  esac

  closing_count="$(jq -e '.data.repository.pullRequest.closingIssuesReferences.nodes | length' <<<"$result")" || return 1
  if [ "$closing_count" = 0 ]; then
    # PR を作った直後は反映前で 0 件のことがあるので、最後の回まで待つ
    [ "$1" = "$max_attempts" ] || return 1
  fi

  findings="$(findings_of "$result")" || return 1
  log_result "$result" "$findings" "$closing_count" || return 1

  body="$(comment_body_of "$findings" "$closing_count")"
  comment_ids="$(own_comment_ids)" || return 1
  if [ -z "$comment_ids" ]; then
    [ -n "$findings" ] || return 0
    gh api -X POST "repos/$GITHUB_REPOSITORY/issues/$PR_NUMBER/comments" -f body="$body" >/dev/null || return 1
    return 0
  fi
  for id in $comment_ids; do
    gh api -X PATCH "repos/$GITHUB_REPOSITORY/issues/comments/$id" -f body="$body" >/dev/null || return 1
  done
}

for attempt in $(seq 1 "$max_attempts"); do
  sync_comment "$attempt" && exit 0
  [ "$attempt" = "$max_attempts" ] || sleep "$((attempt * retry_wait))"
done
echo '::warning::閉じる Issue の重なりを確かめられなかったか、コメントに書けなかった。見つけた重なりがあれば、このステップのログにある（フォークと Dependabot の PR では書けない）'

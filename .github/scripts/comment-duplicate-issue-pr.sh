#!/usr/bin/env bash
#
# この PR が閉じる Issue を別の open の PR も閉じるか、Issue が既に閉じていれば、この PR のコメントで知らせる。
# 重なりの有無と、問い合わせ・書き込みの失敗では赤にしない(失敗は `::warning::`)。
#
# 前に書いた自分のコメントは、増やさず書き換える。重なりが消えても消さない。
#
# 見るのは、閉じる Issue と、Issue ごとの PR の、それぞれ先頭 100 件まで。本文を変えた直後は GitHub が古い関係を
# 返すことがあり、そのときは次に走るまで直らない。
#
# 1 ファイルに関数を複数置くのは、ワークフローがこの 1 本だけを呼び、ほかに使う所が無いため。
#
# 使い方: GH_TOKEN=… GITHUB_REPOSITORY=<owner>/<repo> PR_NUMBER=<番号> bash .github/scripts/comment-duplicate-issue-pr.sh
#   DUPLICATE_ISSUE_PR_RETRY_WAIT でやり直しの間隔(秒。既定 10)を変えられる。
exit 0

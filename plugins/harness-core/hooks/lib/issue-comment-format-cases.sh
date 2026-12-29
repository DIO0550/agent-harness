#!/usr/bin/env bash
#
# `block-issue-comment-format.sh`(と、それが呼ぶ `issue-comment-format-violations.py`)の判定表。PreToolUse に
# 実際のツール入力の形を渡し、書式の判定と、必要なときだけ行う宛先の照会を確かめる。
#
# 使い方: bash plugins/harness-core/hooks/lib/issue-comment-format-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら判定か照会先が変わっている。
#
# 自リポジトリは、フックが CLAUDE_PROJECT_DIR の origin から決める。ここでは origin が `acme/widgets` の一時リポジトリ
# (`hook_dir`)を CLAUDE_PROJECT_DIR に渡す。GitHub への照会は、PATH の先頭に置いた python3 が検出器の前に読む偽物
# (`fake/fake_github.py`)の合成応答へ向け、ネットワークを使わない。偽物を読み損ねた照会も外へ出ないよう、プロキシの
# 環境変数を閉じたポート(`127.0.0.1:9`)へ向けて塞いである。外すと、読み損ねたときに本物の GitHub へ照会が出る。
# 標準入出力の文字コードを変えたケース(末尾の `report_stdio_encoding_cases`)は PATH の先頭を差し替えるので偽物を通らず、
# 照会は塞いだプロキシで失敗する。基準(UTF-8 モード)も同じ失敗を経るので、判定と理由は比べられる。
# 配線(matcher)は `hooks-wiring-cases.sh` が見る。入力を組むのに jq を、フックと検出器に python3 を使う。
set -uo pipefail

lib_dir="$(cd "$(dirname "$0")" && pwd)"
source "$lib_dir/case-table.sh" || exit 1

self_repo="acme/widgets"
origin_url="https://github.com/$self_repo.git"
api_base="https://api.github.com/repos/$self_repo"
url='https://claude.ai/code/session_test'
valid_body="## 着手"$'\n'"セッション: $url"

fixture_dir="$(mktemp -d)" || exit 1
trap 'rm -rf -- "$fixture_dir"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_COUNT=0
export HTTPS_PROXY=http://127.0.0.1:9 https_proxy=http://127.0.0.1:9 HTTP_PROXY=http://127.0.0.1:9 http_proxy=http://127.0.0.1:9 NO_PROXY='' no_proxy=''
hook_dir="$fixture_dir/hook"
hook="$lib_dir/../block-issue-comment-format.sh"
other_dir="$fixture_dir/other"
no_remote_dir="$fixture_dir/no-remote"
enterprise_dir="$fixture_dir/enterprise"
upstream_dir="$fixture_dir/upstream"
override_dir="$fixture_dir/override"
ambiguous_dir="$fixture_dir/ambiguous"
rewrite_dir="$fixture_dir/rewrite"
empty_resolved_dir="$fixture_dir/empty-resolved"
git init -q "$fixture_dir" &&
  git -C "$fixture_dir" remote add origin "$origin_url" &&
  git init -q "$hook_dir" &&
  git -C "$hook_dir" remote add origin "$origin_url" &&
  git init -q "$other_dir" &&
  git -C "$other_dir" remote add origin https://github.com/someone/elsewhere.git &&
  git init -q "$no_remote_dir" &&
  git init -q "$enterprise_dir" &&
  git -C "$enterprise_dir" remote add origin "https://github.example.invalid/$self_repo.git" &&
  git init -q "$upstream_dir" &&
  git -C "$upstream_dir" remote add origin https://github.com/someone/elsewhere.git &&
  git -C "$upstream_dir" remote add upstream "$origin_url" &&
  git -C "$upstream_dir" config remote.upstream.gh-resolved base &&
  git init -q "$override_dir" &&
  git -C "$override_dir" remote add origin https://github.com/someone/elsewhere.git &&
  git -C "$override_dir" config remote.origin.gh-resolved "$self_repo" &&
  git init -q "$ambiguous_dir" &&
  git -C "$ambiguous_dir" remote add origin "$origin_url" &&
  git -C "$ambiguous_dir" remote add upstream https://github.com/someone/elsewhere.git &&
  git init -q "$empty_resolved_dir" &&
  git -C "$empty_resolved_dir" remote add origin "$origin_url" &&
  git -C "$empty_resolved_dir" config remote.origin.gh-resolved "" &&
  git init -q "$rewrite_dir" &&
  git -C "$rewrite_dir" remote add origin "$origin_url" &&
  git -C "$rewrite_dir" config url.https://proxy.example.invalid/.insteadOf https://github.com/ || exit 1
export CLAUDE_PROJECT_DIR="$hook_dir"
printf '%s\n' '不正なコメント' >"$fixture_dir/invalid.md"
printf '' >"$fixture_dir/empty.md"
printf '%s\n' "$valid_body" >"$fixture_dir/valid.md"
printf '%s\n' "$valid_body" >"$enterprise_dir/invalid.md"
printf '%s\n' '不正なコメント' >"$enterprise_dir/wrong-format.md"
lookup_log="$fixture_dir/lookups"

# 照会先を固定した合成応答。ネットワークを使わず GET の行き先と回数も検査する。PYTHONPATH の sitecustomize.py に
# しないのは、フックの python3 が `-I` で PYTHONPATH を読まなくても偽物を通すため。
mkdir -p "$fixture_dir/fake" "$fixture_dir/bin" || exit 1
cat >"$fixture_dir/fake/fake_github.py" <<'PY'
import io
import json
import os
import time
from urllib.error import HTTPError
from urllib.request import Request
import urllib.request

api = os.environ["COMMENT_CASE_API"]
lookups = os.environ["COMMENT_CASE_LOOKUPS"]
advance = float(os.environ["COMMENT_CASE_SECONDS"])
elapsed = 0.0
if advance:
    time.monotonic = lambda: elapsed
responses = {
    f"{api}/issues/1".casefold(): {"number": 1, "url": f"{api}/issues/1"},
    f"{api}/issues/2".casefold(): {"number": 2, "url": f"{api}/issues/2", "pull_request": {}},
    f"{api}/issues/comments/101".casefold(): {"id": 101, "issue_url": f"{api}/issues/1"},
    f"{api}/issues/comments/102".casefold(): {"id": 102, "issue_url": f"{api}/issues/2"},
}

def urlopen(target, *args, **kwargs):
    global elapsed
    url = target.full_url if isinstance(target, Request) else target
    method = target.get_method() if isinstance(target, Request) else "GET"
    with open(lookups, "a", encoding="utf-8") as log:
        print(f"{method} {url.casefold()}", file=log)
    if advance:
        timeout = kwargs.get("timeout", 0)
        if not 0 < timeout <= min(8, 16 - elapsed):
            raise RuntimeError("lookup used more than its remaining time budget")
        elapsed += advance
    if method == "GET" and (response := responses.get(url.casefold())) is not None:
        return io.BytesIO(json.dumps(response).encode())
    raise HTTPError(url, 404, "fixture: no matching response", {}, None)

urllib.request.urlopen = urlopen

import runpy
import sys

sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
PY

# 引数に検出器のパスがあれば、その直前に偽物を差し込んで本物の python3 へ渡す。他の呼び出し(起動の確認・deny の JSON)は
# そのまま渡す。引数の位置で見ないのは、`-I` などの前置きの引数が付いても検出器の呼び出しにだけ差し込むため。
# パスは本文へ埋めず環境変数で渡す(理由は `case-table.sh` の `place_encoding_pythons`)。
COMMENT_CASE_PYTHON="$(command -v python3)" || exit 1
export COMMENT_CASE_FAKE="$fixture_dir/fake/fake_github.py" COMMENT_CASE_PYTHON
cat >"$fixture_dir/bin/python3" <<'SH' &&
#!/bin/sh
for arg do
  shift
  case "$arg" in *issue-comment-format-violations.py) set -- "$@" "${COMMENT_CASE_FAKE:?}" ;; esac
  set -- "$@" "$arg"
done
exec "${COMMENT_CASE_PYTHON:?}" "$@"
SH
  chmod +x "$fixture_dir/bin/python3" || exit 1


# deny の理由には修正に必要な 8 種類の見出しを載せる。
has_heading_list() {
  local reason="$1" heading
  for heading in '## 着手' '## 報告（フェーズ' '## 計画 v' '## 判断待ち（フェーズ' \
    '## 判断の結果' '## 検証の採否（フェーズ' '## 中断' '## 申し送り'; do
    [[ "$reason" == *"$heading"* ]] || return 1
  done
}

# 照会欄は API ルートからの相対パス。空なら照会しない。複数ならカンマで区切る。
lookup_lines() {
  local paths="$1" path
  local -a entries
  IFS=',' read -r -a entries <<<"$paths"
  for path in "${entries[@]}"; do
    printf 'GET %s\n' "$(printf '%s' "$api_base/$path" | tr '[:upper:]' '[:lower:]')"
  done
}

# 判定が期待どおりだったケースの照会先と deny の案内を確かめ、最初に食い違った点を書く。食い違いが無ければ期待をそのまま書く。
#
# @param $1 期待
# @param $2 照会欄(`lookup_lines` と同じ)
# @param $3 フックの標準出力
verified_decision() {
  local expected="$1" paths="$2" output="$3" reason unknown_target_without_pr_route=false
  if [ "$(cat "$lookup_log")" != "$(lookup_lines "$paths")" ]; then
    printf '照会先不一致'
    return 0
  fi

  if [ "$expected" != deny ]; then
    printf '%s' "$expected"
    return 0
  fi

  reason="$(jq -er '.hookSpecificOutput.permissionDecisionReason' <<<"$output")" || reason=""
  if ! has_heading_list "$reason"; then
    printf '見出しの案内なし'
    return 0
  fi

  { [ "$paths" = issues/3 ] && [[ "$reason" != *'gh pr comment'* ]]; } && unknown_target_without_pr_route=true
  if [ "$unknown_target_without_pr_route" = true ]; then
    printf '宛先不明時の案内なし'
    return 0
  fi

  printf '%s' "$expected"
}

run_case() {
  local expected="$1" paths="$2" label="$3" tool="$4" input="$5"
  local cwd="${6:-$fixture_dir}" elapsed="${7:-0}" payload output status decision
  payload="$(jq -nc --arg n "$tool" --arg cwd "$cwd" --argjson input "$input" \
    '{tool_name: $n, cwd: $cwd, tool_input: $input}')" || exit 1
  : >"$lookup_log"
  output="$(env -u GH_HOST -u GH_REPO PATH="$fixture_dir/bin:$PATH" PYTHONDONTWRITEBYTECODE=1 \
    COMMENT_CASE_API="$api_base" COMMENT_CASE_LOOKUPS="$lookup_log" COMMENT_CASE_SECONDS="$elapsed" bash "$hook" <<<"$payload")"
  status=$?
  decision="$(judge_output "$output" "$status")"
  if [ "$decision" = "$expected" ]; then
    decision="$(verified_decision "$expected" "$paths" "$output")"
  fi
  report_case "$expected" "$decision" "$label"
}

cases_before=$cases_reported
while IFS='|' read -r expected paths label body; do
  body="${body//@@/$'\n'}"
  body="${body//%URL%/$url}"
  input="$(jq -nc --arg repo "$self_repo" --arg body "$body" \
    '$repo | split("/") as [$owner, $name] | {owner: $owner, repo: $name, issue_number: 1, body: $body}')" || exit 1
  run_case "$expected" "$paths" "$label" mcp__github__add_issue_comment "$input"
done <<'ADDITIONS'
pass||着手の見出しを通す|## 着手@@セッション: %URL%
pass||報告の見出しを通す|## 報告（フェーズ 8）@@セッション: %URL%
pass||計画の見出しを通す|## 計画 v12@@セッション: %URL%
pass||判断待ちの見出しを通す|## 判断待ち（フェーズ 1）@@セッション: %URL%
pass||判断の結果の見出しを通す|## 判断の結果@@セッション: %URL%
pass||フェーズ 4 の検証の採否を通す|## 検証の採否（フェーズ 4）@@セッション: %URL%
pass||中断の見出しを通す|## 中断@@セッション: %URL%
pass||申し送りの見出しを通す|## 申し送り@@セッション: %URL%
pass||フェーズ 6 の検証の採否と HTTP の URL を通す|## 検証の採否（フェーズ 6）@@セッション: http://example.com/session
pass||本文の 3 行目以降は検査しない|## 報告（フェーズ 2）@@セッション: %URL%@@## この見出しは制限しない@@長さや根拠ラベルも検査しない
deny|issues/1|1 行目に見出しが無ければ止める|着手しました@@セッション: %URL%
deny|issues/1|一覧に無い見出しなら止める|## 進捗@@セッション: %URL%
deny|issues/1|2 行目に URL が無ければ止める|## 着手@@セッション:
deny|issues/1|3 行目に URL があっても止める|## 着手@@@@セッション: %URL%
deny|issues/1|ホストが無い URL なら止める|## 着手@@セッション: https:///session
deny|issues/1|先頭行が空なら止める|@@## 着手@@セッション: %URL%
deny|issues/1|報告のフェーズ番号 9 は止める|## 報告（フェーズ 9）@@セッション: %URL%
deny|issues/1|検証の採否のフェーズ番号 5 は止める|## 検証の採否（フェーズ 5）@@セッション: %URL%
deny|issues/1|計画 v0 は止める|## 計画 v0@@セッション: %URL%
ADDITIONS
report_cases_ran ADDITIONS "$cases_before"

cases_before=$cases_reported
while IFS='|' read -r expected paths tool label input; do
  input="${input//@OWNER/${self_repo%%/*}}"
  input="${input//@REPO/${self_repo#*/}}"
  input="${input//@@/$'\n'}"
  input="${input//%URL%/$url}"
  if [ "$tool" = Bash ]; then
    input="$(jq -nc --arg command "$input" '{command: $command}')" || exit 1
  fi
  run_case "$expected" "$paths" "$label" "$tool" "$input"
done <<'ROUTES'
pass||mcp__github__add_issue_comment|CRLF の本文を通す|{"owner":"@OWNER","repo":"@REPO","issue_number":1,"body":"## 着手\r\nセッション: %URL%\r\n"}
pass|issues/2|mcp__github__add_issue_comment|MCP の投稿が PR の会話なら書式を検査しない|{"owner":"@OWNER","repo":"@REPO","issue_number":2,"body":"不正なコメント"}
deny|issues/comments/101,issues/1|mcp__github__update_issue_comment|MCP で Issue のコメントを書式外に編集するなら止める|{"owner":"@OWNER","repo":"@REPO","comment_id":101,"body":"不正なコメント"}
pass|issues/comments/102,issues/2|mcp__github__update_issue_comment|MCP の編集が PR の会話なら書式を検査しない|{"owner":"@OWNER","repo":"@REPO","comment_id":102,"body":"不正なコメント"}
pass||mcp__github__add_issue_comment|MCP の反応だけなら通す|{"owner":"@OWNER","repo":"@REPO","issue_number":1,"reaction":"+1"}
pass||Bash|gh issue comment の正しい本文ファイルなら照会なしで通す|gh issue comment 1 --body-file valid.md
deny|issues/1|Bash|gh issue comment は本文より不正な本文ファイルを優先する|gh issue comment 1 --body '## 着手@@セッション: %URL%' --body-file invalid.md
deny|issues/1|Bash|gh api は -f による暗黙の POST の不正な書式を止める|gh api 'repos/{owner}/{repo}/issues/1/comments' -f 'body=不正なコメント'
deny|issues/1|Bash|gh api は -F の本文ファイルが不正なら止める|gh api 'repos/{owner}/{repo}/issues/1/comments' -F body=@invalid.md
deny|issues/1|Bash|gh api は -f より --input の不正な本文を優先する|gh api 'repos/{owner}/{repo}/issues/1/comments' -X POST -f 'body=## 着手@@セッション: %URL%' --input - <<'BODY'@@{"body":"不正なコメント"}@@BODY
pass||Bash|gh api の標準入力の正しい JSON を照会せずに通す|gh api 'repos/{owner}/{repo}/issues/1/comments' --input - <<'BODY'@@{"body":"## 着手\nセッション: %URL%"}@@BODY
deny|issues/comments/101,issues/1|Bash|gh api の PATCH が Issue のコメントなら書式を検査する|gh api 'repos/{owner}/{repo}/issues/comments/101' -X PATCH -f 'body=不正なコメント'
pass|issues/2|Bash|gh api の POST が PR の会話なら書式を検査しない|gh api 'repos/{owner}/{repo}/issues/2/comments' -X POST -f 'body=不正なコメント'
deny|issues/3|Bash|共有経路で宛先不明なら PR 専用経路を案内して止める|gh api 'repos/{owner}/{repo}/issues/3/comments' -f 'body=不正なコメント'
pass||Bash|gh pr comment は書式を検査しない|gh pr comment 1 -b '不正なコメント'
pass||Bash|gh issue comment の PR 明示 URL は照会しない|gh issue comment https://github.com/@OWNER/@REPO/pull/2 -b '不正なコメント'
pass||Bash|gh api の PR レビュー経路は照会しない|gh api 'repos/{owner}/{repo}/pulls/2/comments' -X POST -f 'body=不正なコメント'
pass||Bash|別リポジトリの Issue には照会しない|gh issue comment -R someone/elsewhere 1 -b '不正なコメント'
pass||Bash|GH_REPO で指定した別リポジトリのプレースホルダーを照会しない|GH_REPO=someone/elsewhere gh api 'repos/{owner}/{repo}/issues/1/comments' -f 'body=不正なコメント'
pass||Bash|同名でも別ホストを自リポジトリ扱いしない|gh api --hostname github.example.invalid repos/@OWNER/@REPO/issues/1/comments -f 'body=不正なコメント'
pass||Bash|gh api の GET は照会しない|gh api 'repos/{owner}/{repo}/issues/1/comments'
pass||Bash|gh api の DELETE は照会しない|gh api 'repos/{owner}/{repo}/issues/comments/101' -X DELETE
pass||Bash|ブラウザを開くだけなら照会しない|gh issue comment 1 --web
pass||Bash|直近のコメントの削除なら照会しない|gh issue comment 1 --delete-last --yes
pass||Bash|他のコマンドの引数にある投稿文字列は照会しない|echo "gh api repos/{owner}/{repo}/issues/1/comments -f body=bad"
ROUTES
report_cases_ran ROUTES "$cases_before"

cases_before=$cases_reported
while IFS='|' read -r expected paths directory label command; do
  command="${command//@SELF/$self_repo}"
  command="${command//@@/$'\n'}"
  command="${command//%URL%/$url}"
  input="$(jq -nc --arg command "$command" '{command: $command}')" || exit 1
  run_case "$expected" "$paths" "$label" Bash "$input" "$fixture_dir/$directory"
done <<'BASH_BOUNDARY'
deny|issues/1|.|対象リポジトリと同じ cwd の番号指定は検査する|gh issue comment 1 -b '不正なコメント'
pass||other|別リポジトリの cwd の番号指定を照会しない|gh issue comment 1 -b '不正なコメント'
pass||other|別リポジトリの cwd のプレースホルダーを照会しない|gh api 'repos/{owner}/{repo}/issues/1/comments' -f body=bad
pass||no-remote|origin がない cwd の番号指定を照会しない|gh issue comment 1 -b '不正なコメント'
pass||no-remote|origin がない cwd のプレースホルダーを照会しない|gh api 'repos/{owner}/{repo}/issues/1/comments' -f body=bad
pass||enterprise|別ホストの cwd で API のホストが未指定なら照会しない|gh api 'repos/@SELF/issues/1/comments' -f body=bad
pass||.|GH_HOST が別ホストなら同じ名前でも API を照会しない|GH_HOST=github.example.invalid gh api 'repos/@SELF/issues/1/comments' -f body=bad
deny|issues/1|enterprise|公開 GitHub を明示した API は別ホストの cwd の名前でプレースホルダーを展開する|gh api --hostname github.com 'repos/{owner}/{repo}/issues/1/comments' -f body=bad
deny|issues/1|.|GH_REPO が別ホストでも API のホストとリポジトリが明示されていれば検査する|GH_REPO=github.example.invalid/someone/elsewhere gh api --hostname github.com 'repos/@SELF/issues/1/comments' -f body=bad
deny|issues/1|enterprise|公開 GitHub ホストを明示した API は別ホストの cwd でも検査する|gh api --hostname github.com 'repos/@SELF/issues/1/comments' -f body=bad
deny|issues/1|other|自リポジトリの Issue URL は別 cwd でも検査する|gh issue comment https://github.com/@SELF/issues/1 -b '不正なコメント'
deny|issues/1|other|自リポジトリの -R 指定は別 cwd でも検査する|gh issue comment -R @SELF 1 -b '不正なコメント'
deny|issues/1|other|自リポジトリの GH_REPO は別 cwd のプレースホルダーに優先する|GH_REPO=@SELF gh api 'repos/{owner}/{repo}/issues/1/comments' -f body=bad
deny|issues/1|other|自リポジトリの明示 API 経路は別 cwd でも検査する|gh api 'repos/@SELF/issues/1/comments' -f body=bad
pass||.|cd の後の暗黙の番号指定は元の cwd で照会しない|cd other && gh issue comment 1 -b '不正なコメント'
pass||.|cd の後の暗黙のプレースホルダーは元の cwd で照会しない|cd other && gh api 'repos/{owner}/{repo}/issues/1/comments' -f body=bad
pass||.|別ホストへの cd 後は API にリポジトリ名が明記されても照会しない|cd enterprise && gh api 'repos/@SELF/issues/1/comments' -f body=bad
pass||.|cd 後の相対本文ファイルを移動前の cwd から読まない|cd enterprise && gh issue comment https://github.com/@SELF/issues/1 --body-file invalid.md
deny|issues/1|enterprise|別 cwd の独立した呼び出しは明示ホストと相対本文で検査する|gh api --hostname github.com 'repos/@SELF/issues/1/comments' -F body=@wrong-format.md
deny|issues/1|.|2 行目のホストが未評価の環境変数なら止める|gh issue comment 1 -b "## 着手@@セッション: https://${SESSION_HOST}"
pass||.|3 行目の未評価の環境変数は検査しない|gh issue comment 1 -b "## 着手@@セッション: %URL%@@${BODY}"
pass||.|フラグなしなら対話入力を照会しない|gh issue comment 1
pass||.|エディタ入力は照会しない|gh issue comment 1 --editor
pass||.|エディタと本文を併用すると gh が引数エラーにするので照会しない|gh issue comment 1 --editor --body bad
deny|issues/1|.|明示した空の本文は対話入力ではない|gh issue comment 1 --body ''
deny|issues/1|.|空の本文ファイルは対話入力ではない|gh issue comment 1 --body-file empty.md
deny|issues/1|.|エディタを false にした明示本文は検査する|gh issue comment 1 --editor=false -b bad
deny|issues/1|.|コマンド置換のあとで上書きされる本文で投稿を通さない|result="$(gh issue comment 1 -F invalid.md)"@@cat >invalid.md <<'EOF'@@## 着手@@セッション: %URL%@@EOF
pass||.|同じ呼び出しで先に置いた本文ファイルから直接投稿する|cat >written.md <<'EOF'@@## 着手@@セッション: %URL%@@EOF@@gh issue comment 1 -F written.md
pass||.|親側で書き換えない本文ならコマンド置換でも読める|result="$(gh issue comment 1 -F valid.md)"
deny|issues/1|upstream|番号指定は origin より gh が選択済みの upstream が優先|gh issue comment 1 -b bad
deny|issues/1|upstream|API のプレースホルダーも選択済みの upstream が優先|gh api 'repos/{owner}/{repo}/issues/1/comments' -f body=bad
deny|issues/1|override|対象が owner/repo で保存された gh の既定値も使う|gh issue comment 1 -b bad
deny|issues/1|empty-resolved|空の gh-resolved は選択済みとして数えない|gh issue comment 1 -b bad
pass||ambiguous|既定のない複数リモートで番号が来ても宛先を推測しない|gh issue comment 1 -b bad
pass||ambiguous|既定のない複数リモートで API の宛先を推測しない|gh api 'repos/{owner}/{repo}/issues/1/comments' -f body=bad
deny|issues/1|ambiguous|複数リモートでも明示した自リポジトリは検査する|gh issue comment -R @SELF 1 -b bad
deny|issues/1|rewrite|接続用の URL 書き換えでは gh の検査対象を変えない|gh issue comment 1 -b bad
deny|issues/1|.|最初に拒否が確定したら後続の照会をしない|gh issue comment 1 -b bad; gh issue comment 2 -b bad
deny|issues/1|other|自リポジトリの GH_REPO は別 cwd の番号指定に優先する|GH_REPO=@SELF gh issue comment 1 -b bad
deny|issues/1|.|番号指定の -R は GH_REPO に優先する|GH_REPO=someone/elsewhere gh issue comment -R @SELF 1 -b bad
pass||.|GH_HOST が別ホストなら -R が同じ名前でも番号指定を照会しない|GH_HOST=github.example.invalid gh issue comment -R @SELF 1 -b bad
deny|issues/1|enterprise|-R に付けた公開 GitHub のホストは別ホストの cwd に優先する|gh issue comment -R github.com/@SELF 1 -b bad
pass||enterprise|別ホストの cwd では -R が同じ名前でも番号指定を照会しない|gh issue comment -R @SELF 1 -b bad
pass||.|別リポジトリの Issue URL は自リポジトリの cwd でも照会しない|gh issue comment https://github.com/someone/elsewhere/issues/1 -b bad
deny|issues/1|.|API の --hostname は GH_HOST に優先する|GH_HOST=github.example.invalid gh api --hostname github.com 'repos/@SELF/issues/1/comments' -f body=bad
pass||.|GH_REPO が別ホストで API のホストが未指定なら照会しない|GH_REPO=github.example.invalid/someone/elsewhere gh api 'repos/@SELF/issues/1/comments' -f body=bad
pass||enterprise|公開ホストの GH_REPO でも別ホストの remote があれば照会しない|GH_REPO=github.com/@SELF gh api 'repos/@SELF/issues/1/comments' -f body=bad
deny|issues/1|enterprise|GH_HOST で公開 GitHub を明示した API も別ホストの cwd の名前でプレースホルダーを展開する|GH_HOST=github.com gh api 'repos/{owner}/{repo}/issues/1/comments' -f body=bad
pass||.|gh api の --input のファイルが正しい JSON なら照会せずに通す|cat >payload.json <<'EOF'@@{"body":"## 着手\nセッション: %URL%"}@@EOF@@gh api 'repos/@SELF/issues/1/comments' --input payload.json
deny|issues/1|.|API のホストの大文字小文字は区別しない|GH_HOST=GitHub.com gh api 'repos/@SELF/issues/1/comments' -f body=bad
BASH_BOUNDARY
report_cases_ran BASH_BOUNDARY "$cases_before"

# 同じ URL の書き換えを対象リポジトリ(CLAUDE_PROJECT_DIR)に設定しても、MCP の自リポジトリは raw origin で識別する。
git -C "$hook_dir" config url.https://proxy.example.invalid/.insteadOf https://github.com/ || exit 1
input="$(jq -nc --arg repo "$self_repo" '$repo | split("/") as [$owner, $name] |
  {owner: $owner, repo: $name, issue_number: 1, body: "不正なコメント"}')" || exit 1
run_case deny issues/1 "接続用の URL 書き換えでは MCP の検査対象を変えない" mcp__github__add_issue_comment "$input"
# fetch が使う最初の URL を後続の URL で上書きしない。
git -C "$hook_dir" config --add remote.origin.url https://github.com/someone/elsewhere.git || exit 1
run_case deny issues/1 "複数の origin URL では最初の自リポジトリを検査する" mcp__github__add_issue_comment "$input"
input_other="$(jq -nc '{owner: "someone", repo: "elsewhere", issue_number: 1, body: "不正なコメント"}')" || exit 1
run_case pass "" "複数の origin URL では後続の別リポジトリを検査しない" mcp__github__add_issue_comment "$input_other"
git -C "$hook_dir" config --unset-all remote.origin.url '^https://github\.com/someone/elsewhere\.git$' || exit 1
git -C "$hook_dir" config --unset url.https://proxy.example.invalid/.insteadOf || exit 1

# PR の編集を 2 回の照会で特定した時点で予算を使い切る。次の候補への GET を行わない。
input="$(jq -nc --arg command "
gh api 'repos/$self_repo/issues/comments/102' -X PATCH -f body=bad
gh issue comment 2 -b bad
" '{command: $command}')" || exit 1
run_case deny issues/comments/102,issues/2 "コメント編集も同じ予算を使い、残り時間が無ければ照会しない" Bash "$input" "$fixture_dir" 8

: >"$lookup_log"
input="$(jq -nc --arg repo "$self_repo" '$repo | split("/") as [$owner, $name] |
  {owner: $owner, repo: $name, issue_number: 1, body: "不正なコメント"}')" || exit 1
report_planted_python_cases "$hook" "$(jq -nc --argjson input "$input" '{tool_name: "mcp__github__add_issue_comment", tool_input: $input}')" \
  "PATH=$fixture_dir/bin:$PATH
COMMENT_CASE_API=$api_base
COMMENT_CASE_LOOKUPS=$lookup_log
COMMENT_CASE_SECONDS=0"

report_stdio_encoding_cases "$hook" <<ENCODING_CASES
deny|見出しの無い日本語のコメントを、UTF-8 のときと同じ理由で止める|{"tool_name":"mcp__github__add_issue_comment","tool_input":$input}
pass|日本語の見出しとセッションの行を持つコメントを通す|{"tool_name":"mcp__github__add_issue_comment","tool_input":$(jq -nc --arg body "$valid_body" '{owner: "acme", repo: "widgets", issue_number: 1, body: $body}')}
ENCODING_CASES

exit "$cases_failed"

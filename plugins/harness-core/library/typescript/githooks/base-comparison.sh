# shellcheck shell=bash
#
# base との差分を見る検査が共有する、比べる base と、HEAD との共通の祖先(merge-base)の決め方。source して使う。
#
# source の前に、呼び出し側が検査の名前を `check_name` に置く(理由の頭と使い方の綴りに使う)。`source` にファイル名の後の
# 引数は渡さない(呼び出し側が受けた引数を、ここで検査するため)。
# source すると、カレントを作業ツリーの根へ移し、`merge_base` に共通の祖先の commit を入れ、検査できなかったときに終える
# `exit_unavailable` を定義する。
#
# base は次の順で決める。
# 1. 環境変数 `PRE_PUSH_BASE` が空でなければそれ(commit として引けなければ検査できない。空文字は無いとみなす)
# 2. `refs/remotes/origin/HEAD`
# 3. `GIT_TERMINAL_PROMPT=0 git ls-remote --symref origin HEAD` が返す origin の既定のブランチの追跡ブランチ
#    (`origin/HEAD` があれば ls-remote は呼ばない)。`origin/HEAD` が無いと push のたびに origin へ繋ぎ、ssh の passphrase や
#    GUI の credential helper がプロンプトを出しうる。`git remote set-head origin --auto` を 1 度打てば ls-remote を通らなくなる
#
# 次のときは、呼び出し側へ戻らずに検査ごと終わる。
# - どれも無い(origin が無い・HEAD に commit が無いを含む): 標準出力に `<check_name>: …飛ばします` の 1 行を出して exit 0
# - 引数を渡した / git の作業ツリーの外 / 根へ移れない / `PRE_PUSH_BASE` が commit として引けない / base と HEAD の共通の祖先が
#   見えない(浅い clone ならそう出す): 理由を `<check_name>: <理由>` で標準エラーへ出して exit 2

# `check_name` は source する側が置き、`merge_base` は source する側が読む。
# shellcheck disable=SC2154,SC2034

# 検査できないことを理由とともに標準エラーへ出し、exit 2 で終える。
#
# @param $1 理由
exit_unavailable() {
  printf '%s: %s\n' "$check_name" "$1" >&2
  exit 2
}

if [ "$#" -ne 0 ]; then
  exit_unavailable "引数は取りません(使い方: bash harness/githooks/typescript/$check_name.sh)"
fi

top="$(git rev-parse --show-toplevel 2>/dev/null)" || exit_unavailable 'git の作業ツリーの外では検査できません'
CDPATH='' cd -- "$top" || exit_unavailable "$top へ移れません"

skip_message="$check_name: 比べる base が決まらないため飛ばします"

base="${PRE_PUSH_BASE:-}"
if [ -n "$base" ] && ! git rev-parse --verify -q "$base^{commit}" >/dev/null; then
  exit_unavailable "PRE_PUSH_BASE の $base を commit として引けません"
fi
if ! git rev-parse --verify -q 'HEAD^{commit}' >/dev/null; then
  echo "$skip_message(HEAD に commit がありません)"
  exit 0
fi
if [ -z "$base" ] && git rev-parse --verify -q 'refs/remotes/origin/HEAD^{commit}' >/dev/null; then
  base=refs/remotes/origin/HEAD
fi
if [ -z "$base" ]; then
  default_ref="$(GIT_TERMINAL_PROMPT=0 git ls-remote --symref origin HEAD 2>/dev/null </dev/null |
    awk '$1 == "ref:" && $3 == "HEAD" { print $2; exit }')"
  tracking="refs/remotes/origin/${default_ref#refs/heads/}"
  has_tracking=no
  [ -n "$default_ref" ] && git rev-parse --verify -q "$tracking^{commit}" >/dev/null && has_tracking=yes
  if [ "$has_tracking" = no ]; then
    echo "$skip_message(PRE_PUSH_BASE が無く、origin の既定のブランチの追跡ブランチも見つかりません)"
    exit 0
  fi
  base="$tracking"
fi

if ! merge_base="$(git merge-base "$base" HEAD 2>/dev/null)"; then
  if [ "$(git rev-parse --is-shallow-repository 2>/dev/null)" = true ]; then
    exit_unavailable "$base と HEAD の共通の祖先が見えません(浅い clone です。履歴を深く取ってから走らせてください)"
  fi
  exit_unavailable "$base と HEAD の共通の祖先が見えません"
fi

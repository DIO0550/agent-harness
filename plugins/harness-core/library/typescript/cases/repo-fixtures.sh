# shellcheck shell=bash
#
# typescript の差分の検査の判定表が共有する、使い捨ての git リポジトリの組み立て。source して使う。
#
# source の前に、呼び出し側が一時ディレクトリを `work` に置く(消すのも呼び出し側)。source すると `repo`(リポジトリ)と
# `origin`(bare のリポジトリ)のパスを `work` の下に決め、git の環境変数を固定し、`PRE_PUSH_BASE` を外す。

# `base_commit` は source した側が読み、このファイルの中では書くだけなので未使用と出る。
# shellcheck disable=SC2034

# 走らせる人の global / system の設定(commit の署名・既定のブランチ名など)で一時リポジトリの組み方が変わらないようにする。
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=cases GIT_AUTHOR_EMAIL=cases@example.invalid
export GIT_COMMITTER_NAME=cases GIT_COMMITTER_EMAIL=cases@example.invalid
# 走らせる人の環境に base が残っていると、渡さないケースの経路が変わる。
unset PRE_PUSH_BASE

repo="${work:?}/repo"
origin="${work:?}/origin.git"

# 前のケースのリポジトリと origin を消し、`README.md` だけを持つ base の commit を 1 つ置いたリポジトリを作る。
# base の commit は `base_commit` に入れる。
#
# @param $1 ブランチ名(既定は main)
start_repo() {
  rm -rf "${repo:?}" "${origin:?}" || return 1
  git init -q -b "${1:-main}" "$repo" || return 1
  printf '# fixture\n' >"$repo/README.md" || return 1
  commit_all base || return 1
  base_commit="$(git -C "$repo" rev-parse HEAD)"
}

# リポジトリの中にファイルを書く(親のディレクトリも作る)。
#
# @param $1 リポジトリからの相対パス
# @param $2 中身
put() {
  mkdir -p "$(dirname "$repo/$1")" || return 1
  printf '%s' "$2" >"$repo/$1"
}

# 作業ツリーをすべて追跡に入れて commit する。
#
# @param $1 commit のメッセージ
commit_all() {
  git -C "$repo" add -A && git -C "$repo" commit -q -m "$1"
}

# ローカルの bare リポジトリを origin にして、今のブランチを push する。
#
# @param $1 origin の既定のブランチ名(既定は main)
push_to_origin() {
  local branch="${1:-main}"
  git init -q --bare -b "$branch" "$origin" || return 1
  git -C "$repo" remote add origin "$origin" || return 1
  git -C "$repo" push -q origin "$branch" 2>/dev/null
}

# `refs/remotes/origin/HEAD` を origin の main の追跡ブランチへ向ける。
set_origin_head() {
  git -C "$repo" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
}

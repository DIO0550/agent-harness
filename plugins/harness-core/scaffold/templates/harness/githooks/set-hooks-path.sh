#!/usr/bin/env bash
#
# `core.hooksPath` を harness/githooks へ向ける。
#
# Claude Code のセッションの開始時に harness-core プラグインのフックが呼ぶ。フックが効かない環境では、インストールの
# 後処理(npm の `prepare` 等)から呼ぶか、クローンのあと手で 1 度実行する(harness/githooks/README.md「配線」)。
#
# 別の値があっても上書きする。残すかどうかの判定は呼ぶ側が持つ。
#
# 失敗しても呼び出し元は止めない。インストールの後処理から呼ぶとき、git の
# 無い環境でインストールごと落とすと、検査のための設定が開発そのものを妨げることになる。
set -uo pipefail

if ! command -v git >/dev/null 2>&1; then
  echo "githooks: git が無いため core.hooksPath の設定を飛ばします" >&2
  exit 0
fi

if ! git rev-parse --git-dir >/dev/null 2>&1; then
  echo "githooks: git リポジトリではないため core.hooksPath の設定を飛ばします" >&2
  exit 0
fi

if ! git config core.hooksPath harness/githooks; then
  echo "githooks: core.hooksPath の設定に失敗しました。手で 'git config core.hooksPath harness/githooks' を実行してください" >&2
  exit 0
fi

echo "githooks: core.hooksPath = harness/githooks"

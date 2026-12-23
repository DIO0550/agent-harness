#!/usr/bin/env bash
#
# git が追跡するシェルスクリプト(`*.sh` と `harness/githooks/pre-push`)の構文を `bash -n` で、lint を shellcheck で見る。
# 辿る source は `.shellcheckrc`、外す指摘は各ファイルの先頭の指示が持つ。見出しと、飛ばしたことの文言は呼ぶ側が出す。
#
# 使い方:
#   bash harness/githooks/lint-shell-scripts.sh                            # shellcheck が無ければ落ちる(CI の lint.yml)
#   bash harness/githooks/lint-shell-scripts.sh --skip-missing-shellcheck  # shellcheck が無ければ構文だけを見て通す(pre-push)
#
# @returns 構文の誤りがあれば `bash -n` の終了コード、指摘があれば shellcheck の終了コード。shellcheck が無いときは、
#   引数が無ければ 127、`--skip-missing-shellcheck` なら構文の結果。受け付けない引数なら 2
set -euo pipefail

skip_missing_shellcheck=false
case "$#:${1:-}" in
  0:) ;;
  1:--skip-missing-shellcheck) skip_missing_shellcheck=true ;;
  *)
    printf '使い方: bash harness/githooks/lint-shell-scripts.sh [--skip-missing-shellcheck]\n' >&2
    exit 2
    ;;
esac

cd "$(git rev-parse --show-toplevel)"

scripts=()
while IFS= read -r -d '' script; do
  scripts+=("$script")
done < <(git ls-files -z '*.sh' 'harness/githooks/pre-push')

for script in "${scripts[@]}"; do
  bash -n "$script"
done

if ! command -v shellcheck >/dev/null 2>&1; then
  [ "$skip_missing_shellcheck" = true ] && exit 0
  echo "shellcheck が無い" >&2
  exit 127
fi

shellcheck "${scripts[@]}"

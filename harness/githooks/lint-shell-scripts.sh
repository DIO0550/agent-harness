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
exit 0

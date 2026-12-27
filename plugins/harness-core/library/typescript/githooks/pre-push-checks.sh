#!/usr/bin/env bash
#
# typescript の push 前の検査の入口。生成した pre-push と `.github/workflows/stack-githooks.yml` が
# `bash harness/githooks/typescript/pre-push-checks.sh </dev/null` で 1 回ずつ呼ぶ。
#
# 使い方: bash harness/githooks/typescript/pre-push-checks.sh
# リポジトリの根をカレントにして added-lint-suppressions.sh を引数なしで、標準入力を空にして 1 回呼び、その終了コードで終わる。
# 環境変数(`PRE_PUSH_BASE` など)はそのまま渡す。
# 検査できないとき(検査の置き場へ移れない / git の作業ツリーの外 / 根へ移れない)は、理由を `pre-push: <理由>` で
# 標準エラーへ出し、検査を呼ばずに exit 2。
#
# 手続きのスクリプトで、関数は無い。ファイル名は手続きの名前にする。

set -uo pipefail

here="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)" || {
  echo "pre-push: typescript の検査の置き場へ移れません" >&2
  exit 2
}
top="$(git rev-parse --show-toplevel)" || {
  echo "pre-push: git の作業ツリーの外では typescript の検査ができません" >&2
  exit 2
}
CDPATH='' cd -- "$top" || {
  echo "pre-push: $top へ移れないため、typescript の検査ができません" >&2
  exit 2
}

echo "pre-push: typescript の added-lint-suppressions"
bash "$here/added-lint-suppressions.sh" </dev/null

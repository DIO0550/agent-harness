#!/usr/bin/env bash
#
# `plugins/harness-core/` を変えた差分が plugin.json の version を semver で上げているかを確かめる。
# 変えたかは base との merge-base から、版は base の先端の版と比べる。
#
# 使い方: bash .github/scripts/check-plugin-version-bump.sh <base>
# 終了コード: 0 = 変えていない・上げた / 1 = 上げていない・HEAD の plugin.json が読めない・版の形が崩れた /
# 2 = 比べられない(jq が無い・base を渡していない・引けない・共通の祖先が見えない・base 側の版が読めない)
#
# 手続きのスクリプトで、関数は HEAD・base・merge-base から呼ぶ補助。ファイル名は手続きの名前にする(前例 `check-pr-closing-issue.sh`)。
set -uo pipefail

if ! command -v jq >/dev/null 2>&1; then
  echo "比べられない: jq が無い"
  exit 2
fi

if [ $# -ne 1 ]; then
  echo "使い方: check-plugin-version-bump.sh <base>"
  exit 2
fi
base="$1"
plugin_dir=plugins/harness-core
manifest=$plugin_dir/.claude-plugin/plugin.json
semver_re='^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'

# rev の plugin.json の version を出す。
#
# @param $1 版を読む rev
# @returns 読めれば version の値(文字列でなければ JSON の表記、無ければ空)を出して 0。
#   rev に plugin.json が無い・JSON のオブジェクトとして読めなければ、その理由を出して 1
version_of() {
  local rev="$1" json
  if ! json="$(git show "$rev:$manifest" 2>/dev/null)"; then
    echo "$rev に $manifest が無い"
    return 1
  fi
  if ! jq -e 'type == "object"' >/dev/null 2>&1 <<<"$json"; then
    echo "$rev の $manifest が JSON のオブジェクトとして読めない"
    return 1
  fi
  jq -r '.version // "" | if type == "string" then . else tojson end' <<<"$json"
}

# 判定表が一時リポジトリの中から呼ぶので、スクリプトの置き場所ではなく作業ディレクトリのリポジトリを見る。
cd "$(git rev-parse --show-toplevel)" || exit 2

if ! git rev-parse --verify -q "$base^{commit}" >/dev/null; then
  echo "比べられない: base $base が引けない"
  exit 2
fi

if ! merge_base="$(git merge-base "$base" HEAD)"; then
  if [ "$(git rev-parse --is-shallow-repository)" = true ]; then
    echo "比べられない: 浅い clone で $base との共通の祖先が見えない。git fetch --unshallow で履歴を取ってから走らせ直す"
    exit 2
  fi
  echo "比べられない: $base と HEAD に共通の祖先が無い"
  exit 2
fi

# base の先端と差分を取ると、分岐の後に base が入れたプラグインの変更がこのブランチの巻き戻しに見える。
if git diff --quiet "$merge_base" HEAD -- "$plugin_dir"; then
  echo "$plugin_dir を変えていない"
  exit 0
fi

# 版を merge-base の版と比べない。同じ版へ上げた 2 本の PR が両方通り、git もコンフリクトせずマージする。
if ! base_version="$(version_of "$base")"; then
  echo "比べられない: $base_version"
  exit 2
fi
if ! [[ "$base_version" =~ $semver_re ]]; then
  echo "比べられない: $base の版の形が X.Y.Z でない（${base_version:-無い}）"
  exit 2
fi
base_parts=("${BASH_REMATCH[@]:1}")

if ! head_version="$(version_of HEAD)"; then
  echo "plugin.json を読めない: $head_version"
  exit 1
fi
if ! [[ "$head_version" =~ $semver_re ]]; then
  echo "版の形が X.Y.Z でない（${head_version:-無い}）"
  exit 1
fi
head_parts=("${BASH_REMATCH[@]:1}")

# 文字列ではなく数で、major・minor・patch の順に比べる(0.1.9 → 0.1.10 は上げた)。
for i in 0 1 2; do
  if [ "${head_parts[$i]}" -gt "${base_parts[$i]}" ]; then
    echo "$base_version から $head_version へ上げた"
    exit 0
  fi
  if [ "${head_parts[$i]}" -lt "${base_parts[$i]}" ]; then
    break
  fi
done

echo "版を上げていない: base $base_version・HEAD $head_version"
if merge_base_version="$(version_of "$merge_base")"; then
  if [ "$merge_base_version" != "$base_version" ]; then
    echo "$base が分岐の後に版を $merge_base_version から $base_version へ上げた。$base を取り込んで $base_version より上へ上げ直す"
  fi
fi
echo "決まりは README.md「プラグインを変えたら版を上げる」"
exit 1

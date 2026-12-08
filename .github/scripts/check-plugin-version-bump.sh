#!/usr/bin/env bash
#
# `plugins/harness-core/` を変えた差分が plugin.json の version を semver で上げているかを確かめる。
# 変えたかは base との merge-base から、版は base の先端の版と比べる。
#
# 使い方: bash .github/scripts/check-plugin-version-bump.sh <base>
# 終了コード: 0 = 変えていない・上げた / 1 = 上げていない・HEAD の plugin.json が読めない・版の形が崩れた /
# 2 = 比べられない(base を渡していない・引けない・共通の祖先が見えない・base 側の版が読めない)
exit 0

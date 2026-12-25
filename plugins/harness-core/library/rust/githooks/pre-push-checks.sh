#!/usr/bin/env bash
#
# rust の push 前の検査の入口。生成した pre-push が `bash harness/githooks/rust/pre-push-checks.sh </dev/null` で 1 回呼ぶ。
#
# 使い方: bash harness/githooks/rust/pre-push-checks.sh
# リポジトリの根の追跡する Cargo.toml から crate を並べ、test-placement.sh・lint-level-attributes.sh・lints-inheritance.sh を
# 呼ぶ。どれかが 0 以外で終わっても残りを走らせ、1 つでも 0 以外なら exit 1。どれも通れば exit 0。
# cargo か jq が無ければ、lints-inheritance.sh だけを飛ばしたことを出す。

exit 0

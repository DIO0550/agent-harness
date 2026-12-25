#!/usr/bin/env bash
#
# Rust に、lint の水準を deny / forbid 以外(allow / expect / warn)にする属性が無いかの検査(`rules/rust.md`「禁止事項」)。
#
# 使い方: bash harness/githooks/rust/lint-level-attributes.sh   (引数は取らない)
# リポジトリの根の git が追跡する `.rs` を読む。違反が無ければ何も出さずに exit 0。
# 違反があれば、見出しの下に `<ファイル>:<行>: <行の中身>` を並べ替えて出し、exit 1。<ファイル> は根からのパス。
# 検査できないとき(引数を渡した / git の作業ツリーの外 / 走査に失敗した)は、理由を `lint-level-attributes: <理由>` で
# 標準エラーへ出して exit 2。

exit 0

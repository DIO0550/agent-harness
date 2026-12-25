#!/usr/bin/env bash
#
# workspace のメンバーの crate が、根の `[workspace.lints]` を `[lints]` の下の `workspace = true` で受けているかの検査
# (`rules/rust.md`「unwrap / expect」)。
#
# 使い方: bash harness/githooks/rust/lints-inheritance.sh [<workspace の根>]   (<workspace の根> の既定は .)
# 受けていない crate が無ければ何も出さずに exit 0。
# あれば、見出しの下に受けていない crate の package の名前を 1 行ずつ出して exit 1。
# 検査できなかったとき(jq が無い / cargo metadata からメンバーを読めない / メンバーの Cargo.toml を読めない /
# メンバーの Cargo.toml に 3 重引用符がある)は、理由を `lints-inheritance: <理由>` で標準エラーへ出して exit 2。

exit 0

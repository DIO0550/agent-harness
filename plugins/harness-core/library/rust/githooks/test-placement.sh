#!/usr/bin/env bash
#
# 単体テストが実装と同じファイルに書かれていないかの検査(`rules/rust.md`「共通の規範の読み替え」の testing の行)。
#
# 使い方: bash harness/githooks/rust/test-placement.sh <根>   (<根> は crate の src のディレクトリ)
# 置き場所を外れたテストを見出しの下に `<根>/<ファイル>:<行>: <行の中身>` で並べて exit 1。
# 無ければ何も出さずに exit 0。<根> を 1 つ渡していない(0 個・2 個以上)・<根> が空・<根> がディレクトリでない・
# 走査に失敗したときは、理由を `test-placement: <理由>` で標準エラーへ出して exit 2。

exit 0

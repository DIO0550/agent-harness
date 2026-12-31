#!/usr/bin/env bash
#
# 単体テストが実装と同じファイルに書かれていないかの検査(`rules/rust/rust.md`「共通の規範の読み替え」の `rules/testing/testing.md`「配置と命名」の行)。
#
# 使い方: bash harness/githooks/rust/test-placement.sh <根>   (<根> は crate の src のディレクトリ)
# 置き場所を外れたテストを見出しの下に `<根>/<ファイル>:<行>: <行の中身>` で並べて exit 1。
# 無ければ何も出さずに exit 0。<根> を 1 つ渡していない(0 個・2 個以上)・<根> が空・<根> がディレクトリでない・
# 走査に失敗したときは、理由を `test-placement: <理由>` で標準エラーへ出して exit 2。
#
# 手続きのスクリプトで、関数は検査できなかったときに終える補助。ファイル名は手続きの名前にする。
#
# テストを置いてよい場所は、<根> からの相対パスで、名前がちょうど `tests.rs` のファイルと `tests/` の下。
# 一覧に無い置き場所は「外れた」側へ倒れる。
#
# 拾うのは、行頭(字下げは除く)のテストの属性(`#[test]` / `#[tokio::test]` のような道のついたもの /
# `#[cfg_attr(test, test)]`)と、`#[cfg(test)]` の直後に中身ごと書いたモジュール(`mod x {`)。
# 行頭に限るのは、doc コメントの例や文字列の中の `#[test]` を拾わないため。
#
# 見ない形
# - シンボリックリンク(`find -type f` は辿らない)
# - <根> の下は追跡しているかを問わず読む(まだ add していない実装のファイルのテストでも push が止まる)。
#   lint-level-attributes.sh は追跡するファイルだけを読む

# awk のプログラムの `$0` と、メッセージのバッククォートで囲んだ Rust の綴りは、シェルに展開させない。
# shellcheck disable=SC2016
set -uo pipefail

check_name=test-placement

# 検査できなかった理由を標準エラーへ出し、exit 2 で終える。
#
# @param $1 理由
exit_unavailable() {
  printf '%s: %s\n' "$check_name" "$1" >&2
  exit 2
}

root_usage='根に crate の src のディレクトリを 1 つ渡してください'
if [ "$#" -ne 1 ]; then
  exit_unavailable "${root_usage}（受け取った根の数: $#）"
fi
if [ -z "$1" ]; then
  exit_unavailable "${root_usage}（受け取った根: 空）"
fi
root="$1"
if [ ! -d "$root" ]; then
  exit_unavailable "$root はディレクトリではありません"
fi

# <根> からの相対パスを返す関数と、テストを置いてよいファイルかを返す関数。
# <根> へ移ってから相対パスで照らすのは、絶対パスで見ると <根> の上に `tests/` があるだけで根の中の全部がテストのファイルになるため。
test_file_path_awk='
function relative_path_of(filename) {
  sub(/^\.\//, "", filename)
  return filename
}
function is_test_file_path(path) {
  return path ~ /(^|\/)tests\.rs$/ || path ~ /(^|\/)tests\//
}
'

# `#[cfg(test)]` の後の空行・コメント・他の属性は読み飛ばし、それ以外の行が来たら直前の `#[cfg(test)]` を忘れる。
misplaced_awk='
  FNR == 1 {
    cfg_test = 0
    path = relative_path_of(FILENAME)
    allowed = is_test_file_path(path)
  }
  allowed { next }
  /^[[:space:]]*#\[(cfg_attr\(test,[[:space:]]*)?([[:alnum:]_]+::)*test\)?\]/ {
    print root "/" path ":" FNR ": " $0
    cfg_test = 0
    next
  }
  /^[[:space:]]*#\[cfg\(test\)\][[:space:]]*$/ { cfg_test = 1; next }
  cfg_test && /^[[:space:]]*(pub(\([^)]*\))?[[:space:]]+)?mod[[:space:]]+[[:alnum:]_]+[[:space:]]*\{/ {
    print root "/" path ":" FNR ": " $0
    cfg_test = 0
    next
  }
  /^[[:space:]]*(#\[|\/\/|$)/ { next }
  { cfg_test = 0 }
'

# CDPATH が設定されていると、相対パスの cd が移動先を標準出力へ書き、走査の結果に混ざるので空にして cd する。
misplaced="$(CDPATH='' cd -- "$root" &&
  find . -type f -name '*.rs' -exec awk -v root="${root%/}" "$test_file_path_awk$misplaced_awk" {} +)"
scan_status=$?

if [ "$scan_status" -ne 0 ]; then
  exit_unavailable "$root の走査に失敗しました(終了コード $scan_status)"
fi

if [ -z "$misplaced" ]; then
  exit 0
fi

printf 'テストが実装と同じファイルにあります(%s の下)。`<名前>.rs` には `#[cfg(test)] mod tests;` だけを置き、テストは `tests.rs` へ移してください:\n' "$root"
printf '%s\n' "$misplaced"
exit 1

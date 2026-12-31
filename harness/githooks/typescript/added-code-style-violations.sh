#!/usr/bin/env bash
#
# TS / JS で、base との差分で足したコード規約の違反が無いかの検査(`rules/naming/naming.md`「条件を組んだ式に名前を付ける」
# 「ファイル名」・`rules/coding/coding.md`「ルール」「関数のシグネチャ」・`rules/testing/testing.md`「テストの書き方: ネスト禁止」)。
#
# 使い方: bash harness/githooks/typescript/added-code-style-violations.sh   (引数は取らない)
# node と `typescript` が要る(7.0 系は API が無いので使えない)。`typescript` は、リポジトリの根、変わったファイルのフォルダの順に、それぞれから node が
# 探すフォルダ(上位の `node_modules` と環境変数 `NODE_PATH` の各項目)を見て、使える最初のものを読む(同じフォルダの load-typescript.cjs)。
# 差分は base と HEAD の共通の祖先(merge-base)から HEAD まで。base の順は同じフォルダの base-comparison.sh が持つ。
#
# 終了コード
# - 0: 足した違反が無い(何も出さない)。base が決まらない、または環境変数 `CI` が空で node か使える `typescript` が無いときも、標準出力に
#   `added-code-style-violations: …飛ばします` の 1 行を出して 0
# - 1: 足した違反がある。見出しの下に `[<規則>] <根からのパス>:<行>: <本文>` を、パスのバイト順、同じファイルの中は行の順に並べ、
#   末尾に、見ないようにする方法の 1 行を出す
# - 2: 検査できない(base-comparison.sh の冒頭が挙げる exit 2 の条件 / 検査の置き場へ移れない / `CI` が空でなく node か使える `typescript` が
#   無い / 検出器が落ちた)。理由を `added-code-style-violations: <理由>` で標準エラーへ出す
# 見るファイルが 1 つも変わっていなければ `typescript` は探さない(node は先に見る)。
#
# 手続きのスクリプトで、関数は道具が無いときに終える補助だけ。ファイル名は手続きの名前にする。
#
# 足したとみなすもの
# - ファイルごとに、merge-base と HEAD の 2 つの内容の違反を数え、HEAD で同じ綴りの違反の数が増えた分を足したとみなす。規則の一覧と
#   突き合わせる綴りは同じフォルダの code-style-violations-of.cjs
# - 見るのは、新しいパスの拡張子が `.ts` `.mts` `.cts` `.tsx` `.js` `.mjs` `.cjs` `.jsx` で、新しい mode が通常ファイル(100644 / 100755)のもの。
#   名前を変えたファイルは、古い内容を古いパスで数えて比べる
#
# 止めすぎる形
# - ファイルをまたいだ移動(分割・統合)と、名前の変更と見なされない移動(類似度が足りない・名前の変更の検出の上限を超えた差分)
# - 既存の違反の綴りの書き換え(条件の一部・関数名・引数の名前など)
# - 種類が変わったファイル(シンボリックリンク・サブモジュール → 通常ファイル)
# - 下の印の無い、生成したコードと、取り込んだ・圧縮したコード
# - 検出器が辿りきれない深い式(数千個の値を `+` で繋いだ式など)を持つファイル。base に既にあっても、そのファイルを変えると exit 2
#
# 見ない形
# - commit していない変更
# - `.gitattributes` で `linguist-generated` か `linguist-vendored` を付けた(`=true` も同じ)ファイル
# - シンボリックリンク・サブモジュール
# - 同じファイルで既存の違反を消して、同じ綴りの違反を別の箇所へ足す変更
#
# base の決め方から来る形(止めすぎる: 積み重ねた PR・古い追跡ブランチ / 見ない: HEAD 以外の ref・origin 以外の remote など)は、
# 同じ base-comparison.sh を使う added-lint-suppressions.sh の冒頭と同じ。
#
# 残る穴
# - 上の 2 つの印は、検査を受ける変更の中でも足せる
# - 印は作業ツリーから読む。手元では commit していない `.gitattributes`・`.git/info/attributes`・`core.attributesFile` の印も効くので、
#   手元で通って CI で落ちることがある
#
# macOS の /bin/bash(3.2)でも走るよう、連想配列・`mapfile` など bash 4 以降の機能は使わない。

set -uo pipefail

check_name=added-code-style-violations
here="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)" || {
  echo "$check_name: 検査の置き場へ移れません" >&2
  exit 2
}
source "$here/base-comparison.sh" || exit 2

# 検査に要る道具が無いときに終える。`CI` が空なら飛ばしたと出して exit 0、空でなければ exit 2。
#
# CI は道具を入れる手順を先に走らせるので、そこで無いのは手順の欠け。飛ばすと、検査しないまま緑になる。
#
# @param $1 道具の名前
exit_missing_tool() {
  [ -z "${CI:-}" ] || exit_unavailable "$1 が無いため検査できません"
  echo "$check_name: $1 が無いため飛ばします"
  exit 0
}

command -v node >/dev/null 2>&1 || exit_missing_tool node

found="$(node "$here/added-code-style-violations.cjs" "$merge_base")"
detector_status=$?
case "$detector_status" in
  0) ;;
  3) exit_missing_tool '使える typescript' ;;
  *) exit_unavailable "検出器が終了コード $detector_status で終わったため検査できません" ;;
esac

[ -n "$found" ] || exit 0
echo '足したコード規約の違反（規範は rules/naming/naming.md・rules/coding/coding.md・rules/testing/testing.md）'
printf '%s\n' "$found"
echo '生成したコード・取り込んだコードは、.gitattributes で linguist-generated か linguist-vendored を付けると見ません'
exit 1

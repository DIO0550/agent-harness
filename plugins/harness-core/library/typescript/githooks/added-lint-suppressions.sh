#!/usr/bin/env bash
#
# TS / JSX で、base との差分で足した lint の抑制のコメントが無いかの検査(`rules/typescript/typescript.md`「書き方」と、
# react を選んでいれば `rules/react/react.md`「effect」も)。
#
# 使い方: bash harness/githooks/typescript/added-lint-suppressions.sh   (引数は取らない)
# base は次の順で決める。差分は base と HEAD の共通の祖先(merge-base)から HEAD まで。
# 1. 環境変数 `PRE_PUSH_BASE` が空でなければそれ(commit として引けなければ検査できない。空文字は無いとみなす)
# 2. `refs/remotes/origin/HEAD`
# 3. `GIT_TERMINAL_PROMPT=0 git ls-remote --symref origin HEAD` が返す origin の既定のブランチの追跡ブランチ
#    (`origin/HEAD` があれば ls-remote は呼ばない)。`origin/HEAD` が無いと push のたびに origin へ繋ぎ、ssh の passphrase や
#    GUI の credential helper がプロンプトを出しうる。`git remote set-head origin --auto` を 1 度打てば ls-remote を通らなくなる
# 4. どれも無い(origin が無い・HEAD に commit が無いを含む)なら、標準出力に
#    `added-lint-suppressions: …飛ばします` の 1 行を出して exit 0
# 足した抑制が無ければ何も出さずに exit 0。
# あれば、見出し `足した lint の抑制` の下に `<根からのパス>:<行>: <行の中身>` を、パスのバイト順、同じファイルの中は行の順に
# 並べて出し、exit 1。行の中身は前後から下の `key` と同じ字を落とす。パスにタブ・改行を含むファイルの順は保証しない。
# 検査できないとき(引数を渡した / git の作業ツリーの外 / `PRE_PUSH_BASE` が commit として引けない / base と HEAD の
# 共通の祖先が見えない(浅い clone ならそう出す)/ 差分か blob を読めない)は、理由を `added-lint-suppressions: <理由>` で
# 標準エラーへ出して exit 2。
#
# 手続きのスクリプトで、関数は検査できなかったときに終える補助と抑制の `key` を数える awk の補助。ファイル名は手続きの名前にする。
#
# 拾う綴り
# - `biome-ignore`(`-all` / `-start` を含み、直後が `-end` のものは除く)・`eslint-disable`・`oxlint-disable`
#   (`-line` / `-next-line` を含む)
# - 大文字と小文字を区別し、行のどこに出ても拾う(文字列・コメントの中も)。1 行に 2 つあれば 2 件
#
# 足したとみなすもの
# - ファイルごとに、merge-base と HEAD の 2 つの blob から抑制の `key` を数え、HEAD で数が増えた分を足したとみなす。
#   HEAD の側で、同じ `key` のうち前から merge-base の側の数だけを在ったものとみなし、残りを出す
# - `key` は、綴りに当たった位置から同じ行の最初の `*/` の手前(無ければ行末)まで。前後から Python の `str.strip()` と
#   同じ字(ASCII の `\t\n\v\f\r` と 0x1C〜0x1F と空白、U+0085・U+00A0・U+1680・U+2000〜U+200A・U+2028・U+2029・U+202F・
#   U+205F・U+3000)を落とす。0x80 以上の字は UTF-8 のバイト列として照らす
# - 見る差分は `git diff --raw -z -M --diff-filter=AMRT <merge-base> HEAD`(パスで絞らない)。新しいパスの拡張子が
#   `.ts` `.tsx` `.mts` `.cts` `.jsx` で、新しい mode が通常ファイル(100644 / 100755)のものだけを読む。
#   名前を変えたファイルは、古い側の blob と比べる
# - `.jsx` は typescript の規範の `paths:` に無いが落とす。Claude Code のフックは選んだスタックに依らず `.jsx` の抑制を
#   止めるので、ここだけが通すと、フックが止めた編集を push 前に通してしまう。`.jsx` の規範は、react を選んでいれば
#   `rules/react/react.md`「effect」にある
#
# 止めすぎる形
# - ファイルをまたいだ抑制の移動(分割・統合)と、名前の変更と見なされない移動(類似度が足りない・名前の変更の検出の上限を
#   超えた差分)
# - 理由(`--` 以降)だけの書き換え
# - 種類が変わったファイル(シンボリックリンク → 通常ファイル)
# - 積み重ねた PR の pre-push(既定のブランチと比べるので、親の PR の分も数える)
# - 追跡ブランチが古い形(`origin/<既定のブランチ>` を fetch せずに、新しい base を別の経路で取り込んだ。共通の祖先が
#   古い commit になり、取り込んだ base 側の抑制も足したものとして数える)
# - react を選んでいない TS のリポジトリの `.jsx`(規範が書き出されていないが落とす)
#
# 見ない形
# - `.js` `.mjs` `.cjs` と、上に無い綴り(`@ts-ignore` / `@ts-expect-error` / `@ts-nocheck`・`tslint:disable`・
#   `deno-lint-ignore`・インラインの設定 `/* eslint x: "off" */`)
# - commit していない変更と、HEAD 以外の ref の push(push する ref は受け取らない)
# - origin 以外の remote
# - シンボリックリンク・サブモジュール
# - 同じファイルで既存の抑制を消して、同じ綴りを別の箇所へ足す変更
# - 複数行のブロックコメントの 2 行目以降
# - 範囲の終わりの印(`eslint-enable` など)を消す・動かす変更
# - `GIT_DIR` を渡してサブディレクトリから呼ぶ形(`git rev-parse --show-toplevel` がサブディレクトリを返す)
#
# macOS の /bin/bash(3.2)でも走るよう、連想配列・`mapfile` など bash 4 以降の機能は使わない。awk は POSIX の範囲で書く。

# awk のプログラムの `$0` は、シェルに展開させない。
# shellcheck disable=SC2016
set -uo pipefail

# 検査できないことを理由とともに標準エラーへ出し、exit 2 で終える。
#
# @param $1 理由
exit_unavailable() {
  printf 'added-lint-suppressions: %s\n' "$1" >&2
  exit 2
}

if [ "$#" -ne 0 ]; then
  exit_unavailable '引数は取りません(使い方: bash harness/githooks/typescript/added-lint-suppressions.sh)'
fi

top="$(git rev-parse --show-toplevel 2>/dev/null)" || exit_unavailable 'git の作業ツリーの外では検査できません'
CDPATH='' cd -- "$top" || exit_unavailable "$top へ移れません"

skip_message='added-lint-suppressions: 比べる base が決まらないため飛ばします'

base="${PRE_PUSH_BASE:-}"
if [ -n "$base" ] && ! git rev-parse --verify -q "$base^{commit}" >/dev/null; then
  exit_unavailable "PRE_PUSH_BASE の $base を commit として引けません"
fi
if ! git rev-parse --verify -q 'HEAD^{commit}' >/dev/null; then
  echo "$skip_message(HEAD に commit がありません)"
  exit 0
fi
if [ -z "$base" ] && git rev-parse --verify -q 'refs/remotes/origin/HEAD^{commit}' >/dev/null; then
  base=refs/remotes/origin/HEAD
fi
if [ -z "$base" ]; then
  default_ref="$(GIT_TERMINAL_PROMPT=0 git ls-remote --symref origin HEAD 2>/dev/null </dev/null |
    awk '$1 == "ref:" && $3 == "HEAD" { print $2; exit }')"
  tracking="refs/remotes/origin/${default_ref#refs/heads/}"
  has_tracking=no
  [ -n "$default_ref" ] && git rev-parse --verify -q "$tracking^{commit}" >/dev/null && has_tracking=yes
  if [ "$has_tracking" = no ]; then
    echo "$skip_message(PRE_PUSH_BASE が無く、origin の既定のブランチの追跡ブランチも見つかりません)"
    exit 0
  fi
  base="$tracking"
fi

if ! merge_base="$(git merge-base "$base" HEAD 2>/dev/null)"; then
  if [ "$(git rev-parse --is-shallow-repository 2>/dev/null)" = true ]; then
    exit_unavailable "$base と HEAD の共通の祖先が見えません(浅い clone です。履歴を深く取ってから走らせてください)"
  fi
  exit_unavailable "$base と HEAD の共通の祖先が見えません"
fi

# Python の `str.strip()` が落とす 1 文字(拡張正規表現)。ASCII の字はブラケットに入れ、ASCII 以外の字は UTF-8 のバイト列を
# `|` で並べる(ブラケットの中にマルチバイトの途中のバイトの範囲を書かない)。
# awk を `LC_ALL=C` で走らせ、ASCII 以外の字をバイト列で照らす(UTF-8 のロケールでは、gawk と BWK awk でバイト列の式が当たらない。rust の検査も生のバイトを照らしている)。
ascii_space_pattern=$'[\t\n\v\f\r\034-\037 ]'
unicode_space_pattern=$'\302\205|\302\240|\341\232\200|\342\200\200|\342\200\201|\342\200\202|\342\200\203|\342\200\204|\342\200\205|\342\200\206|\342\200\207|\342\200\210|\342\200\211|\342\200\212|\342\200\250|\342\200\251|\342\200\257|\342\201\237|\343\200\200'
export STRIP_PATTERN="$ascii_space_pattern|$unicode_space_pattern"

# 1 つのファイルについて、merge-base の側(`phase=before` の後のオペランド)の抑制の `key` を数え、HEAD の側
# (`phase=after` の後)で数を超えた分を `<パス>\t<行>\t<行の中身>` で出す awk。パスと落とす字の式は環境変数
# `ADDED_PATH` / `STRIP_PATTERN` で受け取る(`-v` で渡すと awk がエスケープを読み替える)。
added_suppressions_program='
function stripped(text) {
  sub("^(" ENVIRON["STRIP_PATTERN"] ")+", "", text)
  sub("(" ENVIRON["STRIP_PATTERN"] ")+$", "", text)
  return text
}
{
  rest = $0
  while (match(rest, /biome-ignore|eslint-disable|oxlint-disable/)) {
    word = substr(rest, RSTART, RLENGTH)
    from_word = substr(rest, RSTART)
    rest = substr(rest, RSTART + RLENGTH)
    if (word == "biome-ignore" && substr(rest, 1, 4) == "-end") continue
    end = index(from_word, "*/")
    key = stripped(end > 0 ? substr(from_word, 1, end - 1) : from_word)
    if (phase == "before") { seen[key]++; continue }
    if (seen[key] > 0) { seen[key]--; continue }
    printf "%s\t%d\t%s\n", ENVIRON["ADDED_PATH"], FNR, stripped($0)
  }
}'

diff_list="$(mktemp)" || exit_unavailable '差分の一覧を置く一時ファイルを作れません'
before_blob="$(mktemp)" || { rm -f -- "$diff_list"; exit_unavailable 'blob を置く一時ファイルを作れません'; }
after_blob="$(mktemp)" || { rm -f -- "$diff_list" "$before_blob"; exit_unavailable 'blob を置く一時ファイルを作れません'; }
found="$(mktemp)" || { rm -f -- "$diff_list" "$before_blob" "$after_blob"; exit_unavailable '拾った行を置く一時ファイルを作れません'; }
trap 'rm -f -- "$diff_list" "$before_blob" "$after_blob" "$found"' EXIT

git diff --raw -z -M --no-abbrev --no-color --no-ext-diff --no-textconv --diff-filter=AMRT "$merge_base" HEAD >"$diff_list"
diff_status=$?
[ "$diff_status" -eq 0 ] || exit_unavailable "$merge_base から HEAD までの差分を読めません(終了コード $diff_status)"

while IFS= read -r -d '' meta; do
  read -r old_mode new_mode old_sha new_sha status <<<"${meta#:}"
  IFS= read -r -d '' path || exit_unavailable '差分の一覧の形が読めません'
  case "$status" in
    R*) IFS= read -r -d '' path || exit_unavailable '差分の一覧の形が読めません' ;;
  esac
  case "$path" in
    *.ts | *.tsx | *.mts | *.cts | *.jsx) ;;
    *) continue ;;
  esac
  case "$new_mode" in
    100644 | 100755) ;;
    *) continue ;;
  esac

  : >"$before_blob"
  case "$old_mode" in
    100644 | 100755)
      git cat-file blob "$old_sha" >"$before_blob" || exit_unavailable "$path の merge-base の側の blob($old_sha)を読めません"
      ;;
  esac
  git cat-file blob "$new_sha" >"$after_blob" || exit_unavailable "$path の HEAD の側の blob($new_sha)を読めません"
  ADDED_PATH="$path" LC_ALL=C awk "$added_suppressions_program" phase=before "$before_blob" phase=after "$after_blob" >>"$found" ||
    exit_unavailable "$path の抑制を数えられません"
done <"$diff_list"

[ -s "$found" ] || exit 0

echo "足した lint の抑制"
LC_ALL=C sort -t "$(printf '\t')" -k1,1 -k2,2n "$found" | LC_ALL=C awk '{
  path_end = index($0, "\t")
  rest = substr($0, path_end + 1)
  line_end = index(rest, "\t")
  printf "%s:%s: %s\n", substr($0, 1, path_end - 1), substr(rest, 1, line_end - 1), substr(rest, line_end + 1)
}'
exit 1

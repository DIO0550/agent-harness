#!/usr/bin/env bash
#
# Rust に、lint の水準を deny / forbid 以外(allow / expect / warn)にする属性が無いかの検査(`rules/rust/rust.md`「禁止事項」)。
#
# 使い方: bash harness/githooks/rust/lint-level-attributes.sh   (引数は取らない)
# リポジトリの根の git が追跡する `.rs` を読む。違反が無ければ何も出さずに exit 0。
# 違反があれば、見出しの下に `<ファイル>:<行>: <行の中身>` を、<ファイル> のバイト順、同じファイルの中は行の順に並べて出し、
# exit 1。<ファイル> は根からのパス。
# 検査できないとき(引数を渡した / git の作業ツリーの外 / 追跡するファイルを並べられない / 走査に失敗した)は、理由を `lint-level-attributes: <理由>` で
# 標準エラーへ出して exit 2。
#
# 手続きのスクリプトで、関数は検査できなかったときに終える補助。ファイル名は手続きの名前にする。
#
# 拾う行
# - 作業ツリーに通常ファイルとしてある追跡した `.rs`(`tests/` の下のフィクスチャも含む)で、語 `allow` / `expect` / `warn` の後に、
#   空白を挟んでよいとして `(`・`//`・`/*`・行末のどれかが続く行。外側の `#[..]`・内側の `#![..]`・
#   `cfg_attr` の中・生の識別子(`r#allow`)を区別せずに拾う
# - 語と後ろのあいだの空白は、rustc が空白とみなす字(下の `rustc_whitespace_pattern`)で数える
# - 語の直前が `.` / `:` / ASCII の識別子の文字(英数字と `_`)なら拾わない(`.expect(`・`Result::expect(`・`my_allow(`)
# - doc・`//` のコメント・文字列の中も読み分けずに拾う
#
# 落とす側へ倒した代償と、避け方
# - `allow` / `expect` / `warn` という名前の関数の定義と、修飾しない呼び出し → 名前を変える。
#   語は大文字と小文字を区別するので、enum のバリアント `Warn` は拾わない
# - ASCII 以外の文字で終わる識別子に続く語(`再試行allow(`)と、修飾した生の識別子(`.r#expect(`) → 名前を変える。
#   語を ASCII 以外の文字の直後に置かない・`r#` を使わない
# - 語で終わる行 → 言い換える
# - 語の後に `(` が続く英文の doc → 言い換える
# - 上の 2 つで、語がそのリポジトリの語彙なら、言い換えずに語をバッククォートで囲むか、語の後ろに句読点を続ける
# - doc・`//`・文字列の中の属性の例 → 解析用の Rust のサンプルには lint の属性の語を含めない。含めるなら
#   `.rs` 以外の拡張子(`<名前>.rs.txt`)のファイルに置き、`include_str!` で読む。拡張子で文法を選ぶ処理へ渡す
#   サンプルは `.rs` のままにするしかないので、語を含めない
# - `tests/` の下のフィクスチャの `.rs` も照らす(pre-push-checks.sh が `tests` の段の下の Cargo.toml を照らさないのとは別)
#   → 属性の語を含むサンプルは、上の項目どおり `.rs` 以外の拡張子に置く。`.rs` のままにするしかないなら、pre-push の
#   rust の検査の 2 行を外す(残りの rust の検査ごと外れる)
# - コミットした vendor の crate も照らす
#
# 見ない形
# - 属性の名前をマクロの変数で渡す形(`#[$l(dead_code)]` の `$l` に `allow` を渡す)
# - `.rs` 以外のファイル
# - シンボリックリンク(辿れるものも)と、追跡しているが作業ツリーに通常ファイルとして無いもの(消したもの・
#   sparse-checkout で外れたもの)
# - 追跡していない `.rs`(生成物を拾わないため)。test-placement.sh は <根> の下を追跡を問わず読む
# - `GIT_DIR` を渡してサブディレクトリから呼ぶ形(`git rev-parse --show-toplevel` がサブディレクトリを返す)
# - 属性以外で lint の水準を変える経路(`Cargo.toml` の `[lints]`・`[workspace.lints]`、コマンドラインの `-A` など)
#
# macOS の /bin/bash(3.2)でも走るよう、連想配列・`mapfile` など bash 4 以降の機能は使わない。

# awk のプログラムの `$0` は、シェルに展開させない。
# shellcheck disable=SC2016
set -uo pipefail

# 検査できなかった理由を標準エラーへ出し、exit 2 で終える。
#
# @param $1 理由
exit_unavailable() {
  printf 'lint-level-attributes: %s\n' "$1" >&2
  exit 2
}

if [ "$#" -ne 0 ]; then
  exit_unavailable '引数は取りません(使い方: bash harness/githooks/rust/lint-level-attributes.sh)'
fi

top="$(git rev-parse --show-toplevel 2>/dev/null)" || exit_unavailable 'git の作業ツリーの外では検査できません'
CDPATH='' cd -- "$top" || exit_unavailable "$top へ移れません"

# rustc が空白とみなす 1 文字(拡張正規表現)。ASCII の空白(`[[:space:]]`)か、rustc が空白とみなす ASCII 以外の文字
# (U+0085・U+200E・U+200F・U+2028・U+2029)の UTF-8 のバイト列。
# awk を `LC_ALL=C` で走らせ、これらをバイト列で照らす(UTF-8 のロケールでは、gawk と BWK awk でバイト列の式が当たらない)。
rustc_whitespace_pattern='[[:space:]]|'$'\302\205|\342\200[\216\217\250\251]'
# 語の直前。行頭か、`.` / `:` / ASCII の識別子の文字以外の 1 文字。
preceding_pattern='(^|[^.:[:alnum:]_])'
# lint の水準のうち、deny / forbid 以外の語。
level_word_pattern='(allow|expect|warn)'
# 語の後ろ。`(`・`//`・`/*`・行末のどれか。
terminator_pattern='(\(|/[*/]|$)'
# 拾う行。語と後ろのあいだには、rustc の空白をいくつ挟んでもよい。
lint_level_pattern="${preceding_pattern}${level_word_pattern}(${rustc_whitespace_pattern})*${terminator_pattern}"

# 拾った行を `<パス>:<行>: <行の中身>` で出す awk。式は環境変数 `LINT_LEVEL_PATTERN` で受け取る
# (`-v` で渡すと awk がエスケープを読み替える)。
found_awk='
$0 ~ ENVIRON["LINT_LEVEL_PATTERN"] {
  print FILENAME ":" FNR ": " $0
}
'

# 追跡する `.rs` と、そのうち作業ツリーに通常ファイルとしてあるものを、NUL 区切りで一時ファイルへ並べる
# (bash の変数は NUL を持てない)。
tracked_files="$(mktemp)" || exit_unavailable '追跡するファイルの一覧を置く一時ファイルを作れません'
regular_files="$(mktemp)" || {
  rm -f -- "$tracked_files"
  exit_unavailable '追跡するファイルの一覧を置く一時ファイルを作れません'
}
trap 'rm -f -- "$tracked_files" "$regular_files"' EXIT

git ls-files -z -- '*.rs' >"$tracked_files"
ls_files_status=$?
if [ "$ls_files_status" -ne 0 ]; then
  exit_unavailable "git ls-files で追跡するファイルを並べられません(終了コード $ls_files_status)"
fi

regular_count=0
while IFS= read -r -d '' path; do
  [ -f "$path" ] || continue
  [ -L "$path" ] && continue
  printf '%s\0' "$path" >>"$regular_files"
  regular_count=$((regular_count + 1))
done <"$tracked_files"

# 一覧を awk の引数で直に渡す形にすると、0 件のとき awk が呼び出し元から受け継いだ標準入力を読む。
# その書き換えでも崩れないよう、件数で先に抜ける。
if [ "$regular_count" -eq 0 ]; then
  exit 0
fi

found="$(LINT_LEVEL_PATTERN="$lint_level_pattern" LC_ALL=C xargs -0 awk "$found_awk" <"$regular_files")"
scan_status=$?
if [ "$scan_status" -ne 0 ]; then
  exit_unavailable "$top の走査に失敗しました(終了コード $scan_status)"
fi

if [ -z "$found" ]; then
  exit 0
fi

printf 'deny / forbid 以外の lint の水準(allow / expect / warn)を付けた属性があります:\n'
# `-s` は、`:` を含むパスで行の欄が数に読めなくても、awk が出した行の順(ファイルの中の行の順)を保つため。
printf '%s\n' "$found" | LC_ALL=C sort -s -t: -k1,1 -k2,2n
exit 1

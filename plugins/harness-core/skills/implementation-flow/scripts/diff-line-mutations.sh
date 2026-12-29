#!/usr/bin/env bash
#
# 差分の起点から HEAD までの `.rs` の変異を cargo-mutants で走らせ、結果と生き残りを書く。test-reviewer の「差分の行の変異の観点」が呼ぶ。
#
# 使い方: bash diff-line-mutations.sh <差分の起点>   # 対象リポジトリの中で
#
# 標準出力(走らせた所までを 1 行に 1 つ):
#   出力先: <パス>                       変異の一覧と cargo mutants の出力を置く一時フォルダ
#   差分: <N> バイト / .rs: <M> 件
#   版: <cargo mutants --version の出力>
#   変異: <N> 件(一覧は <出力先>/list.txt)
#   cargo mutants の終了コード: <N>
#   生き残り: <N> 件 / タイムアウト: <M> 件
#   MISSED <ファイル>:<行>:<列>: <変異の文>   生き残った変異 1 件につき 1 行
#   結果: <語>(<理由>)                  最後に出す。理由の無い語もある。語と次にすることは harness-core の agents/test-reviewer.md の結果の表が持つ
#                                       理由に写した出力(`cargo mutants --version` の出力・`tail -n 3` のログ)が改行を含めば、2 行目からはこの行の後ろに続く
#
# @returns 常に 0(結果は `結果:` の行で返す)

base="${1:-}"

# `結果:` の行を書いて 0 で終わる。
#
# @param $1 結果の語と、あれば括弧で包んだ理由
finish() {
  printf '結果: %s\n' "$1"
  exit 0
}

[ -n "$base" ] || finish '走らせられなかった(起点を受け取っていない)'
top="$(git rev-parse --show-toplevel)" || finish '走らせられなかった(リポジトリのルートが引けない)'
cd "$top" || finish '走らせられなかった(リポジトリのルートが引けない)'
out="$(mktemp -d)" || finish '走らせられなかった(mktemp が失敗した)'
printf '出力先: %s\n' "$out"

git diff --no-color --no-ext-diff "$base" HEAD > "$out/in.diff" || finish "走らせられなかった(git diff $base HEAD が失敗した)"
diff_bytes="$(wc -c < "$out/in.diff" | tr -d ' ')"
rs_files="$(git diff --name-only "$base" HEAD -- '*.rs' | wc -l | tr -d ' ')"
printf '差分: %s バイト / .rs: %s 件\n' "$diff_bytes" "$rs_files"
[ "$diff_bytes" -gt 0 ] || finish '走らせられなかった(差分が空。起点を確かめる)'
[ "$rs_files" -gt 0 ] || finish '対象外(差分に .rs が無い)'
[ -f Cargo.toml ] || finish '対象外(ルートに Cargo.toml が無い)'

version="$(cargo mutants --version 2>&1)" || finish "走らせられなかった(cargo-mutants が入っていない: $version)"
printf '版: %s\n' "$version"

list_status=0
cargo mutants --list --in-diff "$out/in.diff" > "$out/list.txt" 2> "$out/list.err" || list_status=$?
[ "$list_status" -eq 0 ] || finish "走らせられなかった(--list の終了コード $list_status: $(tail -n 3 "$out/list.err"))"
listed="$(wc -l < "$out/list.txt" | tr -d ' ')"
printf '変異: %s 件(一覧は %s/list.txt)\n' "$listed" "$out"
[ "$listed" -gt 0 ] || finish '変異 0 件'

status=0
# `--in-place` は付けない。付けると変異をコピーではなく作業ツリーに入れる。
CARGO_TARGET_DIR="$out/target" cargo mutants --in-diff "$out/in.diff" -o "$out" > "$out/run.log" 2>&1 || status=$?
printf 'cargo mutants の終了コード: %s\n' "$status"

[ -f "$out/mutants.out/missed.txt" ] || finish "走らせられなかった(終了コード $status。mutants.out が無い: $(tail -n 3 "$out/run.log"))"
timeouts=0
[ ! -f "$out/mutants.out/timeout.txt" ] || timeouts="$(wc -l < "$out/mutants.out/timeout.txt" | tr -d ' ')"
printf '生き残り: %s 件 / タイムアウト: %s 件\n' "$(wc -l < "$out/mutants.out/missed.txt" | tr -d ' ')" "$timeouts"
sed 's/^/MISSED /' "$out/mutants.out/missed.txt"
case "$status" in
  0|2|3) finish '走らせた' ;;
  *) finish "走らせられなかった(終了コード $status: $(tail -n 3 "$out/run.log"))" ;;
esac

#!/usr/bin/env bash
#
# workspace のメンバーの crate が、根の `[workspace.lints]` を `[lints]` の下の `workspace = true` で受けているかの検査
# (`rules/rust/rust.md`「unwrap / expect」)。
#
# 使い方: bash harness/githooks/rust/lints-inheritance.sh [<workspace の根>]   (<workspace の根> の既定は .)
# 受けていない crate が無ければ何も出さずに exit 0。
# あれば、見出しの下に受けていない crate の package の名前を 1 行ずつ出して exit 1。
# 検査できなかったとき(根を 2 つ以上渡した / jq が無い / cargo metadata からメンバーを読めない / メンバーの Cargo.toml を読めない /
# メンバーの Cargo.toml に 3 重引用符がある)は、理由を `lints-inheritance: <理由>` で標準エラーへ出して exit 2。
#
# 手続きのスクリプトで、関数は cargo metadata の読み取りと Cargo.toml の 1 本の読み分けの補助。ファイル名は手続きの名前にする。
#
# メンバーは `<workspace の根>/Cargo.toml` を渡した `cargo metadata --no-deps` で数え(members の glob の外のメンバーも
# 照らす)、各メンバーの Cargo.toml を 1 行ずつ読む。<workspace の根> は workspace の根であることを呼ぶ側が決める
# (workspace でない単独の crate を渡すと、その crate を「受けていない」と読む)。
#
# 「受けている」と読む書き方は 1 つだけ。見出しの行 `[lints]` の後、次の見出しの行(行頭の空白の後が `[` の行)までに
# `workspace = true` の行があること。見出しの行は行頭・括弧の内側・`]` の後に、`workspace = true` の行は行頭・
# `=` の前後・行末に空白かタブがあってよく、どちらの行も行末に `#` からのコメントがあってよい。
#
# それ以外の書き方は、cargo が受けても「受けていない」と読んで落とす(読み方の漏れを落とす側に倒す)。
# - 点つきキー(`lints.workspace = true`)・インラインの表(`lints = { workspace = true }`)
# - 引用符つきの見出し(`["lints"]`)・引用符つきのキー(`"workspace" = true`)
# - 改行が CRLF の行
#
# 3 重引用符の文字列は複数の行にまたがり、中の行を見出しやキーと区別して読めないので、受けているとも
# 受けていないとも言わない(検査できないとする)。
# メンバーの Cargo.toml のパスにタブ・改行・`\` があれば、jq の `@tsv` がエスケープした綴り(`\t` / `\n` / `\\`)の
# まま読むので、Cargo.toml を読めないとして exit 2 になる。
# 複数行のインラインの表の中の `workspace = true` は「受けている」と読んでしまうが、cargo が
# `invalid type: boolean` で落とすので、cargo metadata が落ちたとして exit 2 になる。
#
# macOS の /bin/bash(3.2)でも走るよう、連想配列・`mapfile` など bash 4 以降の機能は使わない。

set -uo pipefail

if [ "$#" -gt 1 ]; then
  printf 'lints-inheritance: 根は 1 つまでです(使い方: bash harness/githooks/rust/lints-inheritance.sh [<workspace の根>]、受け取った根の数: %s)\n' "$#" >&2
  exit 2
fi

root="${1:-.}"

heading='[lints] の下に workspace = true と書いていない crate があります(読む書き方は harness/githooks/rust/lints-inheritance.sh の冒頭)'

# 空白とタブ。`[[:space:]]` は CR にも当たり CRLF の行を通すので使わない。
blank=$'[ \t]*'
# 行末のコメント。CR を含む行には当たらない。
comment=$'(#[^\r]*)?'
section_pattern="^${blank}\\["
lints_section_pattern="^${blank}\\[${blank}lints${blank}\\]${blank}${comment}\$"
inheriting_line_pattern="^${blank}workspace${blank}=${blank}true${blank}${comment}\$"
triple_quoted_pattern="(\"\"\"|''')"

# `<workspace の根>/Cargo.toml` を渡した `cargo metadata --no-deps` の出力を、標準出力へ出す。
# cargo の標準エラーは、cargo が落ちたときだけ出す。
#
# @returns 出せたら 0。jq が無い / cargo の標準エラーを受ける一時ファイルを作れない / cargo metadata が落ちたときは、
#          理由を標準エラーへ出し、標準出力へは何も出さずに 2
cargo_metadata() {
  local cargo_errors metadata cargo_status
  if ! command -v jq >/dev/null 2>&1; then
    echo "lints-inheritance: jq が無いので検査できません" >&2
    return 2
  fi

  cargo_errors="$(mktemp)" || {
    echo "lints-inheritance: cargo の標準エラーを受ける一時ファイルを作れません" >&2
    return 2
  }

  metadata="$(cargo metadata --no-deps --format-version 1 --locked --offline \
    --manifest-path "$root/Cargo.toml" 2>"$cargo_errors")"
  cargo_status=$?
  if [ "$cargo_status" -ne 0 ]; then
    printf 'lints-inheritance: %s/Cargo.toml の cargo metadata が落ちました(終了コード %s)\n' "$root" "$cargo_status" >&2
    cat "$cargo_errors" >&2
    rm -f "$cargo_errors"
    return 2
  fi

  rm -f "$cargo_errors"
  printf '%s\n' "$metadata"
}

# 標準入力の cargo metadata の出力から、workspace のメンバーごとに、`@tsv` でエスケープした
# `<package の名前><TAB><Cargo.toml のパス>` の行を出す。
#
# @returns 出せたら 0。jq が出力を読めない / メンバーが 0 件のときは、理由を標準エラーへ出して 2
workspace_member_lines() {
  local lines jq_status
  lines="$(jq -r '
    .workspace_members as $ids
    | .packages[] | select(.id as $id | any($ids[]; . == $id))
    | [.name, .manifest_path] | @tsv
  ')"
  jq_status=$?
  if [ "$jq_status" -ne 0 ]; then
    printf 'lints-inheritance: jq が %s/Cargo.toml の cargo metadata の出力を読めません(終了コード %s)\n' "$root" "$jq_status" >&2
    return 2
  fi

  if [ -z "$lines" ]; then
    printf 'lints-inheritance: %s/Cargo.toml の workspace にメンバーが 1 つもありません\n' "$root" >&2
    return 2
  fi

  printf '%s\n' "$lines"
}

# Cargo.toml が `[lints]` の下の `workspace = true` で受けているかを、`inherits`(受けている)/ `missing`(受けていない)/
# `triple_quoted`(3 重引用符があり読めない)で出す。
#
# @param $1 Cargo.toml のパス
inheritance_of() {
  local line section=other inherited=no
  while IFS= read -r line || [ -n "$line" ]; do
    if [[ "$line" =~ $triple_quoted_pattern ]]; then
      echo triple_quoted
      return 0
    fi
    if [[ "$line" =~ $lints_section_pattern ]]; then
      section=lints
      continue
    fi
    if [[ "$line" =~ $section_pattern ]]; then
      section=other
      continue
    fi
    [ "$section" = lints ] || continue
    [[ "$line" =~ $inheriting_line_pattern ]] && inherited=yes
  done <"$1"

  if [ "$inherited" = yes ]; then
    echo inherits
    return 0
  fi
  echo missing
}

metadata="$(cargo_metadata)" || exit 2
member_lines="$(workspace_member_lines <<<"$metadata")" || exit 2

missing=()
while IFS=$'\t' read -r name manifest; do
  manifest_readable=no
  [ -f "$manifest" ] && [ -r "$manifest" ] && manifest_readable=yes
  if [ "$manifest_readable" = no ]; then
    printf 'lints-inheritance: %s の Cargo.toml(%s)を読めません\n' "$name" "$manifest" >&2
    exit 2
  fi

  # 知らない答えは「受けていない」へ倒す。
  case "$(inheritance_of "$manifest")" in
    inherits) continue ;;
    triple_quoted)
      printf 'lints-inheritance: %s の Cargo.toml(%s)に 3 重引用符の文字列があり、行で読めません\n' "$name" "$manifest" >&2
      exit 2
      ;;
  esac
  missing+=("$name")
done <<<"$member_lines"

if [ "${#missing[@]}" -eq 0 ]; then
  exit 0
fi

echo "$heading"
printf '%s\n' "${missing[@]}"
exit 1

#!/usr/bin/env bash
#
# rust の push 前の検査の入口。生成した pre-push と `.github/workflows/stack-githooks.yml` が
# `bash harness/githooks/rust/pre-push-checks.sh </dev/null` で 1 回ずつ呼ぶ。
#
# 使い方: bash harness/githooks/rust/pre-push-checks.sh
# リポジトリの根の追跡する Cargo.toml から crate を並べ、test-placement.sh・lint-level-attributes.sh・lints-inheritance.sh を
# 呼ぶ。どれかが 0 以外で終わっても残りを走らせ、1 つでも 0 以外なら exit 1。どれも通れば exit 0。
# 検査できないとき(検査の置き場へ移れない / git の作業ツリーの外 / 根へ移れない / 追跡する Cargo.toml を並べられない)は、
# 理由を `pre-push: <理由>` で標準エラーへ出し、検査を呼ばずに exit 2。
# cargo か jq が無いときの lints-inheritance.sh の扱いは下の一覧の 2 つ目。
#
# 手続きのスクリプトで、関数は検査を 1 つ呼ぶ補助と Cargo.toml の読み分けの補助。ファイル名は手続きの名前にする。
#
# 照らす Cargo.toml は、`git ls-files` が出すもののうち、作業ツリーに通常ファイルとしてあり、パスに `tests` という段を
# 持たないもの。そのうち
# - `<ディレクトリ>/src` がディレクトリなら、test-placement.sh を `<ディレクトリ>/src` で呼ぶ
# - workspace の根と読めば、lints-inheritance.sh を `<ディレクトリ>` で呼ぶ(cargo と jq が両方あるときだけ。無ければその根について
#   飛ばしたことを出す)。workspace の根と読むのは、`[workspace]` か `[workspace.` で始まる見出しを持つものと、
#   最初の見出しより前に `workspace =` / `workspace.` のキーを持つもの
# lint-level-attributes.sh は Cargo.toml に依らず、引数なしで 1 回呼ぶ(リポジトリの根の追跡する `.rs` を読む)。
#
# 見ない形
# - パスに `tests` という段を持つ Cargo.toml(`tests/fixtures/<x>/` のような、統合テストの下に置いたフィクスチャの crate は
#   このリポジトリのビルドに入らない)。`tests/` という名前のディレクトリに置いたメンバーの crate も test-placement.sh で
#   照らさない(そのメンバーの lints の継承は根の lints-inheritance.sh が照らす。その下の `.rs` の属性は
#   lint-level-attributes.sh が読む)
# - シンボリックリンクの Cargo.toml(辿れるものも)と、追跡しているが作業ツリーに通常ファイルとして無いもの
# - 追跡していない Cargo.toml
# - 上の 3 形で書かない workspace(引用符で囲んだ `["workspace"]`・複数行に割った見出しなど)。lints-inheritance.sh を
#   呼ばない側へ倒れる
# - `GIT_DIR` を渡してサブディレクトリから呼ぶ形(`git rev-parse --show-toplevel` がサブディレクトリを返す)
#
# macOS の /bin/bash(3.2)でも走るよう、連想配列・`mapfile` など bash 4 以降の機能は使わない。

set -uo pipefail

here="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)" || {
  echo "pre-push: rust の検査の置き場へ移れません" >&2
  exit 2
}
top="$(git rev-parse --show-toplevel)" || {
  echo "pre-push: git の作業ツリーの外では rust の検査ができません" >&2
  exit 2
}
CDPATH='' cd -- "$top" || {
  echo "pre-push: $top へ移れないため、rust の検査ができません" >&2
  exit 2
}

failed=0

# 隣の検査を 1 つ呼び、見出しを出す。0 以外で終われば `failed` を立てる。
#
# @param $1 検査の名前(隣の `<名前>.sh`)
# @param $2 以降 検査へ渡す引数
run_rust_check() {
  local name="$1"
  shift
  echo "pre-push: rust の $name${*:+ $*}"
  bash "$here/$name.sh" "$@" </dev/null || failed=1
}

# Cargo.toml が workspace の根か。`[workspace]` か `[workspace.` で始まる見出しと、最初の見出しより前の
# `workspace =` / `workspace.` のキーを見る。
#
# @param $1 Cargo.toml のパス
is_workspace_root() {
  awk '
    /^[ \t]*\[[ \t]*workspace[ \t]*[].]/ { found = 1; exit }
    /^[ \t]*\[/ { headed = 1; next }
    !headed && /^[ \t]*workspace[ \t]*[=.]/ { found = 1; exit }
    END { exit !found }
  ' "$1"
}

has_lints_tools=no
command -v cargo >/dev/null 2>&1 && command -v jq >/dev/null 2>&1 && has_lints_tools=yes

# 追跡する Cargo.toml を NUL 区切りで一時ファイルへ並べる(bash の変数は NUL を持てない)。
manifests="$(mktemp)" || {
  echo "pre-push: 追跡する Cargo.toml の一覧を置く一時ファイルを作れません" >&2
  exit 2
}
trap 'rm -f -- "$manifests"' EXIT

git ls-files -z -- Cargo.toml '*/Cargo.toml' >"$manifests"
ls_files_status=$?
if [ "$ls_files_status" -ne 0 ]; then
  echo "pre-push: git ls-files で追跡する Cargo.toml を並べられないため、rust の検査ができません(終了コード $ls_files_status)" >&2
  exit 2
fi

while IFS= read -r -d '' manifest; do
  [ -f "$manifest" ] || continue
  [ -L "$manifest" ] && continue
  case "/$manifest" in
    */tests/*) continue ;;
  esac

  crate_dir="$(dirname -- "$manifest")"
  src_dir="src"
  [ "$crate_dir" = . ] || src_dir="$crate_dir/src"
  [ -d "$src_dir" ] && run_rust_check test-placement "$src_dir"

  is_workspace_root "$manifest" || continue
  if [ "$has_lints_tools" = no ]; then
    echo "pre-push: cargo か jq が無いため、workspace の lints の継承の検査を飛ばします($crate_dir)"
    continue
  fi
  run_rust_check lints-inheritance "$crate_dir"
done <"$manifests"

run_rust_check lint-level-attributes

exit "$failed"

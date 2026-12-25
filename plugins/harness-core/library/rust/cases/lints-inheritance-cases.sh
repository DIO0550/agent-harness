#!/usr/bin/env bash
#
# workspace の lints の継承の検査(`library/rust/githooks/lints-inheritance.sh`)の判定表。移植元は lints-inheritance-cases.sh(0f37039)。
# ケース名の頭の ID は移植元のもの。E9 は足した。
# E10・E11 も足した。
#
# ケースごとに使い捨ての workspace を組み直し(根は `$work/ws`)、根を引数に渡して、本物の cargo と jq で検査を走らせる。
# P1〜P5・D1〜D17・E1・E2・E5〜E7 は基準の workspace(中身は `place_inheriting_workspace`)に手を入れて組む。多くは presentation の
# Cargo.toml を `replace_presentation` で置き直す。判定の綴りは `check-verdict.sh` の `check_verdict`。
# cargo か jq が無ければ、表全体を走らせずに `report_unrunnable` で報告する。
#
# 使い方: bash plugins/harness-core/library/rust/cases/lints-inheritance-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら検査の判定が変わっている。
# bash -c へ渡す本文の `$1` などは、その先のシェルで展開させる。
# shellcheck disable=SC2016
set -uo pipefail

cases_dir="$(cd "$(dirname "$0")" && pwd)"
source "$cases_dir/../../../hooks/lib/case-table.sh" || exit 1
source "$cases_dir/check-verdict.sh" || exit 1
script="$cases_dir/../githooks/lints-inheritance.sh"

for tool in cargo jq; do
  command -v "$tool" >/dev/null 2>&1 && continue
  report_unrunnable 走る "$tool が無い" "lints-inheritance-cases.sh の表全体"
  exit "$cases_failed"
done

work="$(mktemp -d)" || exit 1
trap 'rm -rf -- "${work:?}"' EXIT

# 走らせる人の ~/.cargo の設定とレジストリから切り離す。CI は CARGO_TERM_COLOR=always を渡し、色が付くと cargo の標準エラーの行が
# `error:` で始まらず、照合が外れる。
export CARGO_HOME="$work/cargo-home"
export CARGO_TERM_COLOR=never

workspace="$work/ws"
presentation="$workspace/crates/presentation"
heading='^\[lints\] の下に workspace = true と書いていない crate があります'

# workspace のメンバーの crate(空の `src/lib.rs` と、`[package]` と空の `[dependencies]` の Cargo.toml)を置く。
#
# @param $1 crate のディレクトリ
# @param $2 パッケージ名
place_member() {
  mkdir -p "$1/src" || return 1
  : >"$1/src/lib.rs"
  printf '[package]\nname = "%s"\nversion = "0.1.0"\nedition = "2024"\n\n[dependencies]\n' "$2" >"$1/Cargo.toml"
}

# `[lints]` の下に `workspace = true` を持つメンバーの crate を置く。
#
# @param $1 crate のディレクトリ
# @param $2 パッケージ名
place_inheriting_member() {
  place_member "$1" "$2" || return 1
  printf '\n[lints]\nworkspace = true\n' >>"$1/Cargo.toml"
}

# 前のケースの workspace を消し、基準の workspace を置く。根は `members = ["crates/*"]` と `[workspace.lints.clippy]` を
# 持ち、メンバーの domain / infrastructure / presentation / cli はすべて `[lints]` の下に `workspace = true` を持つ。
place_inheriting_workspace() {
  local crate
  rm -rf "$workspace" || return 1
  mkdir -p "$workspace/crates" || return 1
  printf '[workspace]\nmembers = ["crates/*"]\nresolver = "3"\n\n[workspace.lints.clippy]\nunwrap_used = "deny"\n' \
    >"$workspace/Cargo.toml"
  for crate in domain infrastructure presentation cli; do
    place_inheriting_member "$workspace/crates/$crate" "$crate" || return 1
  done
}

# presentation を `[lints]` を持たない crate に置き直し、Cargo.toml の末尾に行を足す。足した行は `[dependencies]` の後に入る。
#
# @param $1 以降 足す行(省くと何も足さない)
replace_presentation() {
  place_member "$presentation" presentation || return 1
  [ "$#" -eq 0 ] && return 0
  printf '%s\n' "$@" >>"$presentation/Cargo.toml"
}

# 根を引数に渡して検査を当て、判定を書く。
#
# @param $1 期待(deny なら違反の行、unavailable なら理由の式。1 行 1 件)
verdict_of_workspace() {
  check_verdict "$heading" "$1" bash "$script" "$workspace"
}

cases_before=$cases_reported

place_inheriting_workspace || exit 1
report_case pass "$(verdict_of_workspace '')" 'P1 すべてのメンバーが [lints] の下に workspace = true を持てば通る'

place_inheriting_workspace || exit 1
replace_presentation '' '[ lints ]   # 継承する' $'workspace\t=  true  # 継承' || exit 1
report_case pass "$(verdict_of_workspace '')" 'P2 見出しの括弧の内側・= の前後の空白とタブ、行末のコメントがあっても通る'

place_inheriting_workspace || exit 1
replace_presentation '' '[lints]' 'workspace = true' '' '[dev-dependencies]' || exit 1
report_case pass "$(verdict_of_workspace '')" 'P3 [lints] の後に別の見出しが続いても通る'

place_inheriting_workspace || exit 1
replace_presentation || exit 1
printf '\n[lints]\nworkspace = true' >>"$presentation/Cargo.toml" || exit 1
report_case pass "$(verdict_of_workspace '')" 'P4 manifest の末尾に改行が無くても通る'

place_inheriting_workspace || exit 1
replace_presentation '' '  [lints]' $'\tworkspace = true' || exit 1
report_case pass "$(verdict_of_workspace '')" 'P5 [lints] と workspace = true を行頭で字下げして書いても通る'

place_inheriting_workspace || exit 1
replace_presentation || exit 1
report_case deny "$(verdict_of_workspace presentation)" 'D1 [lints] を持たないメンバーがあれば、その名前を出して落ちる'

place_inheriting_workspace || exit 1
replace_presentation || exit 1
place_member "$workspace/crates/domain" domain || exit 1
report_case deny "$(verdict_of_workspace 'domain
presentation')" 'D2 2 つのメンバーが持たなければ両方を出す'

place_inheriting_workspace || exit 1
replace_presentation '' '[lints]' || exit 1
report_case deny "$(verdict_of_workspace presentation)" 'D3 空の [lints] は受けていない'

place_inheriting_workspace || exit 1
replace_presentation '' '[lints.clippy]' 'unwrap_used = "deny"' 'expect_used = "deny"' 'mod_module_files = "deny"' || exit 1
report_case deny "$(verdict_of_workspace presentation)" \
  'D4 [lints.clippy] に workspace の lint を写しても、workspace = true が無ければ落ちる'

place_inheriting_workspace || exit 1
replace_presentation '' '[package.metadata.x]' 'workspace = true' || exit 1
report_case deny "$(verdict_of_workspace presentation)" 'D5 workspace = true が別の表にあるだけなら落ちる'

place_inheriting_workspace || exit 1
replace_presentation '' '[lints]' '[package.metadata.x]' 'workspace = true' || exit 1
report_case deny "$(verdict_of_workspace presentation)" 'D6 [lints] の後に別の見出しが来ると、その下の workspace = true は数えない'

place_inheriting_workspace || exit 1
replace_presentation '' '[lints]' '# workspace = true' || exit 1
report_case deny "$(verdict_of_workspace presentation)" 'D7 コメントの # workspace = true は数えない'

place_inheriting_workspace || exit 1
printf 'lints.workspace = true\n\n[package]\nname = "presentation"\nversion = "0.1.0"\nedition = "2024"\n' \
  >"$presentation/Cargo.toml" || exit 1
report_case deny "$(verdict_of_workspace presentation)" 'D8 点つきキー lints.workspace = true は読まない書き方として落とす'

place_inheriting_workspace || exit 1
printf 'lints = { workspace = true }\n\n[package]\nname = "presentation"\nversion = "0.1.0"\nedition = "2024"\n' \
  >"$presentation/Cargo.toml" || exit 1
report_case deny "$(verdict_of_workspace presentation)" 'D9 インラインの表 lints = { workspace = true } も落とす'

place_inheriting_workspace || exit 1
replace_presentation '' '["lints"]' 'workspace = true' || exit 1
report_case deny "$(verdict_of_workspace presentation)" 'D10 引用符つきの見出し ["lints"] も落とす'

place_inheriting_workspace || exit 1
replace_presentation '' '[lints]' '"workspace" = true' || exit 1
report_case deny "$(verdict_of_workspace presentation)" 'D11 引用符つきのキー "workspace" = true も落とす'

place_inheriting_workspace || exit 1
printf '[workspace]\nmembers = ["crates/*", "tools/x"]\nresolver = "3"\n\n[workspace.lints.clippy]\nunwrap_used = "deny"\n' \
  >"$workspace/Cargo.toml" || exit 1
place_member "$workspace/tools/x" x || exit 1
report_case deny "$(verdict_of_workspace x)" 'D12 members の glob の外に足したメンバー(tools/x)も照らす'

place_inheriting_workspace || exit 1
replace_presentation || exit 1
report_case deny "$(check_verdict "$heading" presentation bash -c 'cd "$1" && bash "$2"' _ "$workspace" "$script")" \
  'D13 引数なしで呼ぶとカレントディレクトリを根にする'

place_inheriting_workspace || exit 1
printf '%s\r\n' '[package]' 'name = "presentation"' 'version = "0.1.0"' 'edition = "2024"' '' '[lints]' 'workspace = true' \
  >"$presentation/Cargo.toml" || exit 1
report_case deny "$(verdict_of_workspace presentation)" 'D14 改行が CRLF の manifest は、cargo が受けても落とす'

place_inheriting_workspace || exit 1
replace_presentation '' '[lints]' '  [package.metadata.x]' 'workspace = true' || exit 1
report_case deny "$(verdict_of_workspace presentation)" \
  'D15 [lints] の後に字下げした別の見出しが来ると、その下の workspace = true は数えない'

place_inheriting_workspace || exit 1
printf '%s\r\n' '[package]' 'name = "presentation"' 'version = "0.1.0"' 'edition = "2024"' '' '[lints] # c' \
  'workspace = true # c' >"$presentation/Cargo.toml" || exit 1
report_case deny "$(verdict_of_workspace presentation)" 'D16 改行が CRLF なら、行末にコメントがあっても落とす'

place_inheriting_workspace || exit 1
replace_presentation '' '[lints]' $'workspace = true\r' || exit 1
report_case deny "$(verdict_of_workspace presentation)" 'D17 workspace = true の行だけ改行が CRLF でも落とす'

place_inheriting_workspace || exit 1
replace_presentation '' '[package.metadata.x]' 's = """' '[lints]' 'workspace = true' '"""' || exit 1
report_case unavailable "$(verdict_of_workspace '3 重引用符
presentation')" 'E1 """ の文字列があれば、中に [lints] と workspace = true があっても検査できない'

place_inheriting_workspace || exit 1
replace_presentation '' '[package.metadata.x]' "s = '''" '[lints]' 'workspace = true' "'''" || exit 1
report_case unavailable "$(verdict_of_workspace '3 重引用符
presentation')" "E2 ''' も同じ"

rm -rf "$workspace" || exit 1
mkdir -p "$workspace" || exit 1
report_case unavailable "$(verdict_of_workspace 'cargo metadata が落ちました
^error:')" 'E3 根に Cargo.toml が無ければ検査できない'

printf '[workspace]\nmembers = []\nresolver = "3"\n' >"$workspace/Cargo.toml" || exit 1
report_case unavailable "$(verdict_of_workspace 'メンバーが 1 つもありません')" 'E4 メンバーが 0 件なら検査できない'

place_inheriting_workspace || exit 1
mv "$presentation" "$workspace/crates/pre	sentation" || exit 1
report_case unavailable "$(verdict_of_workspace 'presentation の Cargo\.toml.*を読めません')" \
  'E5 メンバーのディレクトリ名にタブがあり Cargo.toml を読めなければ検査できない'

place_inheriting_workspace || exit 1
replace_presentation '' '[lints]' 'workspace = true' '' '[lints.clippy]' 'unwrap_used = "allow"' || exit 1
report_case unavailable "$(verdict_of_workspace 'cargo metadata が落ちました
cannot override')" 'E6 workspace = true と [lints.clippy] の上書きを並べると、cargo metadata が落ちて検査できない'

place_inheriting_workspace || exit 1
replace_presentation '' '[lints]' 'clippy = {' '  workspace = true' '}' || exit 1
report_case unavailable "$(verdict_of_workspace 'cargo metadata が落ちました
invalid type: boolean')" 'E7 複数行のインラインの表の中の workspace = true は、cargo metadata が落ちて検査できない'

rm -rf "$workspace" || exit 1
mkdir -p "$workspace" || exit 1
report_case unavailable "$(verdict_of_workspace '^lints-inheritance: .*cargo metadata が落ちました')" \
  'E8 検査できなかった理由は lints-inheritance: から始める'

place_inheriting_workspace || exit 1
replace_presentation || exit 1
path_lacking_jq="$(path_without jq "$work")" || exit 1
report_case unavailable "$(check_verdict "$heading" '^lints-inheritance: jq が無いので検査できません' \
  env PATH="$path_lacking_jq" bash "$script" "$workspace")" 'E9 jq が無ければ検査できない'

place_inheriting_workspace || exit 1
report_case unavailable "$(check_verdict "$heading" '^lints-inheritance: 根は 1 つまでです.*受け取った根の数: 2' \
  bash "$script" "$workspace" "$workspace")" 'E10 根を 2 つ渡すと、どちらも受けていても検査できない'

place_inheriting_workspace || exit 1
mkdir -p "$work/not-json-cargo" || exit 1
printf '#!/bin/sh\necho "not json"\n' >"$work/not-json-cargo/cargo" || exit 1
chmod +x "$work/not-json-cargo/cargo" || exit 1
report_case unavailable "$(check_verdict "$heading" '^lints-inheritance: jq が .*cargo metadata の出力を読めません' \
  env PATH="$work/not-json-cargo:$PATH" bash "$script" "$workspace")" \
  'E11 cargo metadata の出力が JSON でなければ、jq が読めないことを出して検査できない'

report_cases_ran lints-inheritance "$cases_before"

exit "$cases_failed"

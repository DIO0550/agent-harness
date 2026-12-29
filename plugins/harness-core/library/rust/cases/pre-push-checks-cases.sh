#!/usr/bin/env bash
#
# rust の push 前の検査の入口(`library/rust/githooks/pre-push-checks.sh`)の判定表。
#
# ケースごとに使い捨ての git リポジトリ(`$work/repo`)を組み直し、`harness/githooks/rust/` に本物の入口と、偽の検査 3 本
# (test-placement.sh・lint-level-attributes.sh・lints-inheritance.sh)を置く。偽の検査は、受けた引数を記録ファイルへ
# `<検査の名前> <引数>` の 1 行で書き、環境変数 `FAILING_CHECK` に名前が一致すれば `FAILING_STATUS` で、それ以外は 0 で終わる。
# 入口が何をどの引数で呼んだかと入口の終了コードを `calls=<呼び出しを整列して ; で繋いだもの> exit=<N>` で比べ、入口が
# lints-inheritance を飛ばしたと出したときは末尾に ` skipped` を足す。
# 入口は cargo と jq の有無を見るので、偽の cargo を PATH の先頭に置き、欠けは `path_without` で作る。
#
# 使い方: bash plugins/harness-core/library/rust/cases/pre-push-checks-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら入口の呼び方が変わっている。
set -uo pipefail

cases_dir="$(cd "$(dirname "$0")" && pwd)"
source "$cases_dir/../../../hooks/lib/case-table.sh" || exit 1
entry="$cases_dir/../githooks/pre-push-checks.sh"
work="$(mktemp -d)" || exit 1
trap 'rm -rf -- "${work:?}"' EXIT

repo="$work/repo"
record="$work/calls"
fake_tools="$work/fake-tools"
skipped_phrase='cargo か jq が無いため、workspace の lints の継承の検査を飛ばします'
package_toml=$'[package]\nname = "a"\nversion = "0.1.0"\nedition = "2024"\n'

mkdir -p "$fake_tools" || exit 1
printf '#!/bin/sh\nexit 0\n' >"$fake_tools/cargo" || exit 1
chmod +x "$fake_tools/cargo" || exit 1
path_with_cargo="$fake_tools:$PATH"
path_lacking_cargo="$(path_without cargo "$work")" || exit 1
path_lacking_jq="$(PATH="$path_with_cargo" path_without jq "$work")" || exit 1

# 前のケースのリポジトリを消し、入口と偽の検査 3 本を置いた git リポジトリを作る(入口と検査は追跡しない)。
place_repo() {
  local check
  rm -rf "$repo" || return 1
  mkdir -p "$repo/harness/githooks/rust" || return 1
  fixture_git "$repo" init -q || return 1
  [ ! -f "$entry" ] || cp "$entry" "$repo/harness/githooks/rust/" || return 1
  for check in test-placement lint-level-attributes lints-inheritance; do
    cat >"$repo/harness/githooks/rust/$check.sh" <<FAKE || return 1
#!/usr/bin/env bash
printf '%s\\n' "$check\${*:+ \$*}" >>"\$CHECK_RECORD"
[ "\${FAILING_CHECK:-}" = "$check" ] && exit "\$FAILING_STATUS"
exit 0
FAKE
  done
}

# リポジトリの中にファイルを置く(親のディレクトリも作る)。
#
# @param $1 リポジトリからの相対パス
# @param $2 中身
put() {
  mkdir -p "$(dirname "$repo/$1")" || return 1
  printf '%s' "$2" >"$repo/$1"
}

# リポジトリの中のパスを追跡に入れる。
#
# @param $@ リポジトリからの相対パス
track() {
  fixture_git "$repo" add -- "$@"
}

# 根の Cargo.toml と src/lib.rs を持つ単独の crate を置いて追跡する。
place_root_crate() {
  put Cargo.toml "$package_toml" && put src/lib.rs '' && track Cargo.toml src/lib.rs
}

# `crates/<名前>` に crate を置いて追跡する。
#
# @param $@ crate の名前
place_member_crates() {
  local name
  for name in "$@"; do
    put "crates/$name/Cargo.toml" "${package_toml/\"a\"/\"$name\"}" && put "crates/$name/src/lib.rs" '' &&
      track "crates/$name/Cargo.toml" "crates/$name/src/lib.rs" || return 1
  done
}

# 入口を走らせ、呼び出しと終了コードを書く。
#
# @param $1 入口を走らせるディレクトリ(リポジトリからの相対パス。`.` なら根)
# @param $2 PATH
# @param $3 0 以外で終わらせる偽の検査の名前(空なら全部 0)
# @param $4 その検査の終了コード
calls_of() {
  local output status calls
  : >"$record"
  output="$(cd "$repo/$1" && env CHECK_RECORD="$record" FAILING_CHECK="$3" FAILING_STATUS="${4:-0}" PATH="$2" \
    bash "$repo/harness/githooks/rust/pre-push-checks.sh" 2>&1)"
  status=$?
  calls="$(LC_ALL=C sort "$record" | paste -sd';' -)"
  printf 'calls=%s exit=%s' "${calls:-(無し)}" "$status"
  grep -qF -- "$skipped_phrase" <<<"$output" && printf ' skipped'
  return 0
}

workspace_calls='calls=lint-level-attributes;lints-inheritance .;test-placement crates/a/src;test-placement crates/b/src exit=0'
root_crate_calls='calls=lint-level-attributes;test-placement src exit=0'
member_a_calls='calls=lint-level-attributes;lints-inheritance .;test-placement crates/a/src exit=0'

cases_before=$cases_reported

place_repo || exit 1
place_root_crate || exit 1
report_case "$root_crate_calls" "$(calls_of . "$path_with_cargo" '')" \
  "根の Cargo.toml と src/ を追跡する単独の crate では、test-placement を src で、lint-level-attributes を引数なしで呼び、lints-inheritance は呼ばない"

# src/ を持たない根(virtual manifest)に test-placement を呼ばないことも、期待に `test-placement .` が無いことで見る。
place_repo || exit 1
put Cargo.toml $'[workspace]\nmembers = ["crates/*"]\n' && track Cargo.toml || exit 1
place_member_crates a b || exit 1
report_case "$workspace_calls" "$(calls_of . "$path_with_cargo" '')" \
  "[workspace] の根と crates/a・crates/b のメンバーでは、test-placement を各メンバーの src で、lints-inheritance を . で呼ぶ"

place_repo || exit 1
put src-tauri/Cargo.toml "$package_toml" && put src-tauri/src/main.rs 'fn main() {}' || exit 1
track src-tauri/Cargo.toml src-tauri/src/main.rs || exit 1
report_case 'calls=lint-level-attributes;test-placement src-tauri/src exit=0' "$(calls_of . "$path_with_cargo" '')" \
  "根でない crate（src-tauri/Cargo.toml）も、その src で test-placement を呼ぶ"

place_repo || exit 1
place_root_crate || exit 1
put crates/u/Cargo.toml "$package_toml" && put crates/u/src/lib.rs '' || exit 1
report_case "$root_crate_calls" "$(calls_of . "$path_with_cargo" '')" \
  "追跡していない Cargo.toml の crate は照らさない"

place_repo || exit 1
put Cargo.toml $'  [ workspace ]  # メンバーを並べる\nmembers = ["crates/a"]\n' && track Cargo.toml || exit 1
place_member_crates a || exit 1
report_case "$member_a_calls" "$(calls_of . "$path_with_cargo" '')" \
  "字下げとコメントの付いた [workspace] の見出しも workspace と読む"

place_repo || exit 1
put Cargo.toml $'[workspace]\nmembers = ["crates/a"]\n' && track Cargo.toml || exit 1
place_member_crates a || exit 1
report_case 'calls=lint-level-attributes;test-placement crates/a/src exit=0 skipped' "$(calls_of . "$path_lacking_cargo" '')" \
  "cargo が無ければ lints-inheritance を飛ばしたことを出し、ほかの検査は走らせて exit 0"

place_repo || exit 1
put Cargo.toml $'[workspace]\nmembers = ["crates/a"]\n' && track Cargo.toml || exit 1
place_member_crates a || exit 1
report_case 'calls=lint-level-attributes;test-placement crates/a/src exit=0 skipped' "$(calls_of . "$path_lacking_jq" '')" \
  "jq が無ければ lints-inheritance を飛ばしたことを出し、ほかの検査は走らせて exit 0"

# test-placement は 2 回呼ばれるので、最初の呼び出しで止める実装は、呼び出しの並びに依らず 2 回目が欠けて落ちる。
place_repo || exit 1
put Cargo.toml $'[workspace]\nmembers = ["crates/*"]\n' && track Cargo.toml || exit 1
place_member_crates a b || exit 1
report_case "${workspace_calls% exit=0} exit=1" "$(calls_of . "$path_with_cargo" test-placement 1)" \
  "1 つの検査が exit 1 でも残りを走らせ、入口は exit 1"

place_repo || exit 1
put Cargo.toml $'[workspace]\nmembers = ["crates/*"]\n' && track Cargo.toml || exit 1
place_member_crates a b || exit 1
report_case "${workspace_calls% exit=0} exit=1" "$(calls_of . "$path_with_cargo" test-placement 2)" \
  "検査が exit 2（検査できない）でも入口は 0 以外"

place_repo || exit 1
put Cargo.toml $'[workspace]\nmembers = ["crates/*"]\n' && track Cargo.toml || exit 1
place_member_crates a b || exit 1
report_case "$workspace_calls" "$(calls_of crates/a "$path_with_cargo" '')" \
  "サブディレクトリから呼んでも、リポジトリの根から照らす"

place_repo || exit 1
put README.md '# 読み物' && track README.md || exit 1
report_case 'calls=lint-level-attributes exit=0' "$(calls_of . "$path_with_cargo" '')" \
  "Cargo.toml を 1 つも追跡しなければ lint-level-attributes だけを呼ぶ"

place_repo || exit 1
place_root_crate || exit 1
put crates/gone/Cargo.toml "$package_toml" && put crates/gone/src/lib.rs '' || exit 1
track crates/gone/Cargo.toml crates/gone/src/lib.rs || exit 1
rm -f "$repo/crates/gone/Cargo.toml" || exit 1
report_case "$root_crate_calls" "$(calls_of . "$path_with_cargo" '')" \
  "作業ツリーから消した追跡 Cargo.toml は照らさない"

place_repo || exit 1
put Cargo.toml $'[workspace.package]\nversion = "0.1.0"\n' && track Cargo.toml || exit 1
place_member_crates a || exit 1
report_case "$member_a_calls" "$(calls_of . "$path_with_cargo" '')" \
  "[workspace.package] だけを持つ根でも lints-inheritance を呼ぶ"

place_repo || exit 1
put Cargo.toml $'workspace = { members = ["crates/a"] }\n' && track Cargo.toml || exit 1
place_member_crates a || exit 1
report_case "$member_a_calls" "$(calls_of . "$path_with_cargo" '')" \
  "最初の見出しより前の workspace = { members = [..] } を持つ根でも lints-inheritance を呼ぶ"

place_repo || exit 1
place_root_crate || exit 1
put tests/fixtures/x/Cargo.toml $'[workspace]\n\n'"$package_toml" && put tests/fixtures/x/src/lib.rs '' || exit 1
track tests/fixtures/x/Cargo.toml tests/fixtures/x/src/lib.rs || exit 1
report_case "$root_crate_calls" "$(calls_of . "$path_with_cargo" '')" \
  "tests の段の下の Cargo.toml（[workspace] と src/ を持つ）には test-placement も lints-inheritance も呼ばない"

place_repo || exit 1
place_root_crate || exit 1
put integration-tests/Cargo.toml "$package_toml" && put integration-tests/src/lib.rs '' || exit 1
track integration-tests/Cargo.toml integration-tests/src/lib.rs || exit 1
report_case 'calls=lint-level-attributes;test-placement integration-tests/src;test-placement src exit=0' \
  "$(calls_of . "$path_with_cargo" '')" \
  "名前に tests を含むだけのディレクトリ（integration-tests/）の crate は照らす"

place_repo || exit 1
place_root_crate || exit 1
put shared/Cargo.toml "$package_toml" && put crates/l/src/lib.rs '' || exit 1
ln -s ../../shared/Cargo.toml "$repo/crates/l/Cargo.toml" || exit 1
track shared/Cargo.toml crates/l/Cargo.toml crates/l/src/lib.rs || exit 1
report_case "$root_crate_calls" "$(calls_of . "$path_with_cargo" '')" \
  "辿れるシンボリックリンクの crates/l/Cargo.toml は、crates/l/src/ が実在しても照らさない"

place_repo || exit 1
place_root_crate || exit 1
printf 'not an index' >"$repo/.git/index" || exit 1
report_case 'calls=(無し) exit=2' "$(calls_of . "$path_with_cargo" '')" \
  "git ls-files が落ちれば（壊れた index）、検査を 1 つも呼ばずに exit 2"

place_repo || exit 1
put Cargo.toml $'[workspace]\nmembers = ["crates/*"]\n' && track Cargo.toml || exit 1
put crates/a/Cargo.toml $'[package]\nname = "a"\nworkspace = "../.."\nversion = "0.1.0"\nedition = "2024"\n' &&
  put crates/a/src/lib.rs '' && track crates/a/Cargo.toml crates/a/src/lib.rs || exit 1
report_case "$member_a_calls" "$(calls_of . "$path_with_cargo" '')" \
  "[package] の下の workspace = \"../..\" を持つメンバーは workspace の根と読まない"

place_repo || exit 1
put Cargo.toml $'workspace.members = ["crates/a"]\n' && track Cargo.toml || exit 1
place_member_crates a || exit 1
report_case "$member_a_calls" "$(calls_of . "$path_with_cargo" '')" \
  "最初の見出しより前の workspace.members = [..] を持つ根でも lints-inheritance を呼ぶ"

place_repo || exit 1
put Cargo.toml "${package_toml}description = \"see [workspace]\""$'\n' && put src/lib.rs '' && track Cargo.toml src/lib.rs || exit 1
report_case "$root_crate_calls" "$(calls_of . "$path_with_cargo" '')" \
  "値の文字列の中の [workspace] は見出しと読まない"

place_repo || exit 1
place_root_crate || exit 1
put crates/x/old-Cargo.toml "$package_toml" && put crates/x/src/lib.rs '' || exit 1
track crates/x/old-Cargo.toml crates/x/src/lib.rs || exit 1
report_case "$root_crate_calls" "$(calls_of . "$path_with_cargo" '')" \
  "名前が Cargo.toml で終わるだけのファイル（crates/x/old-Cargo.toml）は照らさない"

report_cases_ran pre-push-checks "$cases_before"

exit "$cases_failed"

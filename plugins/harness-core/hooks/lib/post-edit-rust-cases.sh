#!/usr/bin/env bash
#
# `post-edit-rust.sh` の判定表。依存の無い実物の crate を一時ディレクトリに置いて、Edit / Write の入力をフックへ流し、
# 標準エラー出力と終了コードを語へ読み替えた判定・ファイルが整形されたか・Cargo.lock が変わったかを報告する。
#
# 使い方: bash plugins/harness-core/hooks/lib/post-edit-rust-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら振る舞いが変わっている。
#
# cargo・clippy・rustfmt・jq が要る。どれかが無ければ表全体を `case-table.sh` の `report_unrunnable` で報告する。
# 打ち切りを付けて回すケースには `timeout` も要る。無ければそのケースが `error(exit=127)` で NG になる。
# 偽の cargo で回さないのは、virtual manifest・`--locked`・`--offline`・crate の `.cargo/config.toml` の効き方が実物でしか
# 確かめられないため。
#
# 報告は `case-table.sh` の `report_case`。`judge_output` は PreToolUse の deny の JSON を前提にしていて、PostToolUse の
# exit 2 と標準エラー出力を読めないので使わない。
set -uo pipefail

lib_dir="$(cd "$(dirname "$0")" && pwd)"
source "$lib_dir/case-table.sh" || exit 1
hook="$(cd "$lib_dir/.." && pwd)/post-edit-rust.sh"
bash_path="$(command -v bash)"

root="$(mktemp -d)" || exit 1
trap 'rm -rf -- "$root"' EXIT
root="$(cd "$root" && pwd -P)"

# cargo とフックを走らせる環境。利用者の `~/.cargo/config.toml` と registry のキャッシュを切り離し、crate の
# `.cargo/config.toml` の rustflags を上書きする変数と、`--offline` を落としても通ってしまう `CARGO_NET_OFFLINE` を外す。
isolated_env=(env -u RUSTFLAGS -u CARGO_ENCODED_RUSTFLAGS -u CARGO_BUILD_RUSTFLAGS -u CARGO_TARGET_DIR
  -u CARGO_BUILD_TARGET_DIR -u CARGO_NET_OFFLINE -u CLIPPY_CONF_DIR CARGO_HOME="$root/cargo-home")

fmt_heading='post-edit-rust: cargo fmt が失敗しました（'
clippy_heading='post-edit-rust: cargo clippy が通りませんでした（'

for tool_check in 'cargo --version' 'cargo clippy --version' 'cargo fmt --version' 'jq --version'; do
  read -ra tool_command <<<"$tool_check"
  "${isolated_env[@]}" "${tool_command[@]}" >/dev/null 2>&1 && continue
  report_unrunnable 走る "${tool_check% --version} が無い" "post-edit-rust-cases.sh の表全体"
  exit "$cases_failed"
done

# フックの標準エラー出力と終了コードを、判定の語 1 つに読み替えて書く。
#
# clippy の見出しだけがあるときは本文で決める。`--locked` で止まった・`--offline` で解けなかったを先に見て、どちらでもなければ
# lint の名前を入れる。lint の名前は、clippy が診断に添える help の URL(`…/index.html#<名前>`)から取る。名前まで語に入れるのは、
# lint と関係の無い cargo の失敗(clippy の component が無い・コンパイルエラー)を、警告を返したケースとして ok に数えないため。
#
# @param $1 フックの標準エラー出力
# @param $2 フックの終了コード
# @returns 0 で何も出さなければ `pass`。2 なら、両方の見出しで `fmt+clippy`、fmt の見出しだけで `fmt`、clippy の見出しだけで
#          `locked` / `offline` / `clippy(<lint の名前を重複を除いて , でつないだもの>)`(名前が無ければ `clippy(lint 無し)`)、
#          どちらの見出しも無ければ `error(見出し無し)`。0 で標準エラー出力があれば `error(stderr のある 0)`、
#          0 でも 2 でもなければ `error(exit=<終了コード>)`
rust_edit_verdict() {
  local stderr_text="$1" status="$2" headings="" lints
  case "$status" in
    0)
      [ -z "$stderr_text" ] && { printf 'pass'; return 0; }
      printf 'error(stderr のある 0)'
      return 0
      ;;
    2) ;;
    *) printf 'error(exit=%s)' "$status"; return 0 ;;
  esac
  grep -qF -- "$fmt_heading" <<<"$stderr_text" && headings="fmt"
  grep -qF -- "$clippy_heading" <<<"$stderr_text" && headings="${headings:+$headings+}clippy"
  case "$headings" in
    fmt+clippy | fmt) printf '%s' "$headings"; return 0 ;;
    "") printf 'error(見出し無し)'; return 0 ;;
  esac
  grep -qF -- 'because --locked was passed' <<<"$stderr_text" && { printf 'locked'; return 0; }
  grep -qF -- "offline mode (via \`--offline\`)" <<<"$stderr_text" && { printf 'offline'; return 0; }
  lints="$(grep -oE 'index\.html#[a-z0-9_]+' <<<"$stderr_text" | sed 's/.*#//' | sort -u | paste -sd, -)"
  printf 'clippy(%s)' "${lints:-lint 無し}"
}

# 編集の入力をフックへ流し、`rust_edit_verdict` の語を書く。フックは表の一時ディレクトリの根(`Cargo.toml` も `.cargo` も無い)を
# 作業ディレクトリにして走らせる。
#
# @param $1 フックへ渡す `CLAUDE_PROJECT_DIR`
# @param $2 `tool_input.file_path`(空なら `file_path` の無い入力を流す)
# @param $3 フックを走らせるときの PATH(既定は呼び出し側のまま)
# @returns `rust_edit_verdict` と同じ
post_edit_verdict() {
  local project_dir="$1" file_path="$2" hook_env_path="${3:-$PATH}" payload='{"tool_input":{}}' stderr_text status
  [ -z "$file_path" ] || payload="$(jq -nc --arg path "$file_path" '{tool_input: {file_path: $path}}')"
  stderr_text="$(cd "$root" && "${isolated_env[@]}" CLAUDE_PROJECT_DIR="$project_dir" PATH="$hook_env_path" \
    "$bash_path" "$hook" <<<"$payload" 2>&1 >/dev/null)"
  status=$?
  rust_edit_verdict "$stderr_text" "$status"
}

hook_time_limit=20
# 編集の入力をフックへ `timeout` の下で流し、標準エラー出力を変数 `hook_stderr` に、終了コードを `hook_status` に入れる。
# 作業ディレクトリと環境は `post_edit_verdict` と同じ。`$( )` の中から呼ぶ関数の中で使う(変数はその中でだけ読む)。
#
# @param $1 フックへ渡す `CLAUDE_PROJECT_DIR`
# @param $2 `tool_input.file_path`
run_hook_within_limit() {
  local payload
  payload="$(jq -nc --arg path "$2" '{tool_input: {file_path: $path}}')"
  hook_stderr="$(cd "$root" && timeout "$hook_time_limit" "${isolated_env[@]}" CLAUDE_PROJECT_DIR="$1" \
    "$bash_path" "$hook" <<<"$payload" 2>&1 >/dev/null)"
  hook_status=$?
}

# 編集の入力をフックへ流し、`hook_time_limit` 秒で打ち切って判定の語を書く。止まらずに回り続けるフックで表全体を止めない。
#
# @param $1 フックへ渡す `CLAUDE_PROJECT_DIR` / $2 `tool_input.file_path`
# @returns 打ち切ったら `error(打ち切り)`、それ以外は `rust_edit_verdict` と同じ
post_edit_verdict_within_limit() {
  run_hook_within_limit "$1" "$2"
  [ "$hook_status" -eq 124 ] && { printf 'error(打ち切り)'; return 0; }
  rust_edit_verdict "$hook_stderr" "$hook_status"
}

# 整形できないファイルの編集で、fmt の診断に rustfmt の本文(閉じていない括弧の error 行)まで入っているかを書く。
#
# @param $1 フックへ渡す `CLAUDE_PROJECT_DIR` / $2 `tool_input.file_path`
# @returns fmt の見出しと本文の両方があれば `fmt(本文あり)`、見出しだけなら `fmt(本文無し)`、
#          見出しが無ければ `rust_edit_verdict` と同じ
fmt_diagnostic_verdict() {
  run_hook_within_limit "$1" "$2"
  grep -qF -- "$fmt_heading" <<<"$hook_stderr" || { rust_edit_verdict "$hook_stderr" "$hook_status"; return 0; }
  grep -qF -- 'error: this file contains an unclosed delimiter' <<<"$hook_stderr" || { printf 'fmt(本文無し)'; return 0; }
  printf 'fmt(本文あり)'
}

# ファイルが整形されたかを書く。
#
# @param $1 ファイルのパス
# @param $2 書いたときの中身(末尾の改行を除く)
# @param $3 整形後の中身(末尾の改行を除く)
# @returns 整形後の中身なら `formatted`、書いたままなら `unformatted`、どちらでもなければ `other`
file_state() {
  local actual
  actual="$(cat -- "$1")"
  case "$actual" in
    "$3") printf 'formatted' ;;
    "$2") printf 'unformatted' ;;
    *) printf 'other' ;;
  esac
}

# Cargo.lock が変わったかを書く。
#
# @param $1 Cargo.lock のパス / $2 フックを走らせる前に写しておいた Cargo.lock
# @returns 同じなら `unchanged`、違えば `changed`
lock_state() {
  if cmp -s -- "$1" "$2"; then
    printf 'unchanged'
    return 0
  fi
  printf 'changed'
}

case_count=0
# ケースごとの crate の置き場を新しく作り、変数 `case_dir` に入れる。`$( )` の中から呼ばない(`case_dir` と数が親へ戻らない)。
new_case_dir() {
  case_count=$((case_count + 1))
  case_dir="$root/case-$case_count"
  mkdir -p "$case_dir"
}

# 依存の無い crate の `Cargo.toml` と、警告も整形の要も無い `src/lib.rs` を置く。lock は置かない。
#
# @param $1 crate のディレクトリ / $2 package の名前
place_package() {
  mkdir -p "$1/src"
  printf '[package]\nname = "%s"\nversion = "0.1.0"\nedition = "2021"\n\n[dependencies]\n' "$2" >"$1/Cargo.toml"
  printf 'pub fn f() -> i32 {\n    1\n}\n' >"$1/src/lib.rs"
}

# ディレクトリで Cargo.lock を作る(workspace なら、メンバーを全部置いてから根で呼ぶ)。
#
# @param $1 Cargo.toml のあるディレクトリ
place_lock() {
  (cd "$1" && "${isolated_env[@]}" cargo generate-lockfile --offline -q)
}

# clippy だけが警告する関数(`clippy::needless_return`)をファイルに書く。
#
# @param $1 ファイルのパス
place_warning() {
  printf 'pub fn f() -> i32 {\n    return 1;\n}\n' >"$1"
}

# 2 つのメンバーを持つ workspace を置き、根で lock を作る。
#
# @param $1 workspace の根
place_workspace() {
  printf '[workspace]\nmembers = ["a", "b"]\nresolver = "2"\n' >"$1/Cargo.toml"
  place_package "$1/a" a
  place_package "$1/b" b
  place_lock "$1"
}

unformatted_source='pub fn f()->i32{1}'
formatted_source=$'pub fn f() -> i32 {\n    1\n}'
needless_return='clippy(needless_return)'

cases_before=$cases_reported

new_case_dir
place_package "$case_dir" a
place_lock "$case_dir"
place_warning "$case_dir/src/lib.rs"
report_case "$needless_return" "$(post_edit_verdict "$case_dir" "$case_dir/src/lib.rs")" \
  "clippy にしか無い lint の警告があれば、その診断を返して 2 で終わる"

new_case_dir
place_package "$case_dir" a
place_lock "$case_dir"
printf '%s\n' "$unformatted_source" >"$case_dir/src/lib.rs"
report_case pass "$(post_edit_verdict "$case_dir" "$case_dir/src/lib.rs")" \
  "整形が要るだけで警告の無い crate なら、何も返さず 0 で終わる"
report_case formatted "$(file_state "$case_dir/src/lib.rs" "$unformatted_source" "$formatted_source")" \
  "編集したファイルは cargo fmt で整形されて書き戻される"

new_case_dir
place_package "$case_dir" a
place_lock "$case_dir"
printf 'pub mod other;\n' >"$case_dir/src/lib.rs"
printf '%s\n' "$unformatted_source" >"$case_dir/src/other.rs"
post_edit_verdict "$case_dir" "$case_dir/src/lib.rs" >/dev/null
report_case formatted "$(file_state "$case_dir/src/other.rs" "$unformatted_source" "$formatted_source")" \
  "同じ crate の、編集していないファイル（pub mod other; の先）も整形される"

new_case_dir
place_package "$case_dir" a
place_lock "$case_dir"
printf 'pub fn f() -> i32 {\n    return 1;\n}\npub fn broken( {\n' >"$case_dir/src/lib.rs"
report_case fmt "$(post_edit_verdict "$case_dir" "$case_dir/src/lib.rs")" \
  "整形できないファイル（閉じていない括弧。同じファイルに警告も置く）なら fmt の診断を返し、clippy の見出しは出さない"
report_case 'fmt(本文あり)' "$(fmt_diagnostic_verdict "$case_dir" "$case_dir/src/lib.rs")" \
  "整形できないときの診断に rustfmt の本文（this file contains an unclosed delimiter）が入る"

new_case_dir
place_package "$case_dir" a
place_lock "$case_dir"
printf 'unclosed = [\n' >>"$case_dir/Cargo.toml"
report_case fmt "$(post_edit_verdict "$case_dir" "$case_dir/src/lib.rs")" \
  "解析できない Cargo.toml（閉じていない配列）の crate では、黙って通さず fmt の診断を返す"

new_case_dir
place_package "$case_dir" a
place_lock "$case_dir"
printf 'pub fn f() -> i32 {\n    1\n}\n\n#[cfg(test)]\nmod tests {\n    fn g() -> i32 {\n        return 1;\n    }\n\n    #[test]\n    fn t() {\n        assert_eq!(g(), super::f());\n    }\n}\n' \
  >"$case_dir/src/lib.rs"
report_case "$needless_return" "$(post_edit_verdict "$case_dir" "$case_dir/src/lib.rs")" \
  "#[cfg(test)] の中だけにある警告も返す（--all-targets）"

new_case_dir
place_package "$case_dir" a
place_lock "$case_dir"
mkdir -p "$case_dir/tests"
printf '#[test]\nfn t() {\n    assert_eq!(g(), 1);\n}\n\nfn g() -> i32 {\n    return 1;\n}\n' >"$case_dir/tests/it.rs"
report_case "$needless_return" "$(post_edit_verdict "$case_dir" "$case_dir/src/lib.rs")" \
  "tests/ の下だけにある警告も返す（--all-targets）"

new_case_dir
place_workspace "$case_dir"
place_warning "$case_dir/b/src/lib.rs"
report_case "$needless_return" "$(post_edit_verdict "$case_dir" "$case_dir/b/src/lib.rs")" \
  "workspace のメンバーを編集したら、そのメンバーの警告を返す"
report_case pass "$(post_edit_verdict "$case_dir" "$case_dir/a/src/lib.rs")" \
  "workspace の別のメンバーの警告は返さない（警告の無いメンバーを編集）"

new_case_dir
place_workspace "$case_dir"
printf '%s\n' "$unformatted_source" >"$case_dir/b/src/lib.rs"
post_edit_verdict "$case_dir" "$case_dir/a/src/lib.rs" >/dev/null
report_case unformatted "$(file_state "$case_dir/b/src/lib.rs" "$unformatted_source" "$formatted_source")" \
  "workspace の別のメンバーは整形しない"

new_case_dir
place_package "$case_dir" outer
place_lock "$case_dir"
place_package "$case_dir/inner" inner
place_lock "$case_dir/inner"
place_warning "$case_dir/inner/src/lib.rs"
report_case "$needless_return" "$(post_edit_verdict "$case_dir" "$case_dir/inner/src/lib.rs")" \
  "crate の中に入れ子の crate があれば、内側を編集したときは内側の警告を返す（外側は警告無し）"

new_case_dir
spaced_crate="$case_dir/with space/p q"
place_package "$spaced_crate" a
place_lock "$spaced_crate"
place_warning "$spaced_crate/src/lib.rs"
report_case "$needless_return" "$(post_edit_verdict "$case_dir" "$spaced_crate/src/lib.rs")" \
  "空白を含むパスの crate でも警告を返す"

new_case_dir
place_package "$case_dir/real" a
place_lock "$case_dir/real"
place_warning "$case_dir/real/src/lib.rs"
ln -s "$case_dir/real" "$case_dir/link"
report_case "$needless_return" "$(post_edit_verdict "$case_dir/link" "$case_dir/link/src/lib.rs")" \
  "シンボリックリンクを通ったパス（CLAUDE_PROJECT_DIR もリンク側）で編集しても警告を返す"

new_case_dir
place_package "$case_dir" a
place_lock "$case_dir"
place_warning "$case_dir/src/lib.rs"
report_case "$needless_return" "$(post_edit_verdict "$case_dir/" "$case_dir/src/lib.rs")" \
  "CLAUDE_PROJECT_DIR の末尾が / でも、crate の警告を返す"

new_case_dir
place_package "$case_dir" a
place_lock "$case_dir"
printf 'pub fn f() -> i32 {\n    dbg!(1)\n}\n' >"$case_dir/src/lib.rs"
mkdir -p "$case_dir/.cargo"
printf '[build]\nrustflags = ["-D", "clippy::dbg_macro"]\n' >"$case_dir/.cargo/config.toml"
report_case 'clippy(dbg_macro)' "$(post_edit_verdict "$case_dir" "$case_dir/src/lib.rs")" \
  "crate の .cargo/config.toml の設定が効く（rustflags = [\"-D\", \"clippy::dbg_macro\"] と dbg!）"

new_case_dir
place_package "$case_dir" a
place_warning "$case_dir/src/lib.rs"
report_case "$needless_return" "$(post_edit_verdict "$case_dir" "$case_dir/src/lib.rs")" \
  "Cargo.lock が無い crate でも警告を返す"

new_case_dir
place_package "$case_dir" a
printf 'itoa = "1"\n' >>"$case_dir/Cargo.toml"
report_case offline "$(post_edit_verdict "$case_dir" "$case_dir/src/lib.rs")" \
  "Cargo.lock が無く、取ってきていない依存（itoa = \"1\"、空の CARGO_HOME）がある crate では、取りに行かずに offline で解けなかった診断を返す"

new_case_dir
place_package "$case_dir" a
place_package "$case_dir/dep" dep
place_lock "$case_dir"
cp -- "$case_dir/Cargo.lock" "$root/lock-before-$case_count"
printf 'dep = { path = "dep" }\n' >>"$case_dir/Cargo.toml"
report_case locked "$(post_edit_verdict "$case_dir" "$case_dir/src/lib.rs")" \
  "Cargo.lock に無い path 依存を Cargo.toml に足した crate では、lock を更新せずに --locked で止まった診断を返す"
report_case unchanged "$(lock_state "$case_dir/Cargo.lock" "$root/lock-before-$case_count")" \
  "そのとき Cargo.lock を書き換えない"

new_case_dir
printf '[workspace]\nmembers = ["a"]\nresolver = "2"\n' >"$case_dir/Cargo.toml"
place_package "$case_dir/a" a
place_lock "$case_dir"
place_package "$case_dir/dep" dep
cp -- "$case_dir/Cargo.lock" "$root/lock-before-$case_count"
printf 'dep = { path = "../dep" }\n' >>"$case_dir/a/Cargo.toml"
report_case locked "$(post_edit_verdict "$case_dir" "$case_dir/a/src/lib.rs")" \
  "workspace のメンバーを編集したときは、根の Cargo.lock を見て --locked で止める（メンバーに足した path 依存が根の lock に無い）"
report_case unchanged "$(lock_state "$case_dir/Cargo.lock" "$root/lock-before-$case_count")" \
  "そのとき workspace の根の Cargo.lock を書き換えない"

for virtual_lock in あり なし; do
  new_case_dir
  printf '[workspace]\nmembers = ["a"]\nresolver = "2"\n' >"$case_dir/Cargo.toml"
  place_package "$case_dir/a" a
  place_warning "$case_dir/a/src/lib.rs"
  printf '%s\n' "$unformatted_source" >"$case_dir/stray.rs"
  [ "$virtual_lock" = なし ] || place_lock "$case_dir"
  report_case pass "$(post_edit_verdict "$case_dir" "$case_dir/stray.rs")" \
    "virtual manifest（lock $virtual_lock）の直下の .rs では何も走らせない（メンバーに警告）"
done

new_case_dir
place_package "$case_dir" a
place_lock "$case_dir"
place_warning "$case_dir/src/lib.rs"
printf 'notes\n' >"$case_dir/src/notes.txt"
report_case pass "$(post_edit_verdict "$case_dir" "$case_dir/src/notes.txt")" \
  ".rs 以外のファイルの編集では何も走らせない"
report_case pass "$(post_edit_verdict "$case_dir" "")" \
  "file_path の無い入力では何も走らせない"
report_case pass "$(post_edit_verdict "$case_dir" "$case_dir/src/missing.rs")" \
  "実在しない .rs では何も走らせない"
mkdir -p "$root/elsewhere"
report_case pass "$(post_edit_verdict "$root/elsewhere" "$case_dir/src/lib.rs")" \
  "CLAUDE_PROJECT_DIR の外の .rs では何も走らせない"
report_case pass "$(post_edit_verdict "$case_dir/src" "$case_dir/src/lib.rs")" \
  "Cargo.toml が CLAUDE_PROJECT_DIR より上にしか無ければ何も走らせない"
mkdir -p "$root/no-manifest/sub"
printf 'pub fn f() -> i32 {\n    1\n}\n' >"$root/no-manifest/sub/a.rs"
report_case pass "$(post_edit_verdict_within_limit "$root/no-manifest//" "$root/no-manifest//sub/a.rs")" \
  "CLAUDE_PROJECT_DIR の末尾が // で、Cargo.toml がどこにも無いディレクトリの .rs（file_path も // でつなぐ）なら、止まって何も走らせない"
report_case pass "$(post_edit_verdict "" "$case_dir/src/lib.rs")" \
  "CLAUDE_PROJECT_DIR が空なら何も走らせない"
report_case pass "$(post_edit_verdict "$case_dir" "$case_dir/src/lib.rs" "$(path_without cargo "$root")")" \
  "cargo が無ければ何もせず 0 で終わる"
report_case pass "$(post_edit_verdict "$case_dir" "$case_dir/src/lib.rs" "$(path_without jq "$root")")" \
  "jq が無ければ何もせず 0 で終わる"

new_case_dir
place_package "$case_dir/crate" a
place_lock "$case_dir/crate"
place_warning "$case_dir/crate/src/lib.rs"
printf 'fn main() {}\n' >"$case_dir/crate/build.rs"
mkdir -p "$case_dir/project"
report_case pass "$(post_edit_verdict "$case_dir/project" "$case_dir/crate/build.rs")" \
  "CLAUDE_PROJECT_DIR の外にある、Cargo.toml と同じ階層の .rs（build.rs）では何も走らせない（外の crate に警告）"

new_case_dir
place_package "$case_dir" a
place_lock "$case_dir"
printf 'fn  orphan(){}\n' >"$case_dir/src/orphan.rs"
post_edit_verdict "$case_dir" "$case_dir/src/orphan.rs" >/dev/null
orphan_state="$(file_state "$case_dir/src/orphan.rs" 'fn  orphan(){}' 'fn orphan() {}')"
[ "$orphan_state" != unformatted ] || orphan_state=miss
report_case miss "$orphan_state" \
  "モジュール木に入っていない .rs は整形されない（意図した取りこぼし）"

report_cases_ran post-edit-rust "$cases_before"

exit "$cases_failed"

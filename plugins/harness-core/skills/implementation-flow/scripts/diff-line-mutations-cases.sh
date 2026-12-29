#!/usr/bin/env bash
#
# `diff-line-mutations.sh` の判定表。ケースごとに一時の git リポジトリと依存の無い crate を組み、実物の cargo-mutants で
# スクリプトを走らせて、`結果:` の語・生き残りとタイムアウトの件数・`MISSED` の行数が期待どおりかを報告する。
# 加えて、test-reviewer.md の「差分の行の変異の観点」がスクリプトと食い違っていないか(結果の表の語・呼び出しの 1 行)を見る。
#
# 使い方: bash plugins/harness-core/skills/implementation-flow/scripts/diff-line-mutations-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら振る舞いが変わっている。
#
# 期待は cargo-mutants 27.1.0 で実測した。版は見ない(版を上げたときに何が変わるかを見る表なので、違う版でも回して NG を出す)。
# cargo か cargo-mutants が無ければ、cargo を使うケースだけを `case-table.sh` の `report_unrunnable` で報告し、残りは走らせる。
# 偽の cargo-mutants を使うのは、実物では届かない 2 つの分岐(mutants.out を作らずに終わる・timeout.txt が無い)のケースだけ。
#
# 報告は `case-table.sh` の `report_case` / `report_cases_ran` / `report_unrunnable` と、cargo-mutants を外す `path_without`。
set -uo pipefail

scripts_dir="$(cd "$(dirname "$0")" && pwd)"
script="$scripts_dir/diff-line-mutations.sh"
reviewer_md="$scripts_dir/../../../agents/test-reviewer.md"
# shellcheck source=../../../hooks/lib/case-table.sh
source "$scripts_dir/../../../hooks/lib/case-table.sh" || exit 1

# 走らせる人の global / system の設定(commit の署名・既定のブランチ名など)で一時リポジトリの組み方が変わらないようにする。
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=cases GIT_AUTHOR_EMAIL=cases@example.invalid
export GIT_COMMITTER_NAME=cases GIT_COMMITTER_EMAIL=cases@example.invalid

root="$(mktemp -d)" || exit 1
trap 'rm -rf -- "$root"' EXIT
root="$(cd "$root" && pwd -P)"

# スクリプトを走らせる環境。crate のビルドを動かす利用者の変数を外し、`CARGO_HOME` を空の場所にする。
# `CARGO_HOME` を切り離すのは、cargo が `$CARGO_HOME/bin` のサブコマンドも探し、PATH から cargo-mutants を外しても見つかるため。
isolated_env=(env -u CARGO_TARGET_DIR -u CARGO_BUILD_TARGET_DIR -u RUSTFLAGS -u CARGO_ENCODED_RUSTFLAGS -u CARGO_BUILD_RUSTFLAGS
  CARGO_HOME="$root/cargo-home")

untested_function='pub fn is_big(x: i32) -> bool { x > 10 }'
section_heading='## 差分の行の変異の観点'

cases_before=$cases_reported

# 作業ツリーの変更をすべて commit する。
#
# @param $1 commit のメッセージ
commit_all() {
  git add -A && git commit -qm "$1"
}

# 空の一時リポジトリを作り、そのパスを変数 `repo` に入れる。`$( )` の中から呼ばない。
new_repo() {
  repo="$(mktemp -d "$root/repo.XXXX")" || exit 1
  git init -q "$repo"
}

# 依存の無い crate `add` を置く。`src/lib.rs` は関数 1 つとそのテスト 1 本の 3 行。
#
# @param $1 crate を置くディレクトリ
place_crate() {
  mkdir -p "$1/src"
  printf '[package]\nname = "add"\nversion = "0.1.0"\nedition = "2024"\n' >"$1/Cargo.toml"
  printf '%s\n' 'pub fn add(a: i32, b: i32) -> i32 { a + b }' '#[cfg(test)]' \
    'mod t { #[test] fn a() { assert_eq!(super::add(2, 3), 5); } }' >"$1/src/lib.rs"
}

# スクリプトを走らせ、標準出力と標準エラー出力を変数 `run_output` に、`出力先:` の場所を `run_out_dir` に入れる。`$( )` の中で
# 呼ぶ関数からだけ使うか、本文から呼ぶ。
#
# @param $1 起動するディレクトリ
# @param $2 差分の起点(空なら引数を渡さない)
# @param $3 以降 スクリプトに足す環境変数(`名前=値`)
run_script() {
  local dir="$1" base="$2" args=()
  shift 2
  [ -z "$base" ] || args=("$base")
  run_output="$(cd "$dir" && "${isolated_env[@]}" "$@" bash "$script" "${args[@]}" 2>&1)"
  run_out_dir="$(sed -n 's/^出力先: //p' <<<"$run_output" | head -n 1)"
}

# `run_out_dir` の場所を消す。
remove_out_dir() {
  [ -z "$run_out_dir" ] || rm -rf -- "$run_out_dir"
}

# `run_output` の `結果:` の語を書く。
#
# @returns `結果: ` の後の文の最初の `:` より前(写したログの部分を外す)。`結果:` の行が無ければ `結果無し`
result_word() {
  local word
  word="$(sed -n 's/^結果: //p' <<<"$run_output" | head -n 1 | sed 's/:.*//')"
  printf '%s' "${word:-結果無し}"
}

# `run_output` を判定の語 1 つに読み替えて書く。
#
# @returns `<結果>|<生き残り>+<タイムアウト>|<MISSED の行数>`。件数の行が無ければ 2 つ目は空
mutation_verdict() {
  local counts
  counts="$(sed -n 's/^生き残り: \([0-9]*\) 件 \/ タイムアウト: \([0-9]*\) 件$/\1+\2/p' <<<"$run_output")"
  printf '%s|%s|%s' "$(result_word)" "$counts" "$(grep -c '^MISSED ' <<<"$run_output")"
}

# スクリプトを走らせて `mutation_verdict` の語を書き、出力先を消す。
#
# @param $1 起動するディレクトリ / $2 差分の起点 / $3 以降 スクリプトに足す環境変数(`run_script` と同じ)
# @returns `mutation_verdict` と同じ
verdict_of() {
  run_script "$@"
  mutation_verdict
  remove_out_dir
}

# 空の一時フォルダを `TMPDIR` にしてスクリプトを走らせ、一時フォルダを作らずに終わったかを含めた判定の語を書く。
#
# @param $1 起動するディレクトリ / $2 差分の起点 / $3 `TMPDIR` にする空のフォルダ / $4 以降 スクリプトに足す環境変数
# @returns `<結果>|<出力先有り か 出力先無し>|<走らせた後の TMPDIR の中身の数>`
untouched_verdict() {
  local dir="$1" base="$2" temp_dir="$3" out_line=出力先無し entries
  shift 3
  run_script "$dir" "$base" TMPDIR="$temp_dir" "$@"
  [ -z "$run_out_dir" ] || out_line=出力先有り
  entries="$(find "$temp_dir" -mindepth 1 | wc -l | tr -d ' ')"
  remove_out_dir
  printf '%s|%s|%s' "$(result_word)" "$out_line" "$entries"
}

# スクリプトが `結果:` に出す語と、test-reviewer.md の結果の表の 1 列目の語を比べる。
#
# @returns 表の語が 1 つ以上あり、両方の並びが同じなら `一致`。それ以外は `script=(<スクリプトの語>) md=(<表の語>)`
#          (どちらも重複を除いて C ロケールで並べ、`,` でつなぐ。スクリプトの語は `finish` に渡す文の `(` より前)
result_words_verdict() {
  local script_words md_words
  script_words="$(grep -oE "finish ['\"][^('\"]*" "$script" | sed -E "s/^finish ['\"]//" | LC_ALL=C sort -u | paste -sd, -)"
  md_words="$(awk -v heading="$section_heading" '
    /^## / { section = ($0 == heading); table = 0; next }
    !section { next }
    /^ *\| 結果 \|/ { table = 1; next }
    table && /^ *\|/ {
      cell = $0
      sub(/^ *\| */, "", cell)
      sub(/ *\|.*/, "", cell)
      if (cell !~ /^-+$/) print cell
      next
    }
    { table = 0 }
  ' "$reviewer_md" | LC_ALL=C sort -u | paste -sd, -)"
  local matching=no
  [ -n "$md_words" ] && [ "$script_words" = "$md_words" ] && matching=yes
  [ "$matching" = yes ] && { printf '一致'; return 0; }
  printf 'script=(%s) md=(%s)' "$script_words" "$md_words"
}

# test-reviewer.md「差分の行の変異の観点」の最初の bash のブロックの中身を書く。
#
# @returns ブロックの行を `;` でつないだ 1 行(ブロックが無ければ空)
reviewer_block_line() {
  awk -v heading="$section_heading" '
    /^## / { section = ($0 == heading); next }
    !section || done { next }
    /^```bash$/ { block = 1; next }
    block && /^```$/ { block = 0; done = 1; next }
    block { print }
  ' "$reviewer_md" | paste -sd';' -
}

# 上の環境で cargo と cargo-mutants が走るかを確かめ、走らないほうを書く。
#
# @returns 走らない道具の名前(`cargo` / `cargo-mutants`)。どちらも走れば空
missing_cargo_tool() {
  "${isolated_env[@]}" cargo --version >/dev/null 2>&1 || { printf 'cargo'; return 0; }
  "${isolated_env[@]}" cargo mutants --version >/dev/null 2>&1 || printf 'cargo-mutants'
}

# --- cargo を使わないケース ---

new_repo
main_repo="$repo"
place_crate "$main_repo"
(cd "$main_repo" && commit_all base && printf '%s\n' "$untested_function" >>src/lib.rs && commit_all feat)

empty_temp_dir="$(mktemp -d "$root/tmpdir.XXXX")" || exit 1
report_case '走らせられなかった(起点を受け取っていない)|出力先無し|0' "$(untouched_verdict "$main_repo" "" "$empty_temp_dir")" \
  "起点を渡さなければ、一時フォルダを作らずに「起点を受け取っていない」で終わる"

report_case 0 "$(cd "$main_repo" && "${isolated_env[@]}" bash "$script" >/dev/null 2>&1; printf '%s' "$?")" \
  "R1: 「走らせられなかった」で終わるときもスクリプトの終了コードは 0"

# 期待の語の中のコマンド名を割って書くのは、`missing-temp-dir-cases.sh` がこの行を一時フォルダを作る行に数えないため。
temp_maker='mk''temp'
report_case "走らせられなかった($temp_maker が失敗した)||0" "$(verdict_of "$main_repo" HEAD~1 TMPDIR="$root/no-such-dir")" \
  "一時フォルダを作れない(\`TMPDIR\` が無いディレクトリ)なら「$temp_maker が失敗した」"

mkdir "$root/nogit"
empty_temp_dir="$(mktemp -d "$root/tmpdir.XXXX")" || exit 1
report_case '走らせられなかった(リポジトリのルートが引けない)|出力先無し|0' \
  "$(untouched_verdict "$root/nogit" HEAD~1 "$empty_temp_dir" GIT_CEILING_DIRECTORIES="$root")" \
  "git リポジトリの外から起動したら、一時フォルダを作らずに「リポジトリのルートが引けない」"

report_case '走らせられなかった(git diff no-such-rev HEAD が失敗した)||0' "$(verdict_of "$main_repo" no-such-rev)" \
  "起点が引けない(\`no-such-rev\`)なら「git diff … が失敗した」"

report_case '走らせられなかった(差分が空。起点を確かめる)||0' "$(verdict_of "$main_repo" HEAD)" \
  "起点が HEAD で差分が空なら「差分が空。起点を確かめる」"

new_repo
place_crate "$repo"
(cd "$repo" && commit_all base && printf '# add\n' >README.md && commit_all doc)
report_case '対象外(差分に .rs が無い)||0' "$(verdict_of "$repo" HEAD~1)" "差分に \`.rs\` が無ければ対象外"

run_script "$repo" HEAD~1
report_case 1 "$(grep -cE '^差分: [1-9][0-9]* バイト / \.rs: 0 件$' <<<"$run_output")" \
  "R2: README だけを足した差分の走りは \`差分: <N> バイト / .rs: 0 件\` の行を出す"
remove_out_dir
printf '%s\n' "$untested_function" >>"$repo/src/lib.rs"
report_case '対象外(差分に .rs が無い)||0' "$(verdict_of "$repo" HEAD~1)" \
  "R3: 起点から HEAD までに .rs が無ければ、作業ツリーに .rs の変更があっても対象外"
git -C "$repo" checkout -q -- src/lib.rs

new_repo
place_crate "$repo/k"
(cd "$repo" && commit_all base && printf '%s\n' "$untested_function" >>k/src/lib.rs && commit_all feat)
report_case '対象外(ルートに Cargo.toml が無い)||0' "$(verdict_of "$repo" HEAD~1)" \
  "ルートに Cargo.toml が無ければ(crate は \`k/\` の下)対象外"

new_repo
place_crate "$repo/k"
(cd "$repo" && commit_all base && printf '# add\n' >README.md && commit_all doc)
report_case '対象外(差分に .rs が無い)||0' "$(verdict_of "$repo" HEAD~1)" \
  "R4: 差分に .rs が無く、ルートに Cargo.toml も無ければ「差分に .rs が無い」を返す"

# --- cargo と cargo-mutants を使うケース ---

# cargo と cargo-mutants を使うケースを報告する。`$( )` の中から呼ばない(`cases_failed` が親へ戻らない)。
report_cargo_cases() {
  local no_mutants_path fake_dir
  no_mutants_path="$(path_without cargo-mutants "$root")"
  report_case '走らせられなかった(cargo-mutants が入っていない||0' "$(verdict_of "$main_repo" HEAD~1 PATH="$no_mutants_path")" \
    "cargo-mutants が PATH にも \`CARGO_HOME\` にも無ければ「入っていない」(\`path_without cargo-mutants\`)"
  run_script "$main_repo" HEAD~1 PATH="$no_mutants_path"
  report_case 1 "$(grep -cE '^結果: 走らせられなかった\(cargo-mutants が入っていない: [^)]' <<<"$run_output")" \
    "R5b: 「入っていない」は cargo mutants --version の出力を写す"
  remove_out_dir

  sed -i 's/x > 10/x > 11/' "$main_repo/src/lib.rs"
  report_case '走らせられなかった(--list の終了コード 5||0' "$(verdict_of "$main_repo" HEAD~1)" \
    "作業ツリーが差分と食い違えば「--list の終了コード 5」"
  git -C "$main_repo" checkout -q -- src/lib.rs

  new_repo
  local tested_repo="$repo"
  place_crate "$tested_repo"
  (cd "$tested_repo" && commit_all base &&
    printf '%s\n' "$untested_function" '#[cfg(test)]' \
      'mod u { #[test] fn b() { assert!(super::is_big(11)); assert!(!super::is_big(10)); } }' >>src/lib.rs &&
    commit_all feat &&
    printf '%s\n' '#[cfg(test)]' 'mod w { #[test] fn c() { assert!(!super::is_big(0)); } }' >>src/lib.rs &&
    commit_all test)
  report_case '変異 0 件||0' "$(verdict_of "$tested_repo" HEAD~1)" "テストだけを足した差分は「変異 0 件」"

  # 走りがソースを書いたかを後で見るための印。mtime の粒度に依らないよう、ソースと印を同じ昔の時刻に揃える。
  touch -t 200001010000 "$main_repo/src/lib.rs" "$root/before-run"
  run_script "$main_repo" HEAD~1
  report_case '走らせた|5+0|5' "$(mutation_verdict)" \
    "テストの無い関数を足した差分は、終了コード 2 で生き残りを \`MISSED\` で並べて「走らせた」"
  report_case '変異: 5 件' "$(grep -o '^変異: [0-9]* 件' <<<"$run_output")" "テストの無い関数を足した差分の走りは \`変異: 5 件\` の行を出す"
  local listed=""
  [ -z "$run_out_dir" ] || [ ! -f "$run_out_dir/list.txt" ] || listed="$(wc -l <"$run_out_dir/list.txt" | tr -d ' ')"
  report_case 5 "$listed" "テストの無い関数を足した差分の走りは出力先に 5 行の \`list.txt\` を置く"
  report_case 1 "$(grep -cE '^版: cargo-mutants [0-9]' <<<"$run_output")" \
    "テストの無い関数を足した差分の走りは \`版: cargo-mutants <版>\` の形の行を出す(版の綴りは見ない)"
  report_case 'cargo mutants の終了コード: 2' "$(grep '^cargo mutants の終了コード: ' <<<"$run_output")" \
    "テストの無い関数を足した差分の走りは \`cargo mutants の終了コード: 2\` の行を出す"
  report_case 1 "$(grep -cFx 'MISSED src/lib.rs:4:35: replace > with == in is_big' <<<"$run_output")" \
    "\`MISSED\` の行は \`<ファイル>:<行>:<列>: <変異の文>\`"
  report_case 1 "$(find "$main_repo/src" -name '*.rs' ! -newer "$root/before-run" | wc -l | tr -d ' ')" \
    "作業ツリーのソースを書き換えずに変異を走らせる(走った後に mtime が進んでいない \`.rs\` の数)"
  report_case 0 "$(git -C "$main_repo" status --porcelain | wc -l | tr -d ' ')" \
    "走らせた後、作業ツリーに何も残さない(\`git status --porcelain\` の行数)"
  remove_out_dir

  report_case '走らせた|0+0|0' "$(verdict_of "$tested_repo" HEAD~2)" "変異をすべてテストが落とす差分は、終了コード 0 で「走らせた」"

  new_repo
  place_crate "$repo"
  mkdir "$repo/.cargo"
  printf 'minimum_test_timeout = 1.0\n' >"$repo/.cargo/mutants.toml"
  (cd "$repo" && commit_all base &&
    printf '%s\n' 'pub fn count(n: u32) -> u32 { let mut i = 0; while i < n { i += 1; } i }' '#[cfg(test)]' \
      'mod v { #[test] fn c() { assert_eq!(super::count(3), 3); } }' >>src/lib.rs &&
    commit_all feat)
  report_case '走らせた|0+1|0' "$(verdict_of "$repo" HEAD~1)" "止まらない変異があれば、終了コード 3 でタイムアウトを数えて「走らせた」"

  new_repo
  place_crate "$repo"
  (cd "$repo" && commit_all base && printf '%s\n' "$untested_function" >>src/lib.rs && sed -i 's/, 5)/, 6)/' src/lib.rs &&
    commit_all feat)
  report_case '走らせられなかった(終了コード 4|0+0|0' "$(verdict_of "$repo" HEAD~1)" "変異を入れる前のテストが落ちれば「終了コード 4」"
  run_script "$repo" HEAD~1
  report_case 1 "$(grep -cE '^結果: 走らせられなかった\(終了コード 4: [^)]' <<<"$run_output")" \
    "R5a: 「終了コード 4」は cargo mutants の出力の末尾を写す"
  remove_out_dir

  fake_dir="$root/fake"
  mkdir "$fake_dir"
  cat >"$fake_dir/cargo-mutants" <<'FAKE'
#!/bin/sh
shift
case "$1" in
  --version) echo 'cargo-mutants fake'; exit 0 ;;
  --list) echo 'src/lib.rs:1:1: replace add -> i32 with 0'; exit 0 ;;
esac
[ -n "${FAKE_MUTANTS_MISSED:-}" ] || exit 1
while [ $# -gt 0 ] && [ "$1" != -o ]; do shift; done
[ $# -ge 2 ] || exit 1
mkdir -p "$2/mutants.out" && echo 'src/lib.rs:1:1: replace add -> i32 with 0' >"$2/mutants.out/missed.txt"
exit 2
FAKE
  chmod +x "$fake_dir/cargo-mutants"
  report_case '走らせられなかった(終了コード 1。mutants.out が無い||0' \
    "$(verdict_of "$main_repo" HEAD~1 PATH="$fake_dir:$PATH")" "cargo mutants が mutants.out を作らずに終われば「mutants.out が無い」(偽)"
  report_case '走らせた|1+0|1' "$(verdict_of "$main_repo" HEAD~1 PATH="$fake_dir:$PATH" FAKE_MUTANTS_MISSED=1)" \
    "timeout.txt が無ければタイムアウトは 0 件(偽)"

  report_case '走らせた|5+0|5' \
    "$(verdict_of "$main_repo" HEAD~1 GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=color.ui GIT_CONFIG_VALUE_0=always)" \
    "\`color.ui=always\` でも、テストの無い関数を足した差分の答えは変わらない(\`GIT_CONFIG_COUNT\` で渡す)"

  printf '#!/bin/sh\necho external\n' >"$root/external-diff"
  chmod +x "$root/external-diff"
  report_case '走らせた|5+0|5' \
    "$(verdict_of "$main_repo" HEAD~1 GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=diff.external GIT_CONFIG_VALUE_0="$root/external-diff")" \
    "\`diff.external\` に外部 diff を設定しても、テストの無い関数を足した差分の答えは変わらない"

  report_case '走らせた|5+0|5' "$(verdict_of "$main_repo/src" HEAD~1)" "サブディレクトリ(\`src/\`)から起動しても、テストの無い関数を足した差分の答えは変わらない"

  : >"$root/target-file"
  report_case '走らせた|5+0|5' "$(verdict_of "$main_repo" HEAD~1 CARGO_TARGET_DIR="$root/target-file")" \
    "利用者の \`CARGO_TARGET_DIR\` が書けない場所(ファイル)でも、テストの無い関数を足した差分の答えは変わらない"
}

missing_tool="$(missing_cargo_tool)"
if [ -z "$missing_tool" ]; then
  report_cargo_cases
else
  report_unrunnable 走る "$missing_tool が無い" "diff-line-mutations-cases.sh の cargo を使う行"
fi

# --- test-reviewer.md とスクリプトの食い違い ---

report_case 一致 "$(result_words_verdict)" \
  "スクリプトが \`結果:\` に出す語(\`finish\` に渡す文の \`(\` より前)は、test-reviewer.md の結果の表の 1 列目の語と同じ"

report_case "bash \"\${CLAUDE_PLUGIN_ROOT}/skills/implementation-flow/scripts/diff-line-mutations.sh\" '<差分の起点>'" \
  "$(reviewer_block_line)" "test-reviewer.md「差分の行の変異の観点」の bash のブロックは、スクリプトを呼ぶ 1 行だけ"

report_case "$(sed -nE "s/^ *([0-9|]+)\) finish '走らせた'.*/\\1/p" "$script" | sed 's/|/・/g')" \
  "$(grep -oE '^ *\| 走らせた \| 終了コード [0-9・]+' "$reviewer_md" | sed 's/.*終了コード //')" \
  "R6: 「走らせた」になる cargo mutants の終了コードは、test-reviewer.md の結果の表の「出る形」と同じ"

report_cases_ran "diff-line-mutations-cases.sh の表" "$cases_before"

exit "$cases_failed"

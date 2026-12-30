#!/usr/bin/env bash
#
# `count.sh` の判定表。合成した記録・常時ロード・上限・プラグインを置いた一時ツリーへ `count.sh` を当て、
# `--ratchet` と、`HARNESS_CORE_ROOT` を読む `--unused` / `--shrink` の判定が期待どおりか、受け付けない引数
# （知らない引数・2 つ以上の引数）を拒むことを 1 コマンドで確かめる。
# 指摘の採否の行が、数え方と標準エラーの知らせに効いているかと、`count.sh` が 0 以外で終わったのを「文言が出ない」と読み違えないかも見る。
#
# 使い方: bash harness/records/count-cases.sh
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら判定が変わっている。
#
# 報告の形（`ok   <期待> <ケース名>` / `NG   expected=<期待> got=<実際>  <ケース名>`）は harness-core
# プラグインの判定表と揃えてあるが、走行部はここに自前で持つ。この表は対象リポジトリへも写され、
# そこにはプラグインの `hooks/lib/` が無い（CI もプラグインを読まない）ため。

# fixture の記録へ書くバッククォートは Markdown の字句で、展開させない。
# shellcheck disable=SC2016
set -uo pipefail

records_dir="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)" || exit 1
trap 'rm -rf "${work:?}"' EXIT

repo="$work/repo"
plugin="$work/plugin"
cases_failed=0
cases_reported=0

# 1 件の結果を `ok` / `NG` の 1 行で報告する。食い違えば `cases_failed` を立てる。
#
# @param $1 期待
# @param $2 実際
# @param $3 ケースの名前
report() {
  cases_reported=$((cases_reported + 1))
  if [ "$2" = "$1" ]; then
    printf 'ok   %-8s %s\n' "$1" "$3"
    return 0
  fi
  printf 'NG   expected=%s got=%s  %s\n' "$1" "$2" "$3"
  cases_failed=1
}

# n 行のファイルを書く。
#
# @param $1 パス
# @param $2 行数
write_lines() {
  local path="$1" lines="$2" i
  : >"$path"
  for ((i = 0; i < lines; i++)); do
    printf 'line\n' >>"$path"
  done
}

# frontmatter-cases.txt の 1 件の本文を書く。見出しに crlf / crcrlf がある件は各行の末尾に CR を 1 つ / 2 つ付ける。
#
# @param $1 件の名前
frontmatter_case() {
  awk -v want="$1" '
    /^=== / {
      inside = ($3 == want)
      ending = ""
      if ($4 == "crlf") ending = "\r"
      if ($4 == "crcrlf") ending = "\r\r"
      next
    }
    inside { printf "%s%s\n", $0, ending }
  ' "$records_dir/frontmatter-cases.txt"
}

# frontmatter-cases.txt の件のうち、種別が合うものの名前を 1 行に 1 つ書く。
#
# @param $1 種別（`scoped` / `always`）
frontmatter_case_names() {
  awk -v want="$1" '/^=== / && $2 == want { print $3 }' "$records_dir/frontmatter-cases.txt"
}

# frontmatter-cases.txt の 1 件の本文の行数を書く。
#
# @param $1 件の名前
frontmatter_case_lines() {
  frontmatter_case "$1" | wc -l | tr -d ' '
}

# .claude/rules を置く。
#
# @param $1 置き方（`yes` は ../rules への symlink、`no` は置かない、`other` は別のディレクトリへの symlink、
#           `text` は中身 1 行のテキスト、`file` は実ディレクトリの中に rules/extra.md へのファイル単位の symlink、
#           `copy` は実ディレクトリの中に rules/extra.md と同じ中身の別のファイル）
place_claude_rules() {
  [ "$1" = no ] && return 0
  mkdir -p "$repo/.claude"
  case "$1" in
    yes) ln -s ../rules "$repo/.claude/rules" ;;
    other)
      mkdir -p "$repo/elsewhere"
      ln -s ../elsewhere "$repo/.claude/rules"
      ;;
    text) printf '%s\n' '../rules' >"$repo/.claude/rules" ;;
    file)
      mkdir -p "$repo/.claude/rules"
      ln -s ../../rules/extra.md "$repo/.claude/rules/extra.md"
      ;;
    copy)
      mkdir -p "$repo/.claude/rules"
      cp "$repo/rules/extra.md" "$repo/.claude/rules/extra.md"
      ;;
    *)
      printf 'build_tree: 知らない link の値 %s\n' "$1" >&2
      return 1
      ;;
  esac
}

# 一時ツリーを作り直す。どのケースもここから始める（前のケースのファイルを残さない）。
# 引数は `<名前>=<値>` の形で渡す。agents / rules / cap / records は必ず渡す。他は省くと置かない。
#
# @param agents AGENTS.md の行数（`-` なら置かない）
# @param rules rules/sample.md の行数
# @param cap harness/records/always-loaded-cap に書く値（`-` なら置かない）
# @param records 記録の本数（各記録は `tag-used` の指摘 1 件と `used-skill` の発火 1 回を持つ）
# @param extra rules/extra.md に置く frontmatter-cases.txt の件の名前
# @param link .claude/rules の置き方（place_claude_rules の値）
# @param nested rules/sub/n.md の行数
# @param linked rules/linked.md に置く、rules/ の外のファイルへの symlink の先の行数
# @param rules_link `yes` なら rules/ を、中身を移した別のディレクトリへの symlink にする
build_tree() {
  local agents rules cap records extra="" link=no nested="" linked="" rules_link=no argument i
  for argument in "$@"; do
    case "$argument" in
      agents=*) agents="${argument#agents=}" ;;
      rules=*) rules="${argument#rules=}" ;;
      cap=*) cap="${argument#cap=}" ;;
      records=*) records="${argument#records=}" ;;
      extra=*) extra="${argument#extra=}" ;;
      link=*) link="${argument#link=}" ;;
      nested=*) nested="${argument#nested=}" ;;
      linked=*) linked="${argument#linked=}" ;;
      rules_link=*) rules_link="${argument#rules_link=}" ;;
      *)
        printf 'build_tree: 知らない引数 %s\n' "$argument" >&2
        return 1
        ;;
    esac
  done
  rm -rf "${repo:?}"
  mkdir -p "$repo/rules" "$repo/harness/records"
  cp "$records_dir/count.sh" "$repo/harness/records/count.sh"
  [ "$agents" = "-" ] || write_lines "$repo/AGENTS.md" "$agents"
  write_lines "$repo/rules/sample.md" "$rules"
  [ -z "$extra" ] || frontmatter_case "$extra" >"$repo/rules/extra.md"
  if [ -n "$nested" ]; then
    mkdir -p "$repo/rules/sub"
    write_lines "$repo/rules/sub/n.md" "$nested"
  fi
  if [ -n "$linked" ]; then
    mkdir -p "$repo/shared"
    write_lines "$repo/shared/linked.md" "$linked"
    ln -s ../shared/linked.md "$repo/rules/linked.md"
  fi
  if [ "$rules_link" = yes ]; then
    mv "$repo/rules" "$repo/rules-target"
    ln -s rules-target "$repo/rules"
  fi
  place_claude_rules "$link" || return 1
  [ "$cap" = "-" ] || printf '%s\n' "$cap" >"$repo/harness/records/always-loaded-cap"
  for ((i = 1; i <= records; i++)); do
    printf '%s\n' '- 分類: `tag-used`' '- 出どころ: `レビュー（人）`' '- 発火: `used-skill` 1回' \
      >"$repo/harness/records/pr-$i.md"
  done
}

# HARNESS_CORE_ROOT が指すプラグインの写しを組む。語彙表は `tag-used` と `tag-unused` の 2 つ、
# 装置は発火する `used-skill` と発火しない `idle-skill` / `idle-agent` を持つ。
build_plugin() {
  mkdir -p "$plugin/skills/harness-record/templates" "$plugin/skills/harness-growth" \
    "$plugin/skills/used-skill" "$plugin/skills/idle-skill" "$plugin/agents"
  printf '%s\n' '## 分類の語彙' '' '| 分類 | 意味 |' '| --- | --- |' \
    '| `tag-used` | 使われている |' '| `tag-unused` | 使われていない |' '' '## 層の語彙' \
    >"$plugin/skills/harness-record/templates/record.md"
  write_lines "$plugin/skills/harness-growth/SKILL.md" 3
  printf 'agent\n' >"$plugin/agents/idle-agent.md"
}

# HARNESS_CORE_ROOT を持たない環境で count.sh を走らせる。
run_count() {
  (cd "$repo" && env -u HARNESS_CORE_ROOT bash harness/records/count.sh "$@")
}

# HARNESS_CORE_ROOT を渡して count.sh を走らせる。
#
# @param $1 HARNESS_CORE_ROOT に渡す値
run_count_with_root() {
  local root="$1"
  shift
  (cd "$repo" && HARNESS_CORE_ROOT="$root" bash harness/records/count.sh "$@")
}

# count.sh を走らせ、出力を捨てて終了コードだけを書く。
#
# @param $@ run_count / run_count_with_root とその引数
exit_code_of() {
  "$@" >/dev/null 2>&1
  printf '%s' "$?"
}

# 出力に文言があるかを `present` / `absent` で書く。
#
# @param $1 探す文言（grep の基本正規表現）
# @param $2 出力
presence_of() {
  if printf '%s\n' "$2" | grep -q "$1"; then
    printf 'present'
  else
    printf 'absent'
  fi
}

# コマンドを走らせ、出力（標準エラーも含む）に文言があるかを `present` / `absent` で書く。0 以外で終われば `exit=<終了コード>` を書く。
# 文言が出ないことだけを見るケースはこれを使う。count.sh が落ちて何も出さないのを `absent` と読まないため。
#
# @param $1 探す文言（grep の基本正規表現）
# @param $2.. 走らせるコマンドとその引数
presence_in_run() {
  local wanted="$1" output status
  shift
  output="$("$@" 2>&1)"
  status=$?
  if [ "$status" -ne 0 ]; then
    printf 'exit=%s' "$status"
    return 0
  fi
  presence_of "$wanted" "$output"
}

# 指摘 1 件の行を書く。見出しは書かない。
#
# @param $1 `分類` の値（バッククォートも含めて渡す）
# @param $2 `出どころ` の値（バッククォートは付けずに渡す）
# @param $3 採否の行（省くと書かない）
finding() {
  printf '%s\n' "- 分類: $1" "- 出どころ: \`$2\`"
  [ "$#" -lt 3 ] || printf '%s\n' "$3"
}

# 引数なしの表から、分類 1 つの `再発/すり抜け/通算` を書く。表にその分類の行が無ければ何も書かない。
#
# @param $1 分類
counts_of() {
  run_count 2>/dev/null | awk -v want="$1" '$5 == want { print $1 "/" $2 "/" $3 }'
}

# 標準エラーの出力から、`<記録名>:<行番号>:<その行>` の部分を ` | ` で 1 行につないで書く。
#
# @param $1 標準エラーの出力
reported_lines_of() {
  printf '%s\n' "$1" | grep -oE 'pr-[0-9]+\.md:[0-9]+:.*' | awk '{ printf "%s%s", (NR > 1 ? " | " : ""), $0 }'
}

# 人の指摘 6 件を持つ記録 1 本のツリーを組む。採否は、語彙どおりの 2 件・行なしの 1 件・知らない綴りの 3 件。
build_unknown_dispositions_tree() {
  build_tree agents=2 rules=3 cap=5 records=0
  {
    finding '`tag-used`' 'レビュー（人）' '- 採否: `採用`'
    finding '`tag-used`' 'レビュー（人）' '- 採否: `不採用`'
    finding '`tag-used`' 'レビュー（人）'
    finding '`tag-used`' 'レビュー（人）' '- 採否: `保留`'
    finding '`tag-used`' 'レビュー（人）' '- 採否: `不採用`（補足）'
    finding '`tag-used`' 'レビュー（人）' '- 採否:'
  } >"$repo/harness/records/pr-1.md"
}

# 同じ分類の `不採用` の指摘を 1 件ずつ持つ記録 11 本のツリーを組む。
build_rejected_only_tree() {
  local i
  build_tree agents=2 rules=3 cap=5 records=0
  for ((i = 1; i <= 11; i++)); do
    finding '`tag-used`' 'レビュー（人）' '- 採否: `不採用`' >"$repo/harness/records/pr-$i.md"
  done
}

# 語彙どおりの採否を綴りを変えて 7 件持つ記録と、知らない採否を 1 件持つ記録の、2 本のツリーを組む。
build_disposition_spellings_tree() {
  local disposition
  build_tree agents=2 rules=3 cap=5 records=0
  for disposition in '`採用`' '採用' '`不採用`' '不採用' '`誤検知`' '誤検知' '`誤検知` '; do
    finding '`tag-used`' 'レビュー（人）' "- 採否: $disposition"
  done >"$repo/harness/records/pr-1.md"
  finding '`tag-used`' 'レビュー（人）' '- 採否: `保留`' >"$repo/harness/records/pr-2.md"
}

# `--shrink` の 1（効いている対策）の節だけを書く。
proven_section() {
  run_count_with_root "$plugin" --shrink 2>/dev/null | sed -n '/^1\. /,/^2\. /p'
}

build_plugin

printf '%s\n' "--ratchet の終了コード"

build_tree agents=2 rules=3 cap=5 records=1
report 0 "$(exit_code_of run_count --ratchet)" "実測が cap と同じなら --ratchet は exit 0（HARNESS_CORE_ROOT 無し）"

build_tree agents=- rules=3 cap=3 records=1
report 0 "$(exit_code_of run_count --ratchet)" "AGENTS.md が無ければ rules/ だけを数え、それが cap と同じなら exit 0"

build_tree agents=2 rules=3 cap=5 records=1
table_output="$(run_count)"
table_status=$?
table_got="$table_status"
printf '%s\n' "$table_output" | grep -q '^再発  すり抜け' || table_got="exit=${table_status}(表が無い)"
report 0 "$table_got" "引数なしは HARNESS_CORE_ROOT 無しで表を出して exit 0"

build_tree agents=2 rules=3 cap=4 records=1
report 1 "$(exit_code_of run_count --ratchet)" "常時ロードが cap を超えていれば落ちる"

build_tree agents=2 rules=3 cap=6 records=1
report 1 "$(exit_code_of run_count --ratchet)" "常時ロードが cap を下回っていれば落ちる"

build_tree agents=2 rules=3 cap=- records=1
report 2 "$(exit_code_of run_count --ratchet)" "always-loaded-cap が無ければ exit 2"

build_tree agents=2 rules=3 cap=4 records=0
report 1 "$(exit_code_of run_count --ratchet)" "記録が 0 本でも cap を見る"

build_tree agents=2 rules=3 cap=abc records=1
report 2 "$(exit_code_of run_count --ratchet)" "always-loaded-cap が整数でなければ exit 2"

build_tree agents=2 rules=3 cap=3 records=1
report 1 "$(exit_code_of run_count --ratchet)" "AGENTS.md の行数も数える"

printf '\n%s\n' "--ratchet の文言"

build_tree agents=2 rules=3 cap=4 records=1
report present "$(presence_of '削る' "$(run_count --ratchet 2>&1)")" "超過の文言は削る側を言う"

build_tree agents=2 rules=3 cap=6 records=1
under_output="$(run_count --ratchet 2>&1)"
under_got="$(presence_of 'always-loaded-cap' "$under_output")"
[ "$(presence_of '下げる' "$under_output")" = present ] || under_got=absent
report present "$under_got" "下回りの文言は cap を実測値へ下げると言う"

printf '\n%s\n' "paths: を持つ規約と .claude/rules"

build_tree agents=2 rules=3 nested=4 cap=5 records=1
report 1 "$(exit_code_of run_count --ratchet)" "rules/ の下のフォルダの .md も常時ロードに数える"

build_tree agents=2 rules=3 rules_link=yes cap=5 records=1
report 0 "$(exit_code_of run_count --ratchet)" "rules/ 自体が symlink でも、その先の .md を常時ロードに数える"

build_tree agents=2 rules=3 linked=4 cap=9 records=1
report 0 "$(exit_code_of run_count --ratchet)" "rules/ の下の symlink の .md も常時ロードに数える"

for name in $(frontmatter_case_names scoped); do
  build_tree agents=2 rules=3 extra="$name" link=yes cap=5 records=1
  report 0 "$(exit_code_of run_count --ratchet)" "frontmatter $name の paths: を持つ規約は常時ロードに数えない"
done

for name in $(frontmatter_case_names always); do
  build_tree agents=2 rules=3 extra="$name" link=yes cap=$((5 + $(frontmatter_case_lines "$name"))) records=1
  report 0 "$(exit_code_of run_count --ratchet)" "frontmatter $name の規約は paths: で絞らないので常時ロードに数える"
done

# paths: を持つ規約まで数えた値を cap に置き、数え方ではなく .claude/rules の照合で落ちることを見る
scoped_lines="$(frontmatter_case_lines list)"
all_counted=$((5 + scoped_lines))

build_tree agents=2 rules=3 extra=list link=no cap="$all_counted" records=1
report 2 "$(exit_code_of run_count --ratchet)" "paths: を持つ規約があるのに .claude/rules が無ければ exit 2"

build_tree agents=2 rules=3 extra=list link=other cap="$all_counted" records=1
report 2 "$(exit_code_of run_count --ratchet)" ".claude/rules が rules/ ではないディレクトリを指していれば exit 2"

build_tree agents=2 rules=3 extra=list link=text cap="$all_counted" records=1
report 2 "$(exit_code_of run_count --ratchet)" ".claude/rules が中身 1 行のテキストなら exit 2"

build_tree agents=2 rules=3 extra=list link=copy cap=5 records=1
report 2 "$(exit_code_of run_count --ratchet)" \
  ".claude/rules の下に paths: を持つ規約と同じ名前・同じ中身の別のファイルがあるだけなら exit 2"

build_tree agents=2 rules=3 extra=list link=file cap=5 records=1
report 0 "$(exit_code_of run_count --ratchet)" \
  ".claude/rules が実ディレクトリでも、paths: を持つ規約へのファイル単位の symlink があれば exit 0"

build_tree agents=2 rules=3 extra=list link=no cap="$all_counted" records=1
report present "$(presence_of '\.claude/rules' "$(run_count --ratchet 2>&1)")" "exit 2 の文言は .claude/rules を名指す"

printf '\n%s\n' "HARNESS_CORE_ROOT を読む --unused / --shrink"

build_tree agents=2 rules=3 cap=5 records=1
report 2 "$(exit_code_of run_count --unused)" "--unused は HARNESS_CORE_ROOT が無ければ落ちる"

build_tree agents=2 rules=3 cap=5 records=1
report 2 "$(exit_code_of run_count_with_root "" --shrink)" "--shrink は HARNESS_CORE_ROOT が空なら落ちる"

# 語彙表にあって記録に無い `tag-unused` だけが出て、記録に出ている `tag-used` は出ない
build_tree agents=2 rules=3 cap=5 records=1
unused_output="$(run_count_with_root "$plugin" --unused 2>&1)"
unused_got="$(presence_of 'tag-unused' "$unused_output")"
[ "$(presence_of 'tag-used' "$unused_output")" = absent ] || unused_got="present(tag-used も出た)"
report present "$unused_got" "語彙表にあって記録に無い分類を出す"

# run_count_with_root は対象のツリーのルートで走らせるので、そこからの相対パスで渡す
build_tree agents=2 rules=3 cap=5 records=1
report 0 "$(exit_code_of run_count_with_root ../plugin --unused)" "HARNESS_CORE_ROOT が相対パスでも --unused は exit 0"

build_tree agents=2 rules=3 cap=5 records=1
report present "$(presence_of '/ 5 行' "$(run_count_with_root "$plugin" --shrink 2>&1)")" "--shrink は cap を分母に出す"

build_tree agents=2 rules=3 cap=1 records=1
report present "$(presence_of 'rules/ .* / 1 行 ← 超過' "$(run_count_with_root "$plugin" --shrink 2>&1)")" \
  "--shrink は常時ロードの行数が cap を超えていれば、その行に超過の印を添える"

build_tree agents=2 rules=3 cap=5 records=1
report absent "$(presence_in_run 'rules/ .* 行 ← 超過' run_count_with_root "$plugin" --shrink)" \
  "--shrink は常時ロードの行数が cap ちょうどなら、超過の印を添えない"

build_tree agents=2 rules=3 extra=list link=yes cap=5 records=1
shrink_section="$(run_count_with_root "$plugin" --shrink 2>&1 | sed -n '/^3\. /,/^4\. /p')"
report present "$(presence_of "paths 付きの rules/ *${scoped_lines} 行" "$shrink_section")" \
  "--shrink の 3 は paths: を持つ rules/ の行数を別の行に出す"

# 退役候補の見出しより後に、発火 0 の装置だけが並ぶ
build_tree agents=2 rules=3 cap=5 records=10
candidates="$(run_count_with_root "$plugin" --shrink 2>&1 | sed -n '/退役候補/,$p' | sed '1d')"
retire_got=absent
idle_listed="$(presence_of 'idle-skill' "$candidates")$(presence_of 'idle-agent' "$candidates")"
[ "$idle_listed" = presentpresent ] && retire_got=present
[ "$(presence_of 'used-skill' "$candidates")" = absent ] || retire_got="present(used-skill も出た)"
report present "$retire_got" "発火 0 の装置を退役候補に出す"

printf '\n%s\n' "指摘の採否"

build_tree agents=2 rules=3 cap=5 records=0
{
  finding '`tag-used`' 'レビュー（人）' '- 採否: `採用`'
  finding '`tag-used`' 'レビュー（人）' '- 採否: `不採用`'
} >"$repo/harness/records/pr-1.md"
report 1/1/2 "$(counts_of tag-used)" "人の指摘の 不採用 は再発とすり抜けに数えず、通算には数える"

build_tree agents=2 rules=3 cap=5 records=0
{
  finding '`tag-used`' 'レビュー（bot）' '- 採否: `採用`'
  finding '`tag-used`' 'レビュー（bot）' '- 採否: `誤検知`'
} >"$repo/harness/records/pr-1.md"
report 1/1/2 "$(counts_of tag-used)" "bot の指摘の 誤検知 は再発とすり抜けに数えず、通算には数える"

build_tree agents=2 rules=3 cap=5 records=0
{
  finding '`tag-used`' 'レビュー（code-reviewer）' '- 採否: `採用`'
  finding '`tag-used`' 'レビュー（code-reviewer）' '- 採否: `不採用`'
} >"$repo/harness/records/pr-1.md"
report 1/0/2 "$(counts_of tag-used)" "サブエージェントの指摘の 不採用 も再発に数えない"

build_tree agents=2 rules=3 cap=5 records=0
{
  finding '`tag-used`' 'レビュー（人）' '- 採否: `不採用`'
  finding '`tag-used`' 'レビュー（人）'
} >"$repo/harness/records/pr-1.md"
report 1/1/2 "$(counts_of tag-used)" "採否の行が無い指摘は、直前の指摘が 不採用 でも数える"

build_rejected_only_tree
printf '%s\n' '- 対策済: `tag-used` 層=hook at pr-1' >>"$repo/harness/records/pr-1.md"
report present "$(presence_of 'tag-used' "$(proven_section)")" \
  "介入の後が 不採用 だけで 10 本続いた分類は、--shrink の 1 に出る"

build_unknown_dispositions_tree
report 'pr-1.md:11:- 採否: `保留` | pr-1.md:14:- 採否: `不採用`（補足） | pr-1.md:17:- 採否:' \
  "$(reported_lines_of "$(run_count 2>&1 >/dev/null)")" \
  "知らない採否だけを、記録名・行番号・その行で標準エラーに出す"

build_unknown_dispositions_tree
report 5/5/6 "$(counts_of tag-used)" "知らない採否の指摘は数える"

build_tree agents=2 rules=3 cap=5 records=0
{
  finding '`tag-used`' 'レビュー（人）'
  finding 'なし' 'レビュー（人）' '- 採否: `不採用`'
} >"$repo/harness/records/pr-1.md"
report 1/1/1 "$(counts_of tag-used)" "バッククォートの無い 分類: なし の 不採用 は、前の指摘を除かない"

build_rejected_only_tree
report absent "$(presence_in_run 'tag-used' proven_section)" \
  "未介入で 不採用 だけの分類は、記録が 10 本以上でも --shrink の 1 に出ない"

build_tree agents=2 rules=3 cap=5 records=0
{
  finding '`tag-used`' 'レビュー（人）' '- 採否: `採用`'
  finding '`tag-used`' 'レビュー（人）' '- 採否: 不採用'
} >"$repo/harness/records/pr-1.md"
report 1/1/2 "$(counts_of tag-used)" "バッククォートの無い 採否: 不採用 も再発に数えない"

build_tree agents=2 rules=3 cap=5 records=0
finding '`tag-used`' 'レビュー（人）' '- 採否: `保留`' >"$repo/harness/records/pr-1.md"
report 'pr-1.md:3:- 採否: `保留`' \
  "$(reported_lines_of "$(run_count_with_root "$plugin" --shrink 2>&1 >/dev/null)")" \
  "--shrink も、知らない採否を標準エラーに出す"

build_tree agents=2 rules=3 cap=5 records=0
{
  finding '`tag-used`' 'レビュー（人）'
  printf '%s\n' '## 手戻り' '- 採否: `不採用`'
} >"$repo/harness/records/pr-1.md"
report 1/1/1 "$(counts_of tag-used)" "指摘の後の見出しより下にある採否の行は、前の指摘に当てない"

build_tree agents=2 rules=3 cap=5 records=0
{
  finding '`tag-used`' 'レビュー（人）'
  printf '%s\n' '### 次の指摘' '- 採否: `不採用`'
} >"$repo/harness/records/pr-1.md"
report 1/1/1 "$(counts_of tag-used)" "### の見出しより下にある採否の行も、前の指摘に当てない"

build_disposition_spellings_tree
report 3/3/8 "$(counts_of tag-used)" "不採用 と 誤検知 は、バッククォートの有無・行末の空白によらず再発に数えない"

build_disposition_spellings_tree
report 'pr-2.md:3:- 採否: `保留`' "$(reported_lines_of "$(run_count 2>&1 >/dev/null)")" \
  "語彙どおりの綴りは知らせず、2 本目の記録の行番号はその記録の中で数える"

build_tree agents=2 rules=3 cap=5 records=0
finding '`tag-used`' 'レビュー（人）' '- 採否： `不採用`' >"$repo/harness/records/pr-1.md"
report 'pr-1.md:3:- 採否： `不採用`' "$(reported_lines_of "$(run_count 2>&1 >/dev/null)")" \
  "コロンが全角の採否の行も標準エラーに出す"

build_unknown_dispositions_tree
report 0 "$(exit_code_of run_count)" "知らない採否があっても、引数なしは exit 0"

build_unknown_dispositions_tree
report 0 "$(exit_code_of run_count_with_root "$plugin" --shrink)" "知らない採否があっても、--shrink は exit 0"

build_unknown_dispositions_tree
unused_stderr="$(run_count_with_root "$plugin" --unused 2>&1 >/dev/null)"
unused_status=$?
report 'exit=0 stderr=' "exit=$unused_status stderr=$unused_stderr" "--unused は、知らない採否を標準エラーに出さない"

build_tree agents=2 rules=3 cap=5 records=0
{
  finding '`tag-used`' 'レビュー（code-reviewer）'
  for source in 'レビュー' 'レビュー（人間）' 'レビュー（human）' 'レビュー（オーナー）' 'レビュー（owner）' 'レビュー（Copilot）'; do
    finding '`tag-used`' "$source"
  done
} >"$repo/harness/records/pr-1.md"
report 7/6/7 "$(counts_of tag-used)" "語彙を決める前の綴りの、人・bot の出どころもすり抜けに数える"

build_tree agents=2 rules=3 cap=5 records=0
{
  finding '`tag-used`' 'レビュー（人）'
  printf '%s\n' '- 分類: `tag-used`'
} >"$repo/harness/records/pr-1.md"
report 1/1/1 "$(counts_of tag-used)" "出どころの行が無い分類の行は数えない"

build_tree agents=2 rules=3 cap=5 records=0
{
  finding '`tag-used`' 'レビュー（人）'
  finding '`tag-used-more`' 'レビュー（人）'
} >"$repo/harness/records/pr-1.md"
report 1/1/1 "$(counts_of tag-used)" "名前の前半が同じ別の分類は数えない"

build_tree agents=2 rules=3 cap=5 records=0
{
  finding '`tag-used`' 'レビュー（人）' '- 採否: `採用`'
  printf '%s\n' '- 対策済: `tag-used` 層=hook at pr-1'
} >"$repo/harness/records/pr-1.md"
finding '`tag-used`' 'レビュー（人）' '- 採否: `不採用`' >"$repo/harness/records/pr-2.md"
report 0/0/2 "$(counts_of tag-used)" "通算は、介入より前の指摘と、介入より後の 不採用 も数える"

printf '\n%s\n' "引数の検査"

build_tree agents=2 rules=3 cap=5 records=1
report 2 "$(exit_code_of run_count --ratchit)" "受け付けない引数（打ち間違えた --ratchet）は exit 2"

build_tree agents=2 rules=3 cap=5 records=1
report 2 "$(exit_code_of run_count --ratchet extra)" "--ratchet の後ろに引数が続けば、実測が cap と同じでも exit 2"

build_tree agents=2 rules=3 cap=5 records=1
report 2 "$(exit_code_of run_count "")" "空文字の引数は引数なしと見なさず exit 2"

build_tree agents=2 rules=3 cap=5 records=1
report present "$(presence_of 'count.sh --ratchet' "$(run_count --ratchit 2>&1 >/dev/null)")" "受け付けない引数のときは標準エラーへ使い方を出す"

build_tree agents=2 rules=3 cap=5 records=1
report present "$(presence_of '「」' "$(run_count "" 2>&1 >/dev/null)")" "空文字の引数も括って標準エラーへ出す"

build_tree agents=2 rules=3 cap=5 records=1
two_arguments_stderr="$(run_count --ratchet extra 2>&1 >/dev/null)"
report presentpresent "$(presence_of '「--ratchet」' "$two_arguments_stderr")$(presence_of '「extra」' "$two_arguments_stderr")" "引数が 2 つ以上のときは、受け付けない引数としてすべてを括って標準エラーへ出す"

printf '\n%s\n' "count.sh の失敗の読み取り"

build_tree agents=2 rules=3 cap=5 records=1
printf 'exit 7\n' >"$repo/harness/records/count.sh"
report exit=7 "$(presence_in_run 'tag-used' proven_section)" "count.sh が落ちたとき、文言が出ないことを absent と読まない"

if [ "$cases_reported" -eq 0 ]; then
  printf 'NG   count-cases のケースが 1 件も走っていない\n'
  exit 1
fi

exit "$cases_failed"

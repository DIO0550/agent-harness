#!/usr/bin/env bash
#
# `scaffold/templates/` と `library/common/` の写しが、agent-harness の原本と食い違っていないかの判定表。
# あわせて、対象リポジトリへ書き出す範囲（各スタックの rules を含む）に agent-harness・移植元の固有の綴りが
# 残っていないかを数え、規約の frontmatter の `paths:` の並びと、規約の節への名指しが節の移った先を指しているか
# （`moved_section_reference_count.py`）を見る。規約のファイルへの名指しが実在する規約を指すか
# （`unresolved_rule_references.py`）も見る。プラグインのスキル・エージェント・フック（判定表の `*-cases.*` を除く）に、
# 他リポジトリの固有名（design-composer・tightrope・d-market）と PR 番号が残っていないかも数える
# （PR 番号は、templates と各スタックの rules・githooks でも数える）。
# プラグインのスキル・エージェントがインラインコードで名指すスクリプト名が
# agent-harness に実在するかも数える。`harness-init` が検出するパッケージマネージャと、スタックから決まる
# 道具（cargo・Maven・Gradle・SwiftPM）に、`release-age.md` の表の行があるかも見る。Issue フォームの `flow:*` が
# implementation-flow の「作業の種類」の表と 1 対 1 で合うか（`issue_form_label_mismatches.py`）も見る。
#
# 規約は観点ごとのフォルダ `rules/<観点>/` に、規範の `.md` と判例の `case-law.md` を並べて置く。library の `case-law.md` は
# 対象リポジトリへ書き出す空の枠で、判例を持たない。library の `common` 以外のスタックは、`rules/<スタック>/` に
# 規範 `<スタック>.md` と枠 `case-law.md` の 2 本だけを持つことを見る（スタックを足したときの枠の書き落としは
# `check-library` では見つからない）。各観点の `case-law.md` が自分だけを `paths:` に持つこと・library の枠が
# 枠の見出しだけを持つこと・プラグインが判例の置き場を `harness/case-law` / `common/case-law` で名指していないこと・
# プラグインが名指す枠の見出しがあることを見る。
#
# 照合する共通の規約は、`library/common/stack.json` の `rules` と agent-harness の `rules/` の下の `.md` を合わせたもの
# （`rules/` からの相対パス）。片方だけから作ると、agent-harness に足して library と stack.json の両方へ写し忘れた規約が
# 照合から漏れる。
#
# 使い方: bash plugins/harness-core/scaffold/lib/drift-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら写しと原本がずれている。
#
# 照合から外すもの: `harness/githooks/pre-push` と `README.md`（agent-harness はプラグインの判定表を足すので別物）、
# `.claude/settings.json`（agent-harness はディレクトリをソースにする）、`case-law.md`（agent-harness は自分の判例を
# 育て、library は空の枠のまま）、`always-loaded-cap`（リポジトリごとの値）、`AGENTS.md`。
#
# 報告は `hooks/lib/case-table.sh` の `report_case`。stack.json と frontmatter の読み取りと、規約のファイルと節への名指し・
# `release-age.md`・Issue フォームの照合に python3 を使う。

# grep の式の中のバッククォートは Markdown の字句で、展開させない。
# shellcheck disable=SC2016
set -uo pipefail

lib_dir="$(cd "$(dirname "$0")" && pwd)"
source "$lib_dir/../../hooks/lib/case-table.sh" || exit 1
plugin_root="$(cd "$lib_dir/../.." && pwd)"
repo_root="$(cd "$plugin_root/../.." && pwd)"
templates="$plugin_root/scaffold/templates"
library="$plugin_root/library/common"
moved_section_reference_count="$lib_dir/moved_section_reference_count.py"
unresolved_rule_references="$lib_dir/unresolved_rule_references.py"
issue_form_label_mismatches="$lib_dir/issue_form_label_mismatches.py"
work="$(mktemp -d)" || exit 1
trap 'rm -rf "${work:?}"' EXIT

# 2 つのファイルが同一かを `same` / `differs` / `missing` で書く。
#
# @param $1 原本
# @param $2 写し
sameness_of() {
  local either_missing=false
  { [ ! -f "$1" ] || [ ! -f "$2" ]; } && either_missing=true
  if [ "$either_missing" = true ]; then
    printf 'missing'
    return 0
  fi

  if cmp -s "$1" "$2"; then
    printf 'same'
    return 0
  fi

  printf 'differs'
}

# 照合する共通の規約の `rules/` からの相対パスを、`case-law.md` と重複を除いて 1 行に 1 つ書く。
rule_names_to_compare() {
  {
    python3 -c 'import json, sys; print("\n".join(json.load(open(sys.argv[1], encoding="utf-8"))["rules"]))' \
      "$library/stack.json"
    (cd "$repo_root/rules" && find . -name '*.md' -type f | sed 's|^\./||')
  } | grep -v '\(^\|/\)case-law\.md$' | sort -u
}

# 規約の frontmatter の `paths:` に並ぶ glob を、書かれた順に `,` で繋いで書く。ファイルが無ければ `missing`、
# `paths:` が無いか空なら `none`。
#
# @param $1 規約のパス
paths_of() {
  [ -f "$1" ] || {
    printf 'missing'
    return 0
  }
  python3 -c '
import sys

lines = [line.rstrip("\r") for line in open(sys.argv[1], encoding="utf-8").read().split("\n")]
globs = []
listing = False
for line in lines[1:] if lines[0] == "---" else []:
    if line == "---":
        break
    if line.startswith("paths:"):
        inline = line[len("paths:"):].strip(" \t[]")
        globs += [item.strip(" \t\"'"'"'") for item in inline.split(",") if item.strip()]
        listing = True
        continue
    item = line.strip(" \t")
    continues_paths_list = listing and item.startswith("- ")
    if continues_paths_list:
        globs.append(item[2:].strip(" \t\"'"'"'"))
        continue
    if line[:1] not in ("", " ", "\t"):
        listing = False
print(",".join(globs) or "none")
' "$1" 2>&1
}

cases_before=$cases_reported

for path in \
  harness/records/count.sh \
  harness/records/count-cases.sh \
  harness/records/frontmatter-cases.txt \
  harness/records/README.md \
  harness/githooks/set-hooks-path.sh \
  .github/scripts/check-first-stage-tests.sh \
  .github/scripts/check-first-stage-tests-cases.sh \
  .github/scripts/check-pr-closing-issue.sh \
  .github/scripts/check-pr-closing-issue-cases.sh \
  .github/scripts/comment-duplicate-issue-pr.sh \
  .github/scripts/comment-duplicate-issue-pr-cases.sh \
  .github/workflows/pr-closing-issue.yml \
  .github/workflows/harness.yml \
  .github/ISSUE_TEMPLATE/bugfix.yml \
  .github/ISSUE_TEMPLATE/epic.yml \
  .github/ISSUE_TEMPLATE/feature.yml \
  .github/ISSUE_TEMPLATE/investigation.yml \
  .github/ISSUE_TEMPLATE/perf.yml \
  .github/ISSUE_TEMPLATE/refactor.yml; do
  report_case same "$(sameness_of "$repo_root/$path" "$templates/$path")" "scaffold/templates/$path は agent-harness の $path と同一"
done

while IFS= read -r name; do
  report_case same "$(sameness_of "$repo_root/rules/$name" "$library/rules/$name")" "library/common/rules/$name は agent-harness の rules/$name と同一"
done < <(rule_names_to_compare)

report_case '**/*test*,**/*test*/**,**/*spec*,**/*spec*/**,**/*-cases.*' "$(paths_of "$repo_root/rules/testing/testing.md")" \
  "rules/testing/testing.md の paths の並びが、言語に依らない「テストらしい名前」の 5 本と一致する"
report_case 'rules/**,harness/records/**,AGENTS.md,CLAUDE.md' "$(paths_of "$repo_root/rules/process/rule-upkeep.md")" \
  "rules/process/rule-upkeep.md の paths の並びが、規約・記録の 4 本と一致する"
report_case '**/src/**,**/Sources/**,**/lib/**,**/libs/**,**/domain*/**,**/feature*/**,**/service*/**,**/adapter*/**,**/infra*/**' \
  "$(paths_of "$repo_root/rules/structure/structure.md")" \
  "rules/structure/structure.md の paths の並びが、言語に依らない「ソース・層・機能のフォルダらしい名前」の 9 本と一致する"
report_case '**/package.json,**/pnpm-workspace.yaml,**/.npmrc,**/.yarnrc.yml,**/bunfig.toml,**/Cargo.toml,**/.cargo/config.toml,**/.cargo/config,**/rust-toolchain.toml,**/rust-toolchain,**/pom.xml,**/*.gradle,**/*.gradle.kts,**/libs.versions.toml,**/Package.swift,**/.github/dependabot.yml' \
  "$(paths_of "$repo_root/rules/process/dependencies.md")" \
  "rules/process/dependencies.md の paths の並びが、依存の宣言と取り込みの設定の 16 本と一致する"
report_case '**/.github/workflows/**,**/action.yml,**/action.yaml' "$(paths_of "$repo_root/rules/process/github-actions.md")" \
  "rules/process/github-actions.md の paths の並びが、ワークフローと action の定義の 3 本と一致する"
report_case '**/migrations/**,**/db/migration/**,**/db/migrate/**,**/db/changelog/**,**/alembic/versions/**,**/db/schema.*,**/db/schema/**,**/schema.sql,**/db/structure.sql,**/*.prisma' \
  "$(paths_of "$repo_root/rules/structure/entity-identity.md")" \
  "rules/structure/entity-identity.md の paths の並びが、スキーマとマイグレーションの定義の 10 本と一致する"

# `detect.py` の `Lockfiles` が返すパッケージマネージャと、スタックから決まる道具（cargo・Maven・Gradle・SwiftPM）のうち、
# `release-age.md` の表の 1 列目に無いものを `,` で繋いで書く。すべてあれば `none`、`release-age.md` が無ければ `missing`。
tools_without_release_age_row() {
  local release_age="$plugin_root/skills/harness-init/release-age.md"
  [ -f "$release_age" ] || {
    printf 'missing'
    return 0
  }
  python3 -c '
import re
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
from detect import Lockfiles

stack_tools = {"cargo", "Maven", "Gradle", "SwiftPM"}
text = open(sys.argv[2], encoding="utf-8").read()
rows = [line for line in text.split("\n") if line.startswith("| `")]
listed = {name for row in rows for name in re.findall(r"`([^`]+)`", row.split("|")[1])}
print(",".join(sorted((set(Lockfiles.values()) | stack_tools) - listed)) or "none")
' "$plugin_root/scaffold" "$release_age" 2>&1
}

report_case none "$(tools_without_release_age_row)" \
  "harness-init が検出するパッケージマネージャとスタックから決まる道具は、どれも release-age.md の表に行がある"

# 「作業の種類」の表（`flow:feature` と `flow:perf` の 2 行）と、それに合うフォーム（`feature.yml`・`perf.yml` と、`flow:*` の無い
# `epic.yml`）を一時ディレクトリに置き、ファイルを 1 つ差し替えてから `issue_form_label_mismatches.py` の出力を書く。
# 一時ディレクトリを作れなければ、呼んだサブシェルを 1 で終える。
#
# @param $1 差し替えるファイル（`SKILL.md` か `forms/<フォーム>`）
# @param $2 差し替える中身。空ならファイルを消す
form_label_mismatches_in_fixture() {
  local fixture
  fixture="$(mktemp -d "$work/forms.XXXXXX")" || exit 1
  mkdir "$fixture/forms"
  printf '%s\n' '| `flow:feature` | [`feature.md`](feature.md) | 3 |' '| `flow:perf` | [`perf.md`](perf.md) | 1 |' >"$fixture/SKILL.md"
  printf '%s\n' 'labels:' '  - flow:feature' 'body:' >"$fixture/forms/feature.yml"
  printf '%s\n' 'labels:' '  - flow:perf' 'body:' >"$fixture/forms/perf.yml"
  printf '%s\n' 'labels:' '  - epic' 'body:' >"$fixture/forms/epic.yml"
  if [ -n "$2" ]; then
    printf '%s\n' "$2" >"$fixture/$1"
  else
    rm "$fixture/$1"
  fi
  python3 "$issue_form_label_mismatches" "$fixture/SKILL.md" "$fixture/forms" 2>&1
}

report_case none "$(form_label_mismatches_in_fixture forms/perf.yml $'labels:\n  - slow\n  - flow:perf\nbody:\n  - flow:feature')" \
  "種類の表と 1 対 1 で合うフォームは、flow:* でないラベルと labels の外の flow:* があっても食い違いに数えない"
report_case 'perf.yml=flow:feature' "$(form_label_mismatches_in_fixture forms/perf.yml $'labels:\n  - flow:feature\nbody:')" \
  "フォームに別の種類の flow:* が付いていたら食い違い"
report_case 'perf.yml=none' "$(form_label_mismatches_in_fixture forms/perf.yml $'labels:\n  - slow\nbody:')" \
  "種類のフォームに flow:* が無ければ食い違い"
report_case 'perf.yml=flow:perf flow:feature' "$(form_label_mismatches_in_fixture forms/perf.yml $'labels:\n  - flow:perf\n  - flow:feature\nbody:')" \
  "種類のフォームに flow:* が 2 つ付いていたら食い違い"
report_case 'perf.yml=missing' "$(form_label_mismatches_in_fixture forms/perf.yml '')" \
  "種類の表の行に対応するフォームが無ければ食い違い"
report_case 'epic.yml=flow:feature' "$(form_label_mismatches_in_fixture forms/epic.yml $'labels: [epic, "flow:feature"]\nbody:')" \
  "種類の表に無いフォームに flow:* が付いていたら、labels を [..] で書いていても食い違い"
report_case 'perf.yml=none' "$(form_label_mismatches_in_fixture forms/perf.yml $'labels:\n  - workflow:perf\nbody:')" \
  "flow: を途中に含むだけのラベルは、種類のラベルに数えない"
report_case 'feature.yml=flow:feature,perf.yml=flow:perf' "$(form_label_mismatches_in_fixture SKILL.md '表の無い文書')" \
  "種類の表の行を読めなければ、flow:* の付いたフォームがすべて食い違い"
# `scaffold/templates` の写しは、上の同一性の行が元と揃うことを見るので、ここでは当てない。
report_case none "$(python3 "$issue_form_label_mismatches" "$plugin_root/skills/implementation-flow/SKILL.md" "$repo_root/.github/ISSUE_TEMPLATE" 2>&1)" \
  "agent-harness の Issue フォームの flow:* は、implementation-flow の種類の表と 1 対 1 で合う"

# library の common 以外のスタックの `rules/`。`rules/` が無いスタックも並べ、下の検査で落とす。
stack_rules_dirs=()
for stack_dir in "$plugin_root"/library/*/; do
  [ "${stack_dir%/}" = "$library" ] || stack_rules_dirs+=("${stack_dir}rules")
done

# 観点フォルダ（rules の直下のフォルダ）のうち、`case-law.md` の `paths:` が `rules/<観点>/case-law.md` の 1 本だけでないものを
# `<観点>=<paths の並び>` で `,` で繋いで書く。すべて揃っていれば `none`、観点フォルダが無ければそう書く。
#
# @param $@ rules のディレクトリ
case_law_paths_mismatches() {
  local folder name globs joined
  local folders=0
  local mismatches=()
  while IFS= read -r folder; do
    folders=$((folders + 1))
    name="$(basename "$folder")"
    globs="$(paths_of "$folder/case-law.md")"
    [ "$globs" = "rules/$name/case-law.md" ] || mismatches+=("$name=$globs")
  done < <(find "$@" -mindepth 1 -maxdepth 1 -type d | sort)
  if [ "$folders" -eq 0 ]; then
    printf '観点フォルダが 0 本'
    return 0
  fi
  joined="$(IFS=,; printf '%s' "${mismatches[*]}")"
  printf '%s' "${joined:-none}"
}

report_case none "$(case_law_paths_mismatches "$library/rules")" \
  "library/common/rules の観点フォルダごとに、自分だけを paths に持つ case-law.md がある"
report_case none "$(case_law_paths_mismatches "$repo_root/rules")" \
  "agent-harness の rules の観点フォルダごとに、自分だけを paths に持つ case-law.md がある"

report_case none "$(case_law_paths_mismatches "${stack_rules_dirs[@]}")" \
  "library の common 以外のスタックのフォルダごとに、自分だけを paths に持つ case-law.md がある"

# common 以外のスタックのうち、`rules/` の下の `.md` が `<スタック>/<スタック>.md` と `<スタック>/case-law.md` の 2 本でないものを
# `<スタック>=<あるもの>` で `,` で繋いで書く。すべて揃っていれば `none`、スタックが無ければそう書く。
stack_rules_layout_mismatches() {
  local rules_dir name expected present joined
  local mismatches=()
  if [ "${#stack_rules_dirs[@]}" -eq 0 ]; then
    printf 'スタックが 0 本'
    return 0
  fi
  for rules_dir in "${stack_rules_dirs[@]}"; do
    name="$(basename "$(dirname "$rules_dir")")"
    expected="$(printf '%s\n' "$name/$name.md" "$name/case-law.md" | LC_ALL=C sort | paste -sd' ' -)"
    present="$(find "$rules_dir" -name '*.md' 2>/dev/null | sed "s|^$rules_dir/||" | LC_ALL=C sort | paste -sd' ' -)"
    [ "$present" = "$expected" ] || mismatches+=("$name=${present:-missing}")
  done
  joined="$(IFS=,; printf '%s' "${mismatches[*]}")"
  printf '%s' "${joined:-none}"
}

report_case none "$(stack_rules_layout_mismatches)" \
  "library の common 以外のスタックの rules は、<スタック>/<スタック>.md と判例の枠 <スタック>/case-law.md の 2 本"

# library の `case-law.md`（判例の空の枠）が持つ、枠の見出し以外の `## ` の見出しの数を書く。枠の見出しは process/ の
# `## 単発（まだ語彙にしていない）` だけ。`case-law.md` が 1 本も無ければそう書く。
#
# @param $@ rules のディレクトリ
library_case_law_extra_headings() {
  local frame allowed
  local extra=0 frames=0
  while IFS= read -r frame; do
    frames=$((frames + 1))
    allowed=''
    [ "$(basename "$(dirname "$frame")")" = process ] && allowed='## 単発（まだ語彙にしていない）'
    extra=$((extra + $(grep '^## ' "$frame" | grep -cvxF -- "$allowed")))
  done < <(find "$@" -mindepth 2 -maxdepth 2 -name case-law.md)
  if [ "$frames" -eq 0 ]; then
    printf 'case-law.md が 0 本'
    return 0
  fi
  printf '%s' "$extra"
}

report_case 0 "$(library_case_law_extra_headings "$library/rules")" \
  "library/common/rules の case-law.md は判例の枠の見出し以外の ## を持たない"
report_case 0 "$(library_case_law_extra_headings "${stack_rules_dirs[@]}")" \
  "library の common 以外のスタックの case-law.md は ## の見出しを持たない"

# プラグイン（判定表のこのファイルと scaffold-cases.sh を除く）で、判例の置き場を `harness/case-law` か `common/case-law` で
# 名指す行の数。2 本を除くのは、置き場が無いことを確かめる側として綴りを持つため。
plugin_lines_naming_case_law_tree() {
  grep -rnIE 'harness/case-law|common/case-law' "$plugin_root" |
    grep -c -v -e "^$lib_dir/drift-cases.sh:" -e "^$lib_dir/scaffold-cases.sh:"
}

report_case 0 "$(plugin_lines_naming_case_law_tree)" \
  "プラグイン・library・templates に判例の置き場としての harness/case-law・common/case-law が無い"

# プラグインの本文（scaffold/ と library/ を除く）が `rules/<観点>/case-law.md` の後ろに「…」で名指す見出しを拾い、
# その観点の library の枠と agent-harness の case-law.md の両方で、名前を含む `## ` の見出しへ 1 つに解決できるかを
# `<解決できなかった件数> <名指しの件数>` で書く。改行を消してから拾うのは、行をまたいで書かれることがあるため。
named_frame_headings="$(cat <<'PY'
import os
import re
import sys

plugin_root, library_rules, own_rules = sys.argv[1:4]
NAMING = re.compile(r"rules/([A-Za-z0-9_-]+)/case-law\.md`?(?:[ \t]*の[ \t]*)?((?:「[^」]+」)+)")
QUOTED_NAME = re.compile(r"「([^」]+)」")
LINE_BREAK = re.compile(r"\n[ \t]*(#[ \t]*)?")


def plugin_text():
    skipped = {os.path.join(plugin_root, "scaffold"), os.path.join(plugin_root, "library")}
    texts = []
    for directory, subdirectories, files in os.walk(plugin_root):
        if directory in skipped:
            subdirectories[:] = []
            continue
        for name in files:
            try:
                texts.append(open(os.path.join(directory, name), encoding="utf-8").read())
            except UnicodeDecodeError:
                continue
    return LINE_BREAK.sub("", "\n".join(texts))


def resolves(rules_dir, viewpoint, name):
    path = os.path.join(rules_dir, viewpoint, "case-law.md")
    if not os.path.isfile(path):
        return False
    lines = open(path, encoding="utf-8").read().split("\n")
    return len([line for line in lines if line.startswith("## ") and name in line]) == 1


namings = [
    (match.group(1), name)
    for match in NAMING.finditer(plugin_text())
    for name in QUOTED_NAME.findall(match.group(2))
]
unresolved = sum(
    1 for viewpoint, name in namings if not (resolves(library_rules, viewpoint, name) and resolves(own_rules, viewpoint, name))
)
print(f"{unresolved} {len(namings)}")
PY
)"
read -r frame_unresolved frame_named_count <<<"$(python3 -c "$named_frame_headings" "$plugin_root" "$library/rules" "$repo_root/rules" 2>&1)"
[ "${frame_named_count:-}" = 1 ] || frame_unresolved="照合した名指しが ${frame_named_count:-0} 件"
report_case 0 "$frame_unresolved" \
  "プラグインが名指す rules/<観点>/case-law.md の見出し（1 件）が library の枠と agent-harness の case-law.md の両方にある"

# library の各スタックの rules で、PR・Issue の番号（`pr-<数字>`・`#<数字>`）を含む行の数。
library_rules_lines_with_numbers() {
  grep -rniE 'pr-[0-9]+|#[0-9]+' "$plugin_root"/library/*/rules | wc -l | tr -d ' '
}

report_case 0 "$(library_rules_lines_with_numbers)" "library の rules に PR・Issue の番号が無い"

# 規約 2 本（a は `## 甲`・`## 己`、b は `## 乙`・`### 丙`・`## 「丁」を数える`・`## 己`）と、名指しを書いた文書 1 本を
# 一時ディレクトリに置き、そのディレクトリを変数 `moved_fixture` に入れる。規約は `flat` なら `rules/a.md`・`rules/b.md`、
# `nested` なら観点フォルダの形の `rules/a/a.md`・`rules/b/b.md` に置く。一時ディレクトリを作れなければ、呼んだシェルを 1 で終える。
#
# @param $1 規約の置き方（`flat` / `nested`）
# @param $2 文書のファイル名
# @param $3 文書の中身
moved_fixture_with_document() {
  local a_rule=rules/a.md b_rule=rules/b.md
  [ "$1" = nested ] && a_rule=rules/a/a.md && b_rule=rules/b/b.md
  moved_fixture="$(mktemp -d "$work/moved.XXXXXX")" || exit 1
  mkdir -p "$(dirname "$moved_fixture/$a_rule")" "$(dirname "$moved_fixture/$b_rule")"
  printf '%s\n' '# 規約 A' '' '## 甲' '' '## 己' >"$moved_fixture/$a_rule"
  printf '%s\n' '# 規約 B' '' '## 乙' '' '### 丙' '' '## 「丁」を数える' '' '## 己' >"$moved_fixture/$b_rule"
  printf '%s\n' "$3" >"$moved_fixture/$2"
}

# 規約を `rules/` の直下に置いたフィクスチャ（`moved_fixture_with_document` の `flat`）で、
# `moved_section_reference_count.py` の出力を書く。
#
# @param $1 文書のファイル名
# @param $2 文書の中身
# @param $3 （任意）文書を指す symlink のファイル名
moved_reference_count_in_fixture() {
  moved_fixture_with_document flat "$1" "$2"
  [ -z "${3:-}" ] || ln -s "$1" "$moved_fixture/$3"
  python3 "$moved_section_reference_count" "$moved_fixture/rules" "$moved_fixture" 2>&1
}

# 規約を観点フォルダに置いたフィクスチャ（`moved_fixture_with_document` の `nested`）で、
# `moved_section_reference_count.py` の出力を書く。
#
# @param $1 文書のファイル名
# @param $2 文書の中身
moved_reference_count_in_nested_fixture() {
  moved_fixture_with_document nested "$1" "$2"
  python3 "$moved_section_reference_count" "$moved_fixture/rules" "$moved_fixture" 2>&1
}

report_case 0 "$(moved_reference_count_in_nested_fixture doc.md 'rules/a/a.md「甲」を見る')" \
  "観点フォルダの規約で、名指したファイルにある節は数えない"
report_case 1 "$(moved_reference_count_in_nested_fixture doc.md 'rules/a/a.md「乙」を見る')" \
  "観点フォルダの規約で、別のファイルにある ## の節を名指したら 1 件"
report_case 1 "$(moved_reference_count_in_nested_fixture doc.md 'rules/a.md「甲」を見る')" \
  "観点フォルダへ移った節を、移る前の rules/ 直下のパスで名指したら 1 件"
report_case 0 "$(moved_reference_count_in_fixture doc.md $'rules/a.md「甲」を見る\nrules/a.md「戊」を見る')" \
  "名指したファイルにある節と、どこにも無い節は数えない"
report_case 1 "$(moved_reference_count_in_fixture doc.md 'rules/a.md「乙」を見る')" \
  "別のファイルにある ## の節を名指したら 1 件"
report_case 1 "$(moved_reference_count_in_fixture doc.sh $'# 詳しくは rules/a.md\n# 「乙」を見る')" \
  "名指しが # を挟んで 2 行にまたがっても 1 件"
report_case 1 "$(moved_reference_count_in_fixture doc.md 'rules/a.md「丙」を見る')" \
  "### の見出しへの名指しも 1 件"
report_case 1 "$(moved_reference_count_in_fixture doc.md 'rules/a.md「『丁』を数える」を見る')" \
  "見出しの「」を『』で書いた名指しも 1 件"
report_case 1 "$(moved_reference_count_in_fixture doc.md 'rules/a.md の「乙」を見る')" \
  "rules/a.md の「乙」の形も 1 件"
report_case 0 "$(moved_reference_count_in_fixture doc.md 'rules/a.md「己」を見る')" \
  "名指したファイルにある節は、別のファイルにも同じ見出しがあっても数えない"
report_case 1 "$(moved_reference_count_in_fixture doc.md 'rules/a.md「甲」「乙」を見る')" \
  "rules/a.md「甲」「乙」と並べた名指しの 2 つ目だけが別のファイルにあっても 1 件"
report_case 1 "$(moved_reference_count_in_fixture AGENTS.md 'rules/a.md「乙」を見る' CLAUDE.md)" \
  "文書を指す symlink のファイルは数えず、名指しは 1 件"
report_case 0 "$(python3 "$moved_section_reference_count" "$repo_root/rules" "$repo_root" 2>&1)" \
  "agent-harness で、規約の節への名指しのうち移った節を指すものは 0 件"

# 規約 2 本（`rules/a/a.md` と、library のスタックだけが持つ `library/react/rules/c.md`）と、同じ中身の文書を一時ディレクトリに置き、
# そのディレクトリを変数 `rule_reference_fixture` に入れる。一時ディレクトリを作れなければ、呼んだシェルを 1 で終える。
#
# @param $1 文書の中身
# @param $2… 文書のパス（一時ディレクトリからの相対パス）
rule_reference_fixture_with_documents() {
  local content="$1" document
  shift
  rule_reference_fixture="$(mktemp -d "$work/references.XXXXXX")" || exit 1
  mkdir -p "$rule_reference_fixture/rules/a" "$rule_reference_fixture/library/react/rules"
  printf '%s\n' '# 規約 A' >"$rule_reference_fixture/rules/a/a.md"
  printf '%s\n' '# 規約 C' >"$rule_reference_fixture/library/react/rules/c.md"
  for document in "$@"; do
    mkdir -p "$(dirname "$rule_reference_fixture/$document")"
    printf '%s\n' "$content" >"$rule_reference_fixture/$document"
  done
}

# `rule_reference_fixture` を走査の根にして、`unresolved_rule_references.py` の出力を書く。
unresolved_rule_references_of_fixture() {
  python3 "$unresolved_rule_references" "$rule_reference_fixture" \
    "$rule_reference_fixture/rules" "$rule_reference_fixture/library/react/rules" 2>&1
}

# 文書 `doc.md` を 1 本置いたフィクスチャで、`unresolved_rule_references.py` の出力を書く。
#
# @param $1 文書の中身
unresolved_rule_references_in_document() {
  rule_reference_fixture_with_documents "$1" doc.md
  unresolved_rule_references_of_fixture
}

report_case 'doc.md=rules/a/b.md' "$(unresolved_rule_references_in_document 'rules/a/b.md を見る')" \
  "どこにも無い規約の名指しは、文書と名指しを書く"
report_case 'doc.md=rules/a.md' "$(unresolved_rule_references_in_document 'rules/a.md を見る')" \
  "rules/a/a.md があっても、観点フォルダを落とした rules/a.md の名指しは書く"
report_case 'doc.md=rules/a/b.md' "$(unresolved_rule_references_in_document 'rules/a/a.md・rules/c.md・rules/a/b.md を見る')" \
  "rules にある規約と library のスタックだけにある規約の名指しは書かず、どちらにも無い規約の名指しだけを書く"
report_case 'doc.md=rules/a/b.md,doc.md=rules/a/d.md,doc.md=rules/a/e.md' \
  "$(unresolved_rule_references_in_document '@rules/a/b.md・library/common/rules/a/d.md・../../rules/a/e.md を見る')" \
  "@・library/common/・../../ が前に付いた名指しも書く"
report_case 'doc.md=rules/a/b.md' "$(unresolved_rule_references_in_document 'myrules/a/d.md・rules/a/b.md を見る')" \
  "rules の直前が英字の myrules/ は名指しに数えない"
report_case 'doc.md=rules/a/b.md' \
  "$(unresolved_rule_references_in_document 'rules/<x>.md・rules/**/*.md・rules/$name/x.md・rules/a/b.md を見る')" \
  "<…>・*・\$ を含む名前は名指しに数えない"
report_case 'doc.md=rules/a/b.md' \
  "$(unresolved_rule_references_in_document 'rules/architecture.md・rules/hooks.md・rules/components.md・rules/ui-verification.md・rules/a/b.md を見る')" \
  "取り込み側にしか無い 4 つの規約の名指しは書かない"

rule_reference_fixture_with_documents 'rules/coding.md を見る' \
  plugins/harness-core/agents/code-reviewer.md \
  plugins/harness-core/agents/plan-reviewer.md \
  plugins/harness-core/skills/implementation-flow/reviewer-instructions.md \
  other/plugins/harness-core/agents/code-reviewer.md
report_case 'other/plugins/harness-core/agents/code-reviewer.md=rules/coding.md' "$(unresolved_rule_references_of_fixture)" \
  "rules/coding.md の名指しは決めた 3 文書では書かず、パスの末尾だけが同じ別の文書では書く"

rule_reference_fixture_with_documents 'rules/a/b.md を見る' doc.md harness/records/pr-1.md hooks/some-cases.sh
ln -s doc.md "$rule_reference_fixture/link.md"
report_case 'doc.md=rules/a/b.md' "$(unresolved_rule_references_of_fixture)" \
  "記録 pr-*.md・判定表 *-cases.*・symlink の中の名指しは書かない"

report_case 'doc.md=rules/a/b.md' "$(unresolved_rule_references_in_document $'see\nrules/a/b.md\nsee\nrules/a/b.md')" \
  "英字で終わる行の次の行頭にある名指しも書き、同じ文書の同じ名指しは 1 件にまとめる"

report_case 'doc.md=rules/a/b.md' \
  "$(unresolved_rule_references_in_document 'my-rules/a/d.md・my_rules/a/e.md・v2rules/a/f.md・rules/a/b.md を見る')" \
  "rules の直前が - ・_・数字の別のフォルダは名指しに数えない"
report_case 'doc.md=rules/a/B_2.md' "$(unresolved_rule_references_in_document 'rules/a/B_2.md を見る')" \
  "大文字・_・数字を含む規約の名指しも書く"
report_case 'doc.md=rules/a/b.md' "$(unresolved_rule_references_in_document 'rules/a/d.mdx・rules/a/e.md.tmpl・rules/a/b.md を見る')" \
  ".md の後ろに別の拡張子が続く .mdx と .md.tmpl は名指しに数えない"
report_case 'doc.md=rules/a/b.md' "$(unresolved_rule_references_in_document 'See rules/a/b.md.')" \
  "英文の文末のピリオドが付いた名指しも書く"
report_case 'doc.md=rules/a/hooks.md' "$(unresolved_rule_references_in_document 'rules/hooks.md・rules/a/hooks.md を見る')" \
  "agent-harness に無くてよい規約と名前だけが同じ、観点フォルダの中の規約の名指しは書く"

rule_reference_fixture_with_documents 'rules/a/b.md を見る' docs/pr-1.md harness/records/README.md hooks/x-cases.d/n.md
report_case 'docs/pr-1.md=rules/a/b.md,harness/records/README.md=rules/a/b.md,hooks/x-cases.d/n.md=rules/a/b.md' \
  "$(unresolved_rule_references_of_fixture)" \
  "記録の置き場の外の pr-*.md・記録の置き場の pr-*.md 以外・*-cases.* という名前のフォルダの中の文書では書く"

rule_reference_fixture_with_documents 'rules/a/b.md を見る' doc.md .git/doc.md
report_case 'doc.md=rules/a/b.md' "$(unresolved_rule_references_of_fixture)" \
  ".git の下の名指しは書かない"

rule_reference_fixture_with_documents 'rules/a/b.md を見る' doc.md hooks/y-cases.txt
report_case 'doc.md=rules/a/b.md' "$(unresolved_rule_references_of_fixture)" \
  "シェル以外の判定表 *-cases.txt の中の名指しは書かない"

rule_reference_fixture_with_documents 'rules/a/b.md を見る' doc.md
printf '\xff rules/a/b.md\n' >"$rule_reference_fixture/binary.md"
report_case 'doc.md=rules/a/b.md' "$(unresolved_rule_references_of_fixture)" \
  "UTF-8 として読めない文書の中の名指しは書かない"

rule_reference_fixture_with_documents 'rules/a/b.md を見る' .claude/worktrees/w/doc.md .claude/doc.md docs/worktrees/doc.md
report_case '.claude/doc.md=rules/a/b.md,docs/worktrees/doc.md=rules/a/b.md' "$(unresolved_rule_references_of_fixture)" \
  ".claude/worktrees の下の名指しは書かず、.claude の直下と別の場所の worktrees という名前のフォルダの中では書く"

report_case none "$(python3 "$unresolved_rule_references" "$repo_root" "$repo_root/rules" "$plugin_root"/library/*/rules 2>&1)" \
  "agent-harness の規約のファイルへの名指しは、実在する規約か、取り込み側にしか無い規約を指す"

# プラグインのスキル・エージェントの文中のインラインコード（バッククォート 1 つ）に、パス区切りの無い名前で書いたスクリプト名
# （`.sh` / `.py` / `.cjs`）を重複を除いて 1 行に 1 つ書く。
#
# 見ない形: パス付きの名前（`${CLAUDE_PLUGIN_ROOT}/…`・`harness/records/count.sh` など `/` を含むもの）、
# コードブロック（``` か ~~~ の囲み）の中、改行をまたぐインラインコード。
# 名前以外も含むインラインコード（`bash foo.sh`・`foo.sh --x`・`*-cases.sh` など）も見ない。
#
# 囲みの入れ子は見分けず、囲みの行ごとに中と外を入れ替える。4 連バッククォートの囲みの中に ``` の囲みがあれば、内側の中は文中として見る。
plugin_inline_script_names() {
  find "$plugin_root/skills" "$plugin_root/agents" -type f -name '*.md' -exec awk '
    FNR == 1 { fenced = 0 }
    /^[ \t]*(```|~~~)/ { fenced = !fenced; next }
    !fenced
  ' {} + | grep -oE '`[A-Za-z0-9_.-]+\.(sh|py|cjs)`' | tr -d '`' | sort -u
}

# `plugin_inline_script_names` が書く名前のうち、同じ名前のファイルが agent-harness（`.git` を除く）のどこにも無いものの数。
plugin_inline_script_names_missing_count() {
  local name
  local missing=0
  while IFS= read -r name; do
    [ -n "$(find "$repo_root" -path "$repo_root/.git" -prune -o -name "$name" -print -quit)" ] || missing=$((missing + 1))
  done < <(plugin_inline_script_names)
  printf '%s' "$missing"
}

report_case 0 "$(plugin_inline_script_names_missing_count)" \
  "プラグインのスキル・エージェントがインラインコードで名指すスクリプト名は agent-harness に実在する"

# スキルとエージェントの文書を 1 本ずつ置き、スクリプトを 1 本も置かないフィクスチャで、`plugin_inline_script_names_missing_count` の
# 出力を書く。
#
# @param $1 スキルの文書の中身
# @param $2 （任意）エージェントの文書の中身
plugin_inline_script_names_missing_count_in_fixture() {
  local fixture
  fixture="$(mktemp -d "$work/inline.XXXXXX")" || exit 1
  local plugin_root="$fixture" repo_root="$fixture"
  mkdir -p "$fixture/skills/some-skill" "$fixture/agents"
  printf '%s\n' "$1" >"$fixture/skills/some-skill/SKILL.md"
  printf '%s\n' "${2:-}" >"$fixture/agents/agent.md"
  plugin_inline_script_names_missing_count
}

report_case 2 "$(plugin_inline_script_names_missing_count_in_fixture '`no-such-a.sh` を見る' '`no-such-b.sh` を見る')" \
  "実在しないスクリプト名は、スキルの名指しもエージェントの名指しも数える"
report_case 3 "$(plugin_inline_script_names_missing_count_in_fixture '`no-such-a.sh`・`no-such-b.py`・`no-such-c.cjs`')" \
  "実在しないスクリプト名は、.sh・.py・.cjs のどれも数える"
report_case 1 "$(plugin_inline_script_names_missing_count_in_fixture $'  ```bash\n  `no-such-a.sh`\n  ```\n~~~\n`no-such-b.sh`\n~~~\n`no-such-c.sh`')" \
  "バッククォート 3 つの囲みと ~~~ の囲みの中のスクリプト名は数えず、その後ろの文中の名指しは数える"
report_case 1 "$(plugin_inline_script_names_missing_count_in_fixture '`a/no-such-a.sh`・`bash no-such-b.sh`・`no-such-c.sh --x`・`*-no-such-d.sh`・`no-such-e.sh`')" \
  "パス・引数・glob の付いたインラインコードは数えず、名前だけのインラインコードは数える"

# 対象リポジトリへ書き出す範囲で、綴りを含む行の数
#
# 実在するディレクトリだけを渡す。グロブが当たらないと grep が存在しないパスで落ち、`wc -l` が 0 を返して見落とすため。
#
# @param $@ grep に渡す綴りと追加のオプション
written_lines_with() {
  local dir
  local written_dirs=("$templates")
  for dir in "$plugin_root"/library/*/rules "$plugin_root"/library/*/githooks; do
    [ -d "$dir" ] && written_dirs+=("$dir")
  done
  grep -r "$@" "${written_dirs[@]}" | wc -l | tr -d ' '
}

written_range="書き出す範囲（templates・各スタックの rules と githooks）"
report_case 0 "$(written_lines_with -F 'plugins/harness-core')" "${written_range}に plugins/harness-core が無い"
report_case 0 "$(written_lines_with -i 'design.composer')" "${written_range}に design-composer（Design Composer を含む）が無い"
report_case 0 "$(written_lines_with -i -F 'tightrope')" "${written_range}に tightrope が無い"
report_case 0 "$(written_lines_with -i -F 'd-market')" "${written_range}に d-market が無い"
report_case 0 "$(written_lines_with -E 'pr-[0-9]{2,}')" "${written_range}に 2 桁以上の pr-<番号> が無い"

# プラグインのスキル・エージェント・フックで、綴りを含む行の数。判定表の `*-cases.*` は数えない。
#
# @param $@ grep に渡す綴りと追加のオプション
plugin_lines_with() {
  grep -r --exclude='*-cases.*' "$@" "$plugin_root/skills" "$plugin_root/agents" "$plugin_root/hooks" | wc -l | tr -d ' '
}

plugin_range="スキル・エージェント・フック（判定表を除く）"
report_case 0 "$(plugin_lines_with -i 'design.composer')" "${plugin_range}に design-composer（Design Composer を含む）が無い"
report_case 0 "$(plugin_lines_with -i -F 'tightrope')" "${plugin_range}に tightrope が無い"
report_case 0 "$(plugin_lines_with -i -F 'd-market')" "${plugin_range}に d-market が無い"
report_case 0 "$(plugin_lines_with -E 'pr-[0-9]{2,}')" "${plugin_range}に 2 桁以上の pr-<番号> が無い"

# スキル・エージェント・フックと、フックの判定表に綴りを 1 行ずつ置いたフィクスチャで、`plugin_lines_with` の出力を書く。
#
# @param $1 置いて探す綴り
plugin_lines_with_in_fixture() {
  local fixture
  fixture="$(mktemp -d "$work/plugin-lines.XXXXXX")" || exit 1
  local plugin_root="$fixture"
  mkdir -p "$fixture/skills/some-skill" "$fixture/agents" "$fixture/hooks/lib"
  printf '%s\n' "$1" >"$fixture/skills/some-skill/SKILL.md"
  printf '%s\n' "$1" >"$fixture/agents/agent.md"
  printf '%s\n' "$1" >"$fixture/hooks/hook.sh"
  printf '%s\n' "$1" >"$fixture/hooks/lib/x-cases.sh"
  plugin_lines_with -F "$1"
}

report_case 3 "$(plugin_lines_with_in_fixture 'other-repository')" \
  "綴りを含む行は、スキル・エージェント・フックのどれも数え、判定表（*-cases.*）の行は数えない"

# common 以外のスタックの規範（`case-law.md` を除く rules の `.md`）で、判例を名指す行の数。
stack_rules_lines_naming_case_law() {
  grep -r --exclude=case-law.md '判例\|case-law' "${stack_rules_dirs[@]}" | wc -l | tr -d ' '
}

report_case 0 "$(stack_rules_lines_naming_case_law)" "common 以外のスタックの規範（case-law.md を除く rules）に判例の名指し（判例・case-law）が無い"

report_cases_ran drift "$cases_before"

exit "$cases_failed"

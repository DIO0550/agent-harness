#!/usr/bin/env bash
#
# `scaffold/templates/` と `library/common/` の写しが、agent-harness の原本と食い違っていないかの判定表。
# あわせて、対象リポジトリへ書き出す範囲（各スタックの rules を含む）に agent-harness・移植元の固有の綴りが
# 残っていないかを数え、規約の frontmatter の `paths:` の並びと、規約の節への名指しが節の移った先を指しているか
# （`moved_section_reference_count.py`）を見る。
#
# 照合する共通の規約は、`library/common/stack.json` の `rules` と agent-harness の `rules/` 直下の `.md` を合わせたもの。
# 片方だけから作ると、agent-harness に足して library と stack.json の両方へ写し忘れた規約が照合から漏れる。
#
# 使い方: bash plugins/harness-core/scaffold/lib/drift-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら写しと原本がずれている。
#
# 照合から外すもの: `harness/githooks/pre-push` と `README.md`（agent-harness はプラグインの判定表を足すので別物）、
# `.claude/settings.json`（agent-harness はディレクトリをソースにする）、`harness/case-law/README.md` の写しの
# 中身（agent-harness は移植の経緯を持つ。見出しだけを照合する）、`always-loaded-cap`（リポジトリごとの値）、`AGENTS.md`。
#
# 報告は `hooks/lib/case-table.sh` の `report_case`。判例の節の切り出し・stack.json と frontmatter の読み取りと、
# 節への名指しの照合に python3 を使う。
set -uo pipefail

lib_dir="$(cd "$(dirname "$0")" && pwd)"
source "$lib_dir/../../hooks/lib/case-table.sh"
plugin_root="$(cd "$lib_dir/../.." && pwd)"
repo_root="$(cd "$plugin_root/../.." && pwd)"
templates="$plugin_root/scaffold/templates"
library="$plugin_root/library/common"
moved_section_reference_count="$lib_dir/moved_section_reference_count.py"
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

# 照合する共通の規約の名前を、重複を除いて 1 行に 1 つ書く。
rule_names_to_compare() {
  local path
  {
    python3 -c 'import json, sys; print("\n".join(json.load(open(sys.argv[1], encoding="utf-8"))["rules"]))' \
      "$library/stack.json"
    for path in "$repo_root"/rules/*.md; do
      [ -f "$path" ] && basename "$path"
    done
  } | sort -u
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
  .github/scripts/check-pr-closing-issue.sh \
  .github/scripts/check-pr-closing-issue-cases.sh \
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

report_case '**/*test*,**/*test*/**,**/*spec*,**/*spec*/**,**/*-cases.*' "$(paths_of "$repo_root/rules/testing.md")" \
  "rules/testing.md の paths の並びが、言語に依らない「テストらしい名前」の 5 本と一致する"
report_case 'rules/**,case-law/**,harness/records/**,AGENTS.md,CLAUDE.md' "$(paths_of "$repo_root/rules/rule-upkeep.md")" \
  "rules/rule-upkeep.md の paths の並びが、規約・判例・記録の 5 本と一致する"
report_case '**/src/**,**/Sources/**,**/lib/**,**/libs/**,**/domain*/**,**/feature*/**,**/service*/**,**/adapter*/**,**/infra*/**' \
  "$(paths_of "$repo_root/rules/structure.md")" \
  "rules/structure.md の paths の並びが、言語に依らない「ソース・層・機能のフォルダらしい名前」の 9 本と一致する"

# `## ` の見出しから次の `## ` の前までを 1 節とし、写しの各節を原本の同じ見出しの節と比べて、
# 食い違う・原本に無い節の数を書く（節末の空行は比べない）。
section_drift="$(cat <<'PY'
import os
import sys

library_dir, original_dir = sys.argv[1:3]


def sections_of(path):
    lines = open(path, encoding="utf-8").read().split("\n")
    starts = [i for i, line in enumerate(lines) if line.startswith("## ")]
    found = {}
    for index, start in enumerate(starts):
        end = starts[index + 1] if index + 1 < len(starts) else len(lines)
        found[lines[start]] = "\n".join(lines[start:end]).rstrip()
    return found


drift = 0
compared = 0
for name in sorted(os.listdir(library_dir)):
    if name == "README.md" or not name.endswith(".md"):
        continue
    original = sections_of(os.path.join(original_dir, name))
    for heading, body in sections_of(os.path.join(library_dir, name)).items():
        compared += 1
        if original.get(heading) != body:
            drift += 1
print(drift if compared > 0 else "compared=0")
PY
)"
report_case 0 "$(python3 -c "$section_drift" "$library/case-law" "$repo_root/harness/case-law" 2>&1)" \
  "library/common/case-law/ の 7 本の各節が、agent-harness の判例の同じ見出しの節と同一"

# 判例の節への名指しを拾って、その判例のファイルで名前を含む `## ` の見出しへ解決し、解決した見出しが写しと原本の両方に
# あるかを、プラグインの本文（scaffold/ と library/ の写しを除く）・library/common/rules の順に 1 行ずつ
# `<欠けた件数> <解決した件数>` で書く。拾う形は、両方で `harness/case-law/<ファイル>` の後ろに並ぶ「…」、library/common/rules
# だけで `判例` の後ろに並ぶ「…」か `…`（`<ファイル>` を前に置かなければ、規約と同名の判例）。
#
# 名前を含む見出しへ解決するのは、名前が見出しの一部だけを書くことがあるため（`module-api` など）。改行を消してから拾うのは、
# 行をまたいで書かれることがあるため（シェルのコメントの `# ` を挟む）。
#
# `判例` の形を library/common/rules だけに当てるのは、agents にファイル名を書かない名指し（`naming-precedent`）があり、
# プラグインの本文ではどの判例かを決められず落ちるため。
#
# `判例` を含む行の「…」を全部拾う照合にはしない。rule-upkeep.md の判断軸の太字の「…」のような、名指しでない「…」まで拾って
# 誤って NG を出すため。
named_headings="$(cat <<'PY'
import os
import re
import sys

plugin_root, library_dir, original_dir, common_rules_dir = sys.argv[1:5]
PATH_NAMING = re.compile(r"harness/case-law/([A-Za-z]+\.md)`?\s*((?:「[^」]+」)+)")
CASE_LAW_NAMING = re.compile(r"判例\s*(?:`([A-Za-z]+\.md)`\s*)?(?:((?:「[^」]+」)+)|`([^`]+)`)")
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


def path_namings(text):
    return [
        (match.group(1), name)
        for match in PATH_NAMING.finditer(text)
        for name in QUOTED_NAME.findall(match.group(2))
    ]


def case_law_namings(text, rule_name):
    return [
        (match.group(1) or rule_name, name)
        for match in CASE_LAW_NAMING.finditer(text)
        for name in (QUOTED_NAME.findall(match.group(2)) if match.group(2) else [match.group(3)])
    ]


def common_rules_namings():
    namings = []
    for name in sorted(os.listdir(common_rules_dir)):
        if not name.endswith(".md"):
            continue
        text = LINE_BREAK.sub("", open(os.path.join(common_rules_dir, name), encoding="utf-8").read())
        namings += path_namings(text) + case_law_namings(text, name)
    return namings


def headings_of(path):
    if not os.path.isfile(path):
        return []
    return [line for line in open(path, encoding="utf-8").read().split("\n") if line.startswith("## ")]


def heading_check_of(namings):
    resolved = set()
    unresolved = 0
    for file_name, name in namings:
        hits = [heading for heading in headings_of(os.path.join(original_dir, file_name)) if name in heading]
        if len(hits) == 1:
            resolved.add((file_name, hits[0]))
        else:
            unresolved += 1
    missing = sum(1 for file_name, heading in resolved if heading not in headings_of(os.path.join(library_dir, file_name)))
    return f"{missing + unresolved} {len(resolved)}"


print(heading_check_of(path_namings(plugin_text())))
print(heading_check_of(common_rules_namings()))
PY
)"
{
  read -r named_missing named_count
  read -r rules_named_missing rules_named_count
} <<<"$(python3 -c "$named_headings" "$plugin_root" "$library/case-law" "$repo_root/harness/case-law" "$library/rules" 2>&1)"
[ "${named_count:-}" = 27 ] || named_missing="照合した見出しが ${named_count:-0} 件"
report_case 0 "$named_missing" "プラグインが名指す判例の見出し（27 件）が library/common/case-law/ と agent-harness の判例の両方にある"
[ "${rules_named_count:-}" = 4 ] || rules_named_missing="照合した見出しが ${rules_named_count:-0} 件"
report_case 0 "$rules_named_missing" "library/common/rules が名指す判例の見出し（4 件）が library/common/case-law/ と agent-harness の判例の両方にある"

# 規約 2 本（a.md は `## 甲`・`## 己`、b.md は `## 乙`・`### 丙`・`## 「丁」を数える`・`## 己`）と、名指しを書いた
# 文書 1 本を一時ディレクトリに置き、`moved_section_reference_count.py` の出力を書く。
#
# @param $1 文書のファイル名
# @param $2 文書の中身
# @param $3 （任意）文書を指す symlink のファイル名
moved_reference_count_in_fixture() {
  local fixture
  fixture="$(mktemp -d "$work/moved.XXXXXX")"
  mkdir -p "$fixture/rules"
  printf '%s\n' '# 規約 A' '' '## 甲' '' '## 己' >"$fixture/rules/a.md"
  printf '%s\n' '# 規約 B' '' '## 乙' '' '### 丙' '' '## 「丁」を数える' '' '## 己' >"$fixture/rules/b.md"
  printf '%s\n' "$2" >"$fixture/$1"
  [ -z "${3:-}" ] || ln -s "$1" "$fixture/$3"
  python3 "$moved_section_reference_count" "$fixture/rules" "$fixture" 2>&1
}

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

# 対象リポジトリへ書き出す範囲で、綴りを含む行の数
#
# @param $@ grep に渡す綴りと追加のオプション
written_lines_with() {
  grep -r "$@" "$templates" "$plugin_root"/library/*/rules "$library/case-law/README.md" | wc -l | tr -d ' '
}

written_range="書き出す範囲（templates・各スタックの rules・case-law/README）"
report_case 0 "$(written_lines_with -F 'plugins/harness-core')" "${written_range}に plugins/harness-core が無い"
report_case 0 "$(written_lines_with -i -F 'design-composer')" "${written_range}に design-composer が無い"
report_case 0 "$(written_lines_with -i -F 'tightrope')" "${written_range}に tightrope が無い"
report_case 0 "$(written_lines_with -i -F 'd-market')" "${written_range}に d-market が無い"

# common 以外のスタックの rules で、判例を名指す行の数。スタックのフォルダが無ければ 0。
stack_rules_lines_naming_case_law() {
  local rules_dir
  local stack_rules=()
  for rules_dir in "$plugin_root"/library/*/rules; do
    [ "$rules_dir" = "$library/rules" ] && continue
    [ -d "$rules_dir" ] && stack_rules+=("$rules_dir")
  done
  if [ "${#stack_rules[@]}" -eq 0 ]; then
    printf '0'
    return 0
  fi
  grep -r '判例\|case-law' "${stack_rules[@]}" | wc -l | tr -d ' '
}

report_case 0 "$(stack_rules_lines_naming_case_law)" "common 以外のスタックの rules に判例の名指し（判例・case-law）が無い"

report_cases_ran drift "$cases_before"

exit "$cases_failed"

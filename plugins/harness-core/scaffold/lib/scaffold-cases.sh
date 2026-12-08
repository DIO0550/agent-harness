#!/usr/bin/env bash
#
# `scaffold/scaffold.py` の判定表。一時ディレクトリの対象リポジトリへ plan / apply / diff / check-library を当て、
# 書き出すものと既存のファイルとの分け方・書き出した中身が期待どおりかを 1 ケース 1 行で報告する。
#
# 使い方: bash plugins/harness-core/scaffold/lib/scaffold-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら書き出しが変わっている。
#
# ライブラリは、ケースごとの期待を実ライブラリの中身から切り離すため、既定では `common` だけ（rules 2 本）の
# フィクスチャを `--library` で渡す。実ライブラリを使うのは、実ライブラリそのものを検査する・detect.py の出力を
# そのまま渡して通しで走らせるケースだけ。`got=absent` は plan の出力にそのパスが無い・生成されたファイルが無いこと。
#
# 報告は `hooks/lib/case-table.sh` の `report_case`。JSON の読み書きに python3 を使う。
set -uo pipefail

lib_dir="$(cd "$(dirname "$0")" && pwd)"
source "$lib_dir/../../hooks/lib/case-table.sh"
plugin_root="$(cd "$lib_dir/../.." && pwd)"
scaffold="$plugin_root/scaffold/scaffold.py"
detect="$plugin_root/scaffold/detect.py"
real_library="$plugin_root/library"
frontmatter_cases="$plugin_root/scaffold/templates/harness/records/frontmatter-cases.txt"
work="$(mktemp -d)" || exit 1
trap 'rm -rf "${work:?}"' EXIT

repo="$work/repo"
fixture_library="$work/library"
detect_json="$work/detect.json"
answers_json="$work/answers.json"
base_detect='{"stacks":[],"package_manager":null,"check_commands":[],"ambiguous":[],"github":null}'
base_answers='{"summary":"テスト用のリポジトリ"}'

# plan の出力（`{"actions": [...]}`）から 1 つの値を取り出す。
#
# - `create-paths`: すべて create なら並べたパスの一覧、create 以外があればそれを `<パス>=<action>` で並べた一覧
# - `actions`: action の種類を並べて `,` で繋ぐ。actions が空なら `absent`
# - `action <パス> [<別のパス>=<action>]... [reason=<reason>]`: そのパスの action（無ければ `absent`）。
#   添えた条件が満たされなければ、満たされなかった条件を括弧で添える
# - `unsupported <スタック>`: そのスタックを指す unsupported-stack があれば `unsupported-stack`、無ければ `absent`
# - `unsupported-stacks`: unsupported-stack のパス（`library/<スタック>`）から取り出したスタック名を整列した一覧
# - `ci-unprepared-paths`: ci-unprepared のパスを plan に出た順に並べた一覧
projector="$(cat <<'PY'
import json
import sys

mode, rest = sys.argv[1], sys.argv[2:]
actions = json.load(sys.stdin)["actions"]
by_path = {entry["path"]: entry for entry in actions}


def action_of(path):
    return by_path[path]["action"] if path in by_path else "absent"


if mode == "create-paths":
    others = sorted(f"{entry['path']}={entry['action']}" for entry in actions if entry["action"] != "create")
    value = others if others else sorted(entry["path"] for entry in actions)
    print(json.dumps(value, ensure_ascii=False, separators=(",", ":")))
elif mode == "actions":
    print(",".join(sorted({entry["action"] for entry in actions})) or "absent")
elif mode == "action":
    path, conditions = rest[0], rest[1:]
    got = action_of(path)
    unmet = []
    for condition in conditions:
        key, expected = condition.split("=", 1)
        actual = by_path.get(path, {}).get("reason") if key == "reason" else action_of(key)
        if actual != expected:
            unmet.append(f"{key}={actual}")
    print(got if got == "absent" or not unmet else f"{got}({' '.join(unmet)})")
elif mode == "unsupported":
    stack = rest[0]
    hit = any(
        entry["action"] == "unsupported-stack" and (stack in entry["path"] or stack in entry.get("reason", ""))
        for entry in actions
    )
    print("unsupported-stack" if hit else "absent")
elif mode == "unsupported-stacks":
    stacks = sorted(entry["path"].split("/", 1)[1] for entry in actions if entry["action"] == "unsupported-stack")
    print(json.dumps(stacks, ensure_ascii=False, separators=(",", ":")))
elif mode == "ci-unprepared-paths":
    paths = [entry["path"] for entry in actions if entry["action"] == "ci-unprepared"]
    print(json.dumps(paths, ensure_ascii=False, separators=(",", ":")))
PY
)"

# 対象リポジトリを空にして作り直し、detect と answers を既定に戻す。どのケースもここから始める。
new_repo() {
  rm -rf "${repo:?}"
  mkdir -p "$repo"
  printf '%s\n' "$base_detect" >"$detect_json"
  printf '%s\n' "$base_answers" >"$answers_json"
}

# 対象リポジトリの中にファイルを書く（親のディレクトリも作る）。
#
# @param $1 対象リポジトリからの相対パス
# @param $2 中身
put() {
  mkdir -p "$(dirname "$repo/$1")"
  printf '%s\n' "$2" >"$repo/$1"
}

# frontmatter-cases.txt の 1 件の本文を書く。見出しに crlf / crcrlf がある件は各行の末尾に CR を 1 つ / 2 つ付ける。
#
# templates の count-cases.sh にも同じ形で 2 つの関数があるが、共通化しない。count-cases.sh は対象リポジトリへ
# 単独で写され、そこにはこのファイルもプラグインの lib も無いため。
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
  ' "$frontmatter_cases"
}

# frontmatter-cases.txt の件のうち、種別が合うものの名前を 1 行に 1 つ書く。
#
# @param $1 種別（`scoped` / `always`）
frontmatter_case_names() {
  awk -v want="$1" '/^=== / && $2 == want { print $3 }' "$frontmatter_cases"
}

# フィクスチャのライブラリを作る。`common`（rules は coding.md と naming.md、判例は README と 7 本）と、
# 選んだときだけ使われる `fixture-stack`（rules は fixture-stack.md）・`scoped-stack`（rules は `paths:` を持つ
# scoped-stack.md）・`nested-stack`（rules は入れ子の sub/nested.md）を持つ。
build_fixture_library() {
  local name
  rm -rf "${fixture_library:?}"
  mkdir -p "$fixture_library/common/rules" "$fixture_library/common/case-law" "$fixture_library/fixture-stack/rules" \
    "$fixture_library/scoped-stack/rules" "$fixture_library/nested-stack/rules/sub"
  printf '%s\n' '{"name":"common","rules":["coding.md","naming.md"]}' >"$fixture_library/common/stack.json"
  printf '%s\n' '# コーディング規約（フィクスチャ）' >"$fixture_library/common/rules/coding.md"
  printf '%s\n' '# 命名規約（フィクスチャ）' >"$fixture_library/common/rules/naming.md"
  printf '%s\n' '{"name":"fixture-stack","rules":["fixture-stack.md"]}' >"$fixture_library/fixture-stack/stack.json"
  printf '%s\n' '# スタックの規約（フィクスチャ）' >"$fixture_library/fixture-stack/rules/fixture-stack.md"
  printf '%s\n' '{"name":"scoped-stack","rules":["scoped-stack.md"]}' >"$fixture_library/scoped-stack/stack.json"
  frontmatter_case list >"$fixture_library/scoped-stack/rules/scoped-stack.md"
  printf '%s\n' '{"name":"nested-stack","rules":["sub/nested.md"]}' >"$fixture_library/nested-stack/stack.json"
  printf '%s\n' '# 入れ子の規約（フィクスチャ）' >"$fixture_library/nested-stack/rules/sub/nested.md"
  for name in README architecture coding naming planning process testing ui; do
    printf '# 判例: %s（フィクスチャ）\n' "$name" >"$fixture_library/common/case-law/$name.md"
  done
}

# scaffold.py のサブコマンドを対象リポジトリへ当てる（標準エラーもそのまま出す）。
#
# @param $1 サブコマンド（plan / apply / diff）
# @param $2 ライブラリ（既定はフィクスチャのライブラリ）
run_scaffold_keeping_stderr() {
  python3 "$scaffold" "$1" "$repo" --detect "$detect_json" --answers "$answers_json" \
    --library "${2:-$fixture_library}"
}

# scaffold.py のサブコマンドを対象リポジトリへ当てる（標準エラーは捨てる）。
#
# @param $1 サブコマンド（plan / apply / diff）
# @param $2 ライブラリ（既定はフィクスチャのライブラリ）
run_scaffold() {
  run_scaffold_keeping_stderr "$@" 2>/dev/null
}

# plan を当て、出力から値を取り出す。plan が 0 以外で終わったら `error(exit=N)`。
#
# @param $@ projector のモードと引数
planned() {
  local output status
  output="$(run_scaffold plan)"
  status=$?
  if [ "$status" -ne 0 ]; then
    printf 'error(exit=%s)' "$status"
    return 0
  fi
  printf '%s' "$output" | python3 -c "$projector" "$@" 2>/dev/null || printf 'error(json)'
}

# plan の終了コードを書く。
#
# @param $1 ライブラリ（既定はフィクスチャのライブラリ）
plan_exit_code() {
  run_scaffold plan "${1:-$fixture_library}" >/dev/null
  printf '%s' "$?"
}

# check-library の出力に出た種別を `,` で繋いで書く。何も出なければ `none`。
#
# @param $1 ライブラリ
problem_kinds_of() {
  local kinds
  kinds="$(python3 "$scaffold" check-library "$1" 2>/dev/null | cut -d: -f1 | sort -u | paste -sd, -)"
  printf '%s' "${kinds:-none}"
}

# ファイルの有無と中身・symlink の向きを 1 語で書く。
#
# @param $1 対象リポジトリからの相対パス
link_state_of() {
  if [ -L "$repo/$1" ]; then
    printf 'symlink:%s' "$(readlink "$repo/$1")"
  elif [ -f "$repo/$1" ]; then
    printf 'file'
  else
    printf 'absent'
  fi
}

# .claude/settings.json の JSON から 1 つの値を取り出す（ファイルが無ければ `absent`）。
#
# @param $1 Python の式（`settings` が読んだ JSON）
settings_value() {
  [ -f "$repo/.claude/settings.json" ] || {
    printf 'absent'
    return 0
  }
  python3 -c '
import json, sys
settings = json.load(open(sys.argv[1], encoding="utf-8"))
print(json.dumps(eval(sys.argv[2]), ensure_ascii=False, separators=(",", ":"), sort_keys=True))
' "$repo/.claude/settings.json" "$1" 2>/dev/null || printf 'error(json)'
}

# apply の後の AGENTS.md の `@rules/` の行に並ぶ規約と、rules/ の直下にある .md（下のフォルダは見ない）を、
# どちらも整列した JSON で `imported=<並び> written=<並び>` と書く。AGENTS.md が無ければ `absent`。
imported_rules() {
  [ -f "$repo/AGENTS.md" ] || {
    printf 'absent'
    return 0
  }
  python3 -c '
import json, os, re, sys
agents, rules = sys.argv[1:3]
imported = sorted(re.findall(r"^- @rules/(\S+\.md)", open(agents, encoding="utf-8").read(), re.M))
written = sorted(name for name in os.listdir(rules) if name.endswith(".md")) if os.path.isdir(rules) else []
dump = lambda value: json.dumps(value, ensure_ascii=False, separators=(",", ":"))
print(f"imported={dump(imported)} written={dump(written)}")
' "$repo/AGENTS.md" "$repo/rules"
}

# always-loaded-cap を、対象リポジトリに生成した harness/records/count.sh --ratchet に当てる。
# exit 0 なら `match`、そうでなければ `exit=<終了コード>`。always-loaded-cap が無ければ `absent`。
cap_state() {
  local status
  [ -f "$repo/harness/records/always-loaded-cap" ] || {
    printf 'absent'
    return 0
  }
  (cd "$repo" && bash harness/records/count.sh --ratchet >/dev/null 2>&1)
  status=$?
  if [ "$status" -eq 0 ]; then
    printf 'match'
  else
    printf 'exit=%s' "$status"
  fi
}

# apply の後の always-loaded-cap の値を書く（無ければ `absent`）。
written_cap() {
  if [ -f "$repo/harness/records/always-loaded-cap" ]; then
    tr -d '[:space:]' <"$repo/harness/records/always-loaded-cap"
  else
    printf 'absent'
  fi
}

# apply の後の always-loaded-cap が、対象リポジトリに何も無いときの値（`bare_cap`）より何行増えたかを書く。
# どちらかの always-loaded-cap が無ければ `absent`。
cap_increase() {
  local cap either_cap_missing=false
  cap="$(written_cap)"
  { [ "$cap" = absent ] || [ "$bare_cap" = absent ]; } && either_cap_missing=true
  if [ "$either_cap_missing" = true ]; then
    printf 'absent'
    return 0
  fi
  printf '%s' "$((cap - bare_cap))"
}

# 対象リポジトリのファイルの mode を 8 進で書く（無ければ `absent`）。
#
# @param $1 対象リポジトリからの相対パス
file_mode_of() {
  if [ -f "$repo/$1" ]; then
    stat -c '%a' "$repo/$1"
  else
    printf 'absent'
  fi
}

# answers を書いて plan の終了コードを書く。
#
# @param $1 answers の JSON
# @param $2 detect の JSON（既定は `base_detect`）
plan_exit_code_with_answers() {
  write_plan_inputs "$1" "${2:-$base_detect}"
  plan_exit_code
}

# plan に渡す answers と detect を書く。
#
# @param $1 answers の JSON
# @param $2 detect の JSON
write_plan_inputs() {
  printf '%s\n' "$1" >"$answers_json"
  printf '%s\n' "$2" >"$detect_json"
}

# detect.py の出力をそのまま --detect に渡す（スキルが加工せずに渡す形）。
detect_from_repo() {
  python3 "$detect" "$repo" >"$detect_json" 2>/dev/null
}

build_fixture_library
cases_before=$cases_reported

new_repo
report_case 0 "$(python3 "$scaffold" check-library "$real_library" >/dev/null 2>&1; printf '%s' "$?")" \
  "実ライブラリに誤りが無ければ check-library は exit 0"

new_repo
put rules/coding.md '# 対象リポジトリが持っていた coding.md'
run_scaffold apply >/dev/null
conflict_kept=changed
[ "$(cat "$repo/rules/coding.md")" = '# 対象リポジトリが持っていた coding.md' ] && conflict_kept=unchanged
report_case unchanged "$conflict_kept" "conflict のファイルは apply 後も中身が変わらない"

new_repo
printf '%s\n' '{}' >"$answers_json"
report_case 2 "$(plan_exit_code)" "summary が無ければ exit 2"

duplicated_library="$work/duplicated-library"
mkdir -p "$duplicated_library/common/rules" "$duplicated_library/ts/rules"
printf '%s\n' '{"name":"common","rules":["coding.md"]}' >"$duplicated_library/common/stack.json"
printf '%s\n' '{"name":"ts","rules":["coding.md"]}' >"$duplicated_library/ts/stack.json"
printf '%s\n' '# common' >"$duplicated_library/common/rules/coding.md"
printf '%s\n' '# ts' >"$duplicated_library/ts/rules/coding.md"
report_case duplicate-rule-file "$(problem_kinds_of "$duplicated_library")" \
  "2 つのスタックに同名の rules があれば duplicate-rule-file"

mismatched_library="$work/mismatched-library"
mkdir -p "$mismatched_library/common/rules"
printf '%s\n' '{"name":"common","rules":["coding.md","naming.md"]}' >"$mismatched_library/common/stack.json"
printf '%s\n' '# common' >"$mismatched_library/common/rules/coding.md"
report_case rules-list-mismatch "$(problem_kinds_of "$mismatched_library")" \
  "stack.json の rules と実ファイルが食い違えば rules-list-mismatch"

unreadable_library="$work/unreadable-library"
mkdir -p "$unreadable_library/common/rules"
printf '%s\n' '{"name":"common","rules":' >"$unreadable_library/common/stack.json"
printf '%s\n' '# common' >"$unreadable_library/common/rules/coding.md"
report_case unreadable-stack-json "$(problem_kinds_of "$unreadable_library")" \
  "stack.json が読めなければ rules-list-mismatch ではなく unreadable-stack-json"

new_repo
report_case 2 "$(plan_exit_code_with_answers '{"summary":"テスト用のリポジトリ","package_manager":"npm"}')" \
  "answers の package_manager は知らないキーとして exit 2"

new_repo
report_case 0 "$(plan_exit_code_with_answers '{"summary":"テスト用のリポジトリ","check_commands":["npm run lint"]}' \
  '{"stacks":[],"package_manager":null,"check_commands":[],"ambiguous":[{"kind":"package-manager","candidates":["npm","yarn"]}],"github":null}')" \
  "ambiguous package-manager は check_commands で解ける"

new_repo
report_case 2 "$(plan_exit_code_with_answers '{"summary":"テスト用のリポジトリ"}' \
  '{"stacks":[],"package_manager":null,"check_commands":[],"ambiguous":[{"kind":"test-script","candidates":["npm run test"]}],"github":null}')" \
  "ambiguous test-script を answers が解いていなければ exit 2"

new_repo
report_case 2 "$(plan_exit_code_with_answers '{"summary":"テスト用のリポジトリ"}' \
  '{"stacks":[],"package_manager":null,"check_commands":[],"ambiguous":[{"kind":"nested-manifest","candidates":["tools/x/package.json"]}],"github":null}')" \
  "ambiguous nested-manifest を answers が解いていなければ exit 2"

new_repo
report_case 2 "$(plan_exit_code_with_answers '["テスト用のリポジトリ"]')" "answers が object でなければ exit 2"

new_repo
report_case 2 "$(plan_exit_code_with_answers '{"summary":"テスト用のリポジトリ","check_commands":"npm run lint"}')" \
  "check_commands が文字列のリストでなければ exit 2"

new_repo
report_case 2 "$(plan_exit_code_with_answers '{"summary":"1 行目\n2 行目"}')" "summary が改行を含めば exit 2"

new_repo
report_case 2 "$(plan_exit_code_with_answers '{"summary":"   "}')" "summary が空白だけなら exit 2"

new_repo
printf '%s\n' '{"summary":"テスト用のリポジトリ","colour":"red"}' >"$answers_json"
report_case 2 "$(plan_exit_code)" "answers に知らないキーがあれば exit 2"

new_repo
printf '%s\n' '{"stacks":[],"package_manager":null,"check_commands":[],"ambiguous":[{"kind":"package-manager","candidates":["npm","yarn"]}],"github":null}' >"$detect_json"
report_case 2 "$(plan_exit_code "$real_library")" "ambiguous package-manager を answers が解いていなければ exit 2"

new_repo
expected_paths="$(python3 -c '
import json, sys
print(json.dumps(sorted(sys.argv[1:]), ensure_ascii=False, separators=(",", ":")))
' AGENTS.md CLAUDE.md .claude/rules rules/coding.md rules/naming.md \
  harness/case-law/README.md harness/case-law/architecture.md harness/case-law/coding.md harness/case-law/naming.md \
  harness/case-law/planning.md harness/case-law/process.md harness/case-law/testing.md harness/case-law/ui.md \
  harness/records/README.md harness/records/count.sh harness/records/count-cases.sh harness/records/frontmatter-cases.txt harness/records/always-loaded-cap \
  harness/githooks/pre-push harness/githooks/set-hooks-path.sh harness/githooks/README.md \
  .github/workflows/pr-closing-issue.yml .github/workflows/harness.yml \
  .github/scripts/check-pr-closing-issue.sh .github/scripts/check-pr-closing-issue-cases.sh \
  .github/ISSUE_TEMPLATE/bugfix.yml .github/ISSUE_TEMPLATE/epic.yml .github/ISSUE_TEMPLATE/feature.yml \
  .github/ISSUE_TEMPLATE/investigation.yml .github/ISSUE_TEMPLATE/refactor.yml .claude/settings.json harness/scaffold.json)"
report_case "$expected_paths" "$(planned create-paths)" "空のリポジトリではすべて create"

new_repo
run_scaffold apply >/dev/null
report_case same "$(planned actions)" "apply の後にもう一度 plan するとすべて same"

new_repo
put rules/coding.md '# 対象リポジトリが持っていた coding.md'
report_case conflict "$(planned action rules/coding.md)" "違う中身の rules/coding.md は conflict"

new_repo
put AGENTS.md '# 対象リポジトリが持っていた AGENTS.md'
report_case conflict "$(planned action AGENTS.md CLAUDE.md=create)" "AGENTS.md だけある"

new_repo
put AGENTS.md '# 対象リポジトリが持っていた AGENTS.md'
ln -s AGENTS.md "$repo/CLAUDE.md"
report_case same "$(planned action CLAUDE.md)" "CLAUDE.md が AGENTS.md への symlink なら same"

new_repo
put CLAUDE.md '# 対象リポジトリが持っていた CLAUDE.md'
report_case conflict "$(planned action CLAUDE.md reason=not-symlink AGENTS.md=create)" \
  "CLAUDE.md が通常ファイルなら conflict（not-symlink）で AGENTS.md は create"

new_repo
put README.md '# 対象リポジトリの README'
ln -s README.md "$repo/CLAUDE.md"
report_case conflict "$(planned action CLAUDE.md reason=differs)" "CLAUDE.md が AGENTS.md 以外を指す symlink なら conflict（differs）"

new_repo
printf '%s\n' '{"stacks":["swift"],"package_manager":null,"check_commands":[],"ambiguous":[],"github":null}' >"$detect_json"
run_scaffold apply "$real_library" >/dev/null
report_case 'imported=["coding.md","naming.md","process.md"] written=["coding.md","naming.md","process.md","rule-upkeep.md","structure.md","swift.md","testing.md"]' \
  "$(imported_rules)" \
  "実ライブラリで swift を選んで apply すると swift.md を書き出し、AGENTS.md の @rules/ には入れない"

new_repo
printf '%s\n' '{"stacks":["aws-cdk","typescript"],"package_manager":null,"check_commands":[],"ambiguous":[],"github":null}' >"$detect_json"
run_scaffold apply "$real_library" >/dev/null
report_case 'imported=["coding.md","naming.md","process.md"] written=["aws-cdk.md","coding.md","naming.md","process.md","rule-upkeep.md","structure.md","testing.md","typescript.md"]' \
  "$(imported_rules)" \
  "実ライブラリで aws-cdk と typescript を選んで apply すると aws-cdk.md と typescript.md を書き出し、AGENTS.md の @rules/ には入れない"

new_repo
printf '%s\n' '{"stacks":["java","spring-boot"],"package_manager":null,"check_commands":[],"ambiguous":[],"github":null}' >"$detect_json"
run_scaffold apply "$real_library" >/dev/null
report_case 'imported=["coding.md","naming.md","process.md"] written=["coding.md","java.md","naming.md","process.md","rule-upkeep.md","spring-boot.md","structure.md","testing.md"]' \
  "$(imported_rules)" \
  "実ライブラリで java と spring-boot を選んで apply すると java.md と spring-boot.md を書き出し、AGENTS.md の @rules/ には入れない"

new_repo
printf '%s\n' '{"stacks":["react","tanstack-query","typescript"],"package_manager":null,"check_commands":[],"ambiguous":[],"github":null}' >"$detect_json"
run_scaffold apply "$real_library" >/dev/null
report_case 'imported=["coding.md","naming.md","process.md"] written=["coding.md","naming.md","process.md","react.md","rule-upkeep.md","structure.md","tanstack-query.md","testing.md","typescript.md"]' \
  "$(imported_rules)" \
  "実ライブラリで react・tanstack-query・typescript を選んで apply すると tanstack-query.md を書き出し、AGENTS.md の @rules/ には入れない"

new_repo
run_scaffold apply >/dev/null
report_case symlink:AGENTS.md "$(link_state_of CLAUDE.md)" "apply で書いた CLAUDE.md は AGENTS.md を指す symlink"

new_repo
settings_created="$(planned action .claude/settings.json)"
run_scaffold apply >/dev/null
[ "$settings_created" = create ] && settings_created="$(settings_value 'settings["extraKnownMarketplaces"]["agent-harness"]["source"]')"
report_case '{"repo":"DIO0550/agent-harness","source":"github"}' "$settings_created" \
  "settings.json が無ければ create で、marketplace の source は github の DIO0550/agent-harness"

new_repo
put .claude/settings.json '{"permissions":{"allow":["Bash(ls)"]}}'
settings_merged="$(planned action .claude/settings.json)"
run_scaffold apply >/dev/null
kept_permissions="$(settings_value 'settings.get("permissions")')"
[ "$settings_merged" = merge ] && [ "$kept_permissions" != '{"allow":["Bash(ls)"]}' ] &&
  settings_merged="merge(元のキーが消えた: $kept_permissions)"
report_case merge "$settings_merged" "settings.json に別のキーだけあれば merge で、apply 後も元のキーが残る"

new_repo
put .claude/settings.json '{"extraKnownMarketplaces":{"agent-harness":{"source":{"source":"github","repo":"DIO0550/agent-harness"}}},"enabledPlugins":{"harness-core@agent-harness":true}}'
report_case same "$(planned action .claude/settings.json)" "2 つのキーが同じ値で既にあれば same"

new_repo
put .claude/settings.json '{"enabledPlugins":{"harness-core@agent-harness":false}}'
report_case conflict "$(planned action .claude/settings.json)" "enabledPlugins が false なら conflict"

new_repo
put .claude/settings.json '{"extraKnownMarketplaces":{"agent-harness":{"source":{"source":"directory","path":"./"}}}}'
report_case conflict "$(planned action .claude/settings.json)" "extraKnownMarketplaces.agent-harness が別の source なら conflict"

new_repo
put .claude/settings.json '{"enabledPlugins":'
report_case conflict "$(planned action .claude/settings.json reason=invalid-json)" "settings.json が壊れていれば conflict（invalid-json）"

new_repo
printf '%s\n' '{"stacks":["haskell"],"package_manager":null,"check_commands":[],"ambiguous":[],"github":null}' >"$detect_json"
report_case unsupported-stack "$(planned unsupported haskell)" "library に無いスタックは unsupported-stack"

new_repo
run_scaffold apply >/dev/null
report_case 'imported=["coding.md","naming.md"] written=["coding.md","naming.md"]' "$(imported_rules)" \
  "AGENTS.md の @rules/ の行が、書き出した rules/ の直下の規約と一致"

new_repo
printf '%s\n' '{"stacks":["fixture-stack"],"package_manager":null,"check_commands":[],"ambiguous":[],"github":null}' >"$detect_json"
run_scaffold apply >/dev/null
report_case 'imported=["coding.md","fixture-stack.md","naming.md"] written=["coding.md","fixture-stack.md","naming.md"]' \
  "$(imported_rules)" \
  "ライブラリにあるスタックを選ぶと、その rules が書き出され、paths の無い rules は AGENTS.md の @rules/ にも足される"

new_repo
printf '%s\n' '{"summary":"テスト用のリポジトリ","stacks":["fixture-stack"]}' >"$answers_json"
run_scaffold apply >/dev/null
report_case 'imported=["coding.md","fixture-stack.md","naming.md"] written=["coding.md","fixture-stack.md","naming.md"]' \
  "$(imported_rules)" "answers の stacks が detect の stacks を上書きし、その paths の無い rules が @rules/ に入る"

new_repo
printf '%s\n' '{"summary":"テスト用のリポジトリ","check_commands":["true check-beta","true check-alpha"]}' >"$answers_json"
run_scaffold apply >/dev/null
commands_got=absent
if [ -f "$repo/harness/githooks/pre-push" ]; then
  commands_got="$(python3 -c '
import json, sys
text = open(sys.argv[1], encoding="utf-8").read()
found = sorted((text.find(command), command) for command in sys.argv[2:] if command in text)
print(json.dumps([command for _, command in found], ensure_ascii=False, separators=(",", ":")))
' "$repo/harness/githooks/pre-push" "true check-beta" "true check-alpha")"
fi
report_case '["true check-beta","true check-alpha"]' "$commands_got" "check_commands が順に pre-push へ入る"

new_repo
run_scaffold apply >/dev/null
ratchet_wired=absent
if grep -qF 'count.sh --ratchet' "$repo/harness/githooks/pre-push" 2>/dev/null; then
  ratchet_wired="absent(harness.yml)"
  grep -qF 'count.sh --ratchet' "$repo/.github/workflows/harness.yml" 2>/dev/null && ratchet_wired=present
fi
report_case present "$ratchet_wired" "pre-push に --ratchet"

new_repo
printf '%s\n' '{"summary":"テスト用のリポジトリ","check_commands":["nosuchtool-s24 --check"]}' >"$answers_json"
run_scaffold apply >/dev/null
skipped_got=absent
if [ -f "$repo/harness/githooks/pre-push" ]; then
  git -C "$repo" init -q
  skipped_output="$(cd "$repo" && bash harness/githooks/pre-push 2>&1)"
  skipped_got=$?
  printf '%s\n' "$skipped_output" | grep -qF 'nosuchtool-s24 が無いため飛ばします' ||
    skipped_got="exit=${skipped_got}(飛ばす文言が無い)"
fi
report_case 0 "$skipped_got" "check_commands のツールが無い PATH では pre-push が「飛ばします」と出して exit 0"

new_repo
created_paths="$(planned create-paths)"
run_scaffold apply >/dev/null
record_got=absent
if [ -f "$repo/harness/scaffold.json" ]; then
  record_got="$(python3 -c '
import hashlib, json, os, sys
repo, answers_path, plugin_json, created = sys.argv[1:5]
record = json.load(open(os.path.join(repo, "harness/scaffold.json"), encoding="utf-8"))
expected_files = set(json.loads(created)) - {"harness/scaffold.json"}
unmatched = []
if record.get("answers") != json.load(open(answers_path, encoding="utf-8")):
    unmatched.append("answers")
if record.get("plugin_version") != json.load(open(plugin_json, encoding="utf-8"))["version"]:
    unmatched.append("plugin_version")
files = record.get("files", {})
if set(files) != expected_files:
    unmatched.append("files の一覧")
for path, digest in files.items():
    full = os.path.join(repo, path)
    is_regular = os.path.isfile(full) and not os.path.islink(full)
    if is_regular and hashlib.sha256(open(full, "rb").read()).hexdigest() != digest:
        unmatched.append(f"sha256({path})")
print("match" if not unmatched else "mismatch:" + ",".join(unmatched))
' "$repo" "$answers_json" "$plugin_root/.claude-plugin/plugin.json" "$created_paths" 2>&1)"
fi
report_case match "$record_got" "scaffold.json に書いたファイルの sha256・answers・プラグインの版がある"

new_repo
run_scaffold apply >/dev/null
report_case match "$(cap_state)" "always-loaded-cap は apply 後に生成した count.sh --ratchet と一致"

new_repo
run_scaffold apply >/dev/null
report_case 755 "$(file_mode_of harness/githooks/pre-push)" "生成した harness/githooks/pre-push は実行できる（mode 755）"

new_repo
run_scaffold apply >/dev/null
report_case 755 "$(file_mode_of harness/records/count.sh)" "生成した harness/records/count.sh は実行できる（mode 755）"

new_repo
put rules/coding.md '# 対象リポジトリが持っていた coding.md'
run_scaffold apply >/dev/null
recorded_conflict=absent
if [ -f "$repo/harness/scaffold.json" ]; then
  recorded_conflict="$(python3 -c '
import json, sys
files = json.load(open(sys.argv[1], encoding="utf-8")).get("files", {})
print("present" if "rules/coding.md" in files else "absent")
' "$repo/harness/scaffold.json" 2>/dev/null || printf 'error(json)')"
fi
report_case absent "$recorded_conflict" "conflict のパスは scaffold.json の files に入らない"

new_repo
put rules/coding.md $'# 対象リポジトリが持っていた coding.md\n\n生成するものより長い'
put rules/local.md $'# 対象リポジトリだけの規約\n\n1\n2'
run_scaffold apply >/dev/null
report_case match "$(cap_state)" "always-loaded-cap は conflict で残る rules と既存の rules を含めても、生成した count.sh --ratchet と一致"

new_repo
frontmatter_case list >"$repo/AGENTS.md"
run_scaffold apply >/dev/null
report_case match "$(cap_state)" \
  "既存の AGENTS.md が paths: を持つ frontmatter で始まっても常時ロードに数え、生成した count.sh --ratchet と一致"

new_repo
put rules/coding.md '# 対象リポジトリが持っていた coding.md'
diff_output="$(run_scaffold diff)"
diff_got=absent
diff_headers="$(printf '%s\n' "$diff_output" | grep -cE '^(--- a|\+\+\+ b)/rules/coding\.md')"
[ "$diff_headers" -eq 2 ] && diff_got=present
report_case present "$diff_got" "diff は conflict のパスに unified diff を出す"

new_repo
put package.json '{"devDependencies":{"typescript":"5.0.0"},"scripts":{"typecheck":"tsc -b"}}'
detect_from_repo
report_case create "$(run_scaffold plan "$real_library" | python3 -c "$projector" action AGENTS.md 2>/dev/null || printf 'error')" \
  "detect の出力をそのまま渡して通る"

for manifest in package.json Cargo.toml; do
  new_repo
  if [ "$manifest" = package.json ]; then
    put package.json '{"devDependencies":{"typescript":"5.0.0"},"scripts":{"typecheck":"tsc -b"}}'
    label="TS のフィクスチャで apply した後の count.sh --ratchet が exit 0"
  else
    put Cargo.toml $'[package]\nname = "fixture"'
    label="Rust のフィクスチャで apply した後の count.sh --ratchet が exit 0"
  fi
  detect_from_repo
  run_scaffold apply "$real_library" >/dev/null
  ratchet_got=absent
  if [ -f "$repo/harness/records/count.sh" ]; then
    ratchet_got="$(cd "$repo" && bash harness/records/count.sh --ratchet >/dev/null 2>&1; printf '%s' "$?")"
  fi
  report_case 0 "$ratchet_got" "$label"
done

new_repo
printf '%s\n' '{"stacks":["aws-cdk","java","react","rust","spring-boot","storybook","swift","tanstack-query","tauri","typescript"],"package_manager":null,"check_commands":[],"ambiguous":[],"github":null}' >"$detect_json"
report_case '[]' "$(run_scaffold plan "$real_library" | python3 -c "$projector" unsupported-stacks 2>/dev/null || printf 'error')" \
  "detect が返す typescript・react・rust・tauri・storybook・swift・aws-cdk・java・spring-boot・tanstack-query はどれも unsupported-stack にならない"

new_repo
run_scaffold apply "$real_library" >/dev/null
report_case 'imported=["coding.md","naming.md","process.md"] written=["coding.md","naming.md","process.md","rule-upkeep.md","structure.md","testing.md"]' \
  "$(imported_rules)" \
  "実ライブラリの共通の規約だけで apply すると、rule-upkeep.md・structure.md・testing.md を書き出し、AGENTS.md の @rules/ には入れない"

new_repo
run_scaffold apply >/dev/null
report_case symlink:../rules "$(link_state_of .claude/rules)" "apply で書いた .claude/rules は ../rules を指す symlink"

new_repo
mkdir -p "$repo/.claude"
ln -s ../rules "$repo/.claude/rules"
report_case same "$(planned action .claude/rules)" ".claude/rules が ../rules を指す symlink なら same"

new_repo
mkdir -p "$repo/.claude/rules"
report_case conflict "$(planned action .claude/rules reason=not-symlink)" "既存の .claude/rules がディレクトリなら conflict（not-symlink）"

new_repo
printf '%s\n' '{"stacks":["scoped-stack"],"package_manager":null,"check_commands":[],"ambiguous":[],"github":null}' >"$detect_json"
run_scaffold apply >/dev/null
report_case 'imported=["coding.md","naming.md"] written=["coding.md","naming.md","scoped-stack.md"]' "$(imported_rules)" \
  "paths 付きの規約は書き出すが @rules/ に入れない"

# 対象リポジトリに何も無いときの always-loaded-cap。以下のケースは、ここからの差で見る
new_repo
run_scaffold apply >/dev/null
bare_cap="$(written_cap)"

new_repo
printf '%s\n' '{"stacks":["scoped-stack"],"package_manager":null,"check_commands":[],"ambiguous":[],"github":null}' >"$detect_json"
run_scaffold apply >/dev/null
scoped_cap="$(written_cap)"
scoped_cap_got=same
[ "$scoped_cap" = "$bare_cap" ] || scoped_cap_got="$bare_cap,$scoped_cap"
report_case same "$scoped_cap_got" "paths 付きのスタックを選んでも always-loaded-cap は変わらない"

for kind in scoped always; do
  for name in $(frontmatter_case_names "$kind"); do
    new_repo
    mkdir -p "$repo/rules"
    frontmatter_case "$name" >"$repo/rules/extra.md"
    extra_lines="$(wc -l <"$repo/rules/extra.md" | tr -d ' ')"
    run_scaffold apply >/dev/null
    expected_increase="$extra_lines"
    label="既存の rules/ にある frontmatter $name の規約は always-loaded-cap にその行数を足す"
    if [ "$kind" = scoped ]; then
      expected_increase=0
      label="既存の rules/ にある frontmatter $name の規約は always-loaded-cap に足さない"
    fi
    report_case "$expected_increase" "$(cap_increase)" "$label"
  done
done

new_repo
put rules/sub/local.md $'# 対象リポジトリだけの入れ子の規約\n\n1'
run_scaffold apply >/dev/null
report_case 3 "$(cap_increase)" "対象リポジトリの rules/ の下のフォルダにある既存の規約も always-loaded-cap に数える"

new_repo
printf '%s\n' '{"stacks":["nested-stack"],"package_manager":null,"check_commands":[],"ambiguous":[],"github":null}' >"$detect_json"
run_scaffold apply >/dev/null
report_case file "$(link_state_of rules/sub/nested.md)" "ライブラリの入れ子の規約は rules/sub/nested.md に書き出す"

report_case none "$(problem_kinds_of "$fixture_library")" \
  "入れ子を stack.json に sub/nested.md と書いたライブラリは check-library に通る"

# CI の準備手順のフィクスチャ。ci-alpha と ci-beta は同じツール fixture-tool の準備手順を持ち、1 歩は同じ中身。
# ci-gamma は選ばないときに混ざらないことを見るためのスタック、ci-delta は準備の要らない（空のリストの）ツールを持つスタック。
build_ci_fixture_stacks() {
  local stack
  for stack in ci-alpha ci-beta ci-gamma ci-delta; do
    mkdir -p "$fixture_library/$stack"
  done
  printf '%s\n' '{"name":"ci-alpha","rules":[],"ci_setup":{"fixture-tool":[{"name":"共通の準備","run":"true shared"},{"name":"alpha の準備","run":"true alpha\ntrue alpha-second"}]}}' >"$fixture_library/ci-alpha/stack.json"
  printf '%s\n' '{"name":"ci-beta","rules":[],"ci_setup":{"fixture-tool":[{"name":"共通の準備","run":"true shared"},{"name":"beta の準備","run":"true beta"}]}}' >"$fixture_library/ci-beta/stack.json"
  printf '%s\n' '{"name":"ci-gamma","rules":[],"ci_setup":{"fixture-tool":[{"name":"gamma の準備","run":"true gamma"}]}}' >"$fixture_library/ci-gamma/stack.json"
  printf '%s\n' '{"name":"ci-delta","rules":[],"ci_setup":{"fixture-tool":[]}}' >"$fixture_library/ci-delta/stack.json"
}

# apply の後の stack-checks.yml を step ごとの {"name","run"} に読む（`run: |` のブロックだけを run とみなす）。
# name は JSON の文字列として読む（生成物は name を必ず JSON の文字列で書く）。
# 無ければ `absent`、name が JSON の文字列でない・step の形が読めなければ `error(shape)`。
#
# @param $1 `names`（name を並べた JSON の配列）または `run <name>`（その name の step の run を JSON の文字列。無ければ `no-step`）
stack_checks_of() {
  local workflow="$repo/.github/workflows/stack-checks.yml"
  [ -f "$workflow" ] || {
    printf 'absent'
    return 0
  }
  python3 -c '
import json, re, sys
lines = open(sys.argv[1], encoding="utf-8").read().splitlines()
steps = []
body = None
for line in lines:
    step = re.match(r"^      - name: (.*)$", line)
    if step:
        name = json.loads(step.group(1))
        if not isinstance(name, str):
            sys.exit(1)
        steps.append({"name": name, "run": None})
        body = None
        continue
    if steps and line == "        run: |":
        body = []
        steps[-1]["run"] = body
        continue
    if body is not None and (line == "" or line.startswith("          ")):
        body.append(line[10:])
        continue
    body = None
runs = {step["name"]: "\n".join(step["run"]).strip("\n") if step["run"] is not None else None for step in steps}
mode = sys.argv[2]
if mode == "names":
    print(json.dumps([step["name"] for step in steps], ensure_ascii=False, separators=(",", ":")))
else:
    name = sys.argv[3]
    print(json.dumps(runs[name], ensure_ascii=False) if name in runs else "no-step")
' "$workflow" "$@" 2>/dev/null || printf 'error(shape)'
}

# answers に stacks と check_commands を書いて apply する。
#
# @param $1 stacks の JSON
# @param $2 check_commands の JSON
apply_with_checks() {
  printf '{"summary":"テスト用のリポジトリ","stacks":%s,"check_commands":%s}\n' "$1" "$2" >"$answers_json"
  run_scaffold apply >/dev/null
}

# answers と detect を書いて plan を当て、標準エラーに出た行を書く。
#
# @param $1 answers の JSON
# @param $2 detect の JSON（既定は `base_detect`）
plan_stderr_with_answers() {
  write_plan_inputs "$1" "${2:-$base_detect}"
  run_scaffold_keeping_stderr plan 2>&1 >/dev/null
}

# answers に stacks と check_commands を書く（plan で見るケース用）。
#
# @param $1 stacks の JSON
# @param $2 check_commands の JSON
answer_checks() {
  printf '{"summary":"テスト用のリポジトリ","stacks":%s,"check_commands":%s}\n' "$1" "$2" >"$answers_json"
}

# ci_setup を 1 つだけ持つスタック broken を入れた、誤りのあるライブラリを作り直す。
#
# @param $1 broken の stack.json
invalid_setup_library_with() {
  printf '%s\n' "$1" >"$invalid_setup_library/broken/stack.json"
  printf '%s' "$invalid_setup_library"
}

build_ci_fixture_stacks
invalid_setup_library="$work/invalid-setup-library"
mkdir -p "$invalid_setup_library/common/rules" "$invalid_setup_library/broken"
printf '%s\n' '{"name":"common","rules":["coding.md"]}' >"$invalid_setup_library/common/stack.json"
printf '%s\n' '# common' >"$invalid_setup_library/common/rules/coding.md"

new_repo
apply_with_checks '["ci-alpha"]' '[]'
report_case absent "$(link_state_of .github/workflows/stack-checks.yml)" "check_commands が無ければ stack-checks.yml を書き出さない"

new_repo
apply_with_checks '["ci-alpha"]' '["other-tool --check"]'
report_case absent "$(link_state_of .github/workflows/stack-checks.yml)" \
  "準備手順のあるツールの検査コマンドが 1 つも無ければ stack-checks.yml を書き出さない"

new_repo
answer_checks '["ci-alpha"]' '["fixture-tool --check"]'
report_case create "$(planned action .github/workflows/stack-checks.yml)" \
  "準備手順のあるツールの検査コマンドがあれば stack-checks.yml を create で書き出す"

new_repo
apply_with_checks '["ci-alpha"]' '["fixture-tool --second","fixture-tool --first"]'
report_case '["Checkout","共通の準備","alpha の準備","fixture-tool --second","fixture-tool --first"]' "$(stack_checks_of names)" \
  "stack-checks.yml は checkout・準備手順・検査コマンドの順に並べ、検査コマンドは check_commands の順"

new_repo
apply_with_checks '["ci-alpha","ci-beta"]' '["fixture-tool --check"]'
report_case '["Checkout","共通の準備","alpha の準備","beta の準備","fixture-tool --check"]' "$(stack_checks_of names)" \
  "2 つのスタックが同じ中身の準備手順を持てば 1 回だけ置き、スタックの順に並べる"

new_repo
apply_with_checks '["ci-beta"]' '["fixture-tool --check"]'
report_case '["Checkout","共通の準備","beta の準備","fixture-tool --check"]' "$(stack_checks_of names)" \
  "選んでいないスタックの準備手順は stack-checks.yml に入れない"

new_repo
apply_with_checks '["ci-alpha","fixture-stack"]' '["fixture-tool --check"]'
report_case '["Checkout","共通の準備","alpha の準備","fixture-tool --check"]' "$(stack_checks_of names)" \
  "準備手順を持つスタックの後に持たないスタックを選んでも、検査コマンドを stack-checks.yml に入れる"

new_repo
apply_with_checks '["ci-alpha"]' '["other-tool --check","fixture-tool --check"]'
report_case '["Checkout","共通の準備","alpha の準備","fixture-tool --check"]' "$(stack_checks_of names)" \
  "準備手順の無いツールの検査コマンドは stack-checks.yml に入れない"

new_repo
answer_checks '["ci-alpha"]' '["other-tool --check","fixture-tool --check"]'
report_case ci-unprepared "$(planned action ci_setup/other-tool)" "準備手順の無いツールは ci_setup/<ツール> の ci-unprepared で報告する"

new_repo
apply_with_checks '["ci-alpha"]' '["fixture-tool a: \"b\" # c"]'
report_case '["Checkout","共通の準備","alpha の準備","fixture-tool a: \"b\" # c"]' "$(stack_checks_of names)" \
  "検査コマンドに「: 」「\"」「#」があっても step の name にそのまま入る"

new_repo
apply_with_checks '["ci-alpha"]' '["fixture-tool --check"]'
report_case '"fixture-tool --check"' "$(stack_checks_of run 'fixture-tool --check')" \
  "検査コマンドの step はそのコマンドを run に持つ"

new_repo
apply_with_checks '["ci-alpha"]' '["fixture-tool --check"]'
report_case '"true alpha\ntrue alpha-second"' "$(stack_checks_of run 'alpha の準備')" \
  "2 行の準備手順は 2 行のまま 1 つの step の run に入る"

new_repo
apply_with_checks '["ci-alpha"]' '["fixture-tool a: \"b\" # c"]'
report_case '"fixture-tool a: \"b\" # c"' "$(stack_checks_of run 'fixture-tool a: "b" # c')" \
  "検査コマンドに「: 」「\"」「#」があっても step の run にそのまま入る"

new_repo
answer_checks '["ci-alpha"]' '["other-tool --a","other-tool --b","fixture-tool --check"]'
report_case '["ci_setup/other-tool"]' "$(planned ci-unprepared-paths)" \
  "ci-unprepared は準備手順の無いツールごとに 1 件だけ出し、準備手順のあるツールには出さない"

new_repo
answer_checks '["ci-alpha"]' '["other-tool --a","other-tool --b","fixture-tool --check"]'
report_case ci-unprepared \
  "$(planned action ci_setup/other-tool 'reason=library に other-tool の CI の準備手順が無い（pre-push だけで走らせる）: other-tool --a, other-tool --b')" \
  "ci-unprepared の reason にそのツールの検査コマンドを check_commands の順で並べる"

new_repo
apply_with_checks '["ci-delta"]' '["fixture-tool --check"]'
report_case '["Checkout","fixture-tool --check"]' "$(stack_checks_of names)" \
  "準備手順が空のリストのツールは、準備の step を置かずに検査コマンドを CI に入れる"

new_repo
answer_checks '["ci-delta"]' '["other-tool --check","fixture-tool --check"]'
report_case '["ci_setup/other-tool"]' "$(planned ci-unprepared-paths)" \
  "準備手順が空のリストのツールは ci-unprepared に出さない"

new_repo
report_case 2 "$(plan_exit_code_with_answers '{"summary":"テスト用のリポジトリ","check_commands":["fixture-tool ${{ github.token }}"]}')" \
  "answers の検査コマンドが Actions の式 \${{ を含めば exit 2"

new_repo
report_case 2 "$(plan_exit_code_with_answers '{"summary":"テスト用のリポジトリ"}' \
  '{"stacks":[],"package_manager":null,"check_commands":["fixture-tool ${{ github.token }}"],"ambiguous":[],"github":null}')" \
  "detect の検査コマンドが Actions の式 \${{ を含めば exit 2"

new_repo
report_case 'check_commands: Actions の式 ${{ を含む: fixture-tool ${{ github.token }}' \
  "$(plan_stderr_with_answers '{"summary":"テスト用のリポジトリ","check_commands":["fixture-tool --check","fixture-tool ${{ github.token }}"]}')" \
  "検査コマンドが Actions の式 \${{ を含めば、そのコマンドだけを理由として stderr に出す"

report_case invalid-ci-setup \
  "$(problem_kinds_of "$(invalid_setup_library_with '{"name":"broken","rules":[],"ci_setup":{"fixture-tool":[{"name":"uses を持つ","uses":"actions/setup-node@v4"}]}}')")" \
  "ci_setup の歩が run の代わりに uses を持てば invalid-ci-setup"

report_case invalid-ci-setup \
  "$(problem_kinds_of "$(invalid_setup_library_with '{"name":"broken","rules":[],"ci_setup":[{"name":"ツールの名前が無い","run":"true"}]}')")" \
  "ci_setup がツールの名前からの object でなければ invalid-ci-setup"

report_case invalid-ci-setup \
  "$(problem_kinds_of "$(invalid_setup_library_with '{"name":"broken","rules":[],"ci_setup":{"fixture tool":[{"name":"空白を含むツール","run":"true"}]}}')")" \
  "ci_setup のツールの名前に空白があれば invalid-ci-setup"

report_case invalid-ci-setup \
  "$(problem_kinds_of "$(invalid_setup_library_with '{"name":"broken","rules":[],"ci_setup":{"fixture-tool":[{"name":"式を含む","run":"echo ${{ github.token }}"}]}}')")" \
  "ci_setup の run が Actions の式 \${{ を含めば invalid-ci-setup"

report_case invalid-ci-setup \
  "$(problem_kinds_of "$(invalid_setup_library_with '{"name":"broken","rules":[],"ci_setup":{"fixture-tool":[{"name":"${{ github.token }}","run":"true"}]}}')")" \
  "ci_setup の name が Actions の式 \${{ を含めば invalid-ci-setup"

report_case invalid-ci-setup \
  "$(problem_kinds_of "$(invalid_setup_library_with '{"name":"broken","rules":[],"ci_setup":{"fixture-tool":[{"name":"字下げで始まる","run":"  true\ntrue"}]}}')")" \
  "ci_setup の run が空白で始まれば invalid-ci-setup"

report_case invalid-ci-setup \
  "$(problem_kinds_of "$(invalid_setup_library_with '{"name":"broken","rules":[],"ci_setup":{"fixture-tool":[{"name":"改行で始まる","run":"\ntrue"}]}}')")" \
  "ci_setup の run が改行で始まれば invalid-ci-setup"

report_case invalid-ci-setup \
  "$(problem_kinds_of "$(invalid_setup_library_with '{"name":"broken","rules":[],"ci_setup":{"fixture-tool":[{"name":"uses も持つ","run":"true","uses":"actions/setup-node@v4"}]}}')")" \
  "ci_setup の歩が name と run に加えて uses を持てば invalid-ci-setup"

report_case invalid-ci-setup \
  "$(problem_kinds_of "$(invalid_setup_library_with '{"name":"broken","rules":[],"ci_setup":{"fixture-tool":[{"name":"空の run","run":""}]}}')")" \
  "ci_setup の run が空なら invalid-ci-setup"

report_case invalid-ci-setup \
  "$(problem_kinds_of "$(invalid_setup_library_with '{"name":"broken","rules":[],"ci_setup":{"fixture-tool":[{"name":"1 行目\n2 行目","run":"true"}]}}')")" \
  "ci_setup の name が改行を含めば invalid-ci-setup"

report_case invalid-ci-setup \
  "$(problem_kinds_of "$(invalid_setup_library_with '{"name":"broken","rules":[],"ci_setup":{"fixture-tool":{}}}')")" \
  "ci_setup のツールの準備手順がリストでなければ invalid-ci-setup"

report_case none \
  "$(problem_kinds_of "$(invalid_setup_library_with '{"name":"broken","rules":[],"ci_setup":{"fixture-tool":[{"name":"改行で終わる","run":"true\ntrue  \n"},{"name":"空白で終わる","run":"true  "}]}}')")" \
  "ci_setup の run が空白・改行で終わっても invalid-ci-setup にしない"

new_repo
report_case 2 "$(plan_exit_code "$(invalid_setup_library_with '{"name":"broken","rules":[],"ci_setup":{"fixture-tool":[{"name":"uses を持つ","uses":"actions/setup-node@v4"}]}}')")" \
  "ライブラリに誤り（invalid-ci-setup）があれば plan は exit 2"

new_repo
put Cargo.toml $'[package]\nname = "fixture"'
detect_from_repo
run_scaffold apply "$real_library" >/dev/null
report_case '["Checkout","clippy と rustfmt を入れる","cargo fmt --check","cargo clippy --all-targets -- -D warnings","cargo test"]' \
  "$(stack_checks_of names)" "実ライブラリで Rust を検出すると、cargo の検査の前に clippy と rustfmt を入れる"

new_repo
printf '%s\n' '{"stacks":["rust","tauri"],"package_manager":null,"check_commands":["cargo test"],"ambiguous":[],"github":null}' >"$detect_json"
run_scaffold apply "$real_library" >/dev/null
report_case '["Checkout","clippy と rustfmt を入れる","Tauri のシステムライブラリを入れる","cargo test"]' "$(stack_checks_of names)" \
  "実ライブラリで rust と tauri を選ぶと、cargo の検査の前に Tauri のシステムライブラリを入れる"

report_cases_ran scaffold "$cases_before"

exit "$cases_failed"

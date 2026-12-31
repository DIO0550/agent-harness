#!/usr/bin/env bash
#
# `scaffold/scaffold.py` の判定表。一時ディレクトリの対象リポジトリへ plan / apply / diff / check-library と
# sync-plan / sync-diff / sync-apply を当て、書き出すものと既存のファイルとの分け方・書き出した中身・
# 書き出した後のライブラリの変更の取り込み方が期待どおりかを 1 ケース 1 行で報告する。
#
# 使い方: bash plugins/harness-core/scaffold/lib/scaffold-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら書き出しが変わっている。
#
# ライブラリは、ケースごとの期待を実ライブラリの中身から切り離すため、既定では `common` だけ（観点フォルダ 2 つ）の
# フィクスチャを `--library` で渡す。実ライブラリを使うのは、実ライブラリそのものを検査する・detect.py の出力を
# そのまま渡して通しで走らせるケースだけ。`got=absent` は plan の出力にそのパスが無い・生成されたファイルが無いこと。
#
# `CLAUDE_CONFIG_DIR` は `new_repo` のたびに空の一時ディレクトリへ固定する。scaffold.py が書き出した版の commit を
# 引く installed_plugins.json を、走らせる人の `~/.claude` から切り離すため。
#
# 報告は `hooks/lib/case-table.sh` の `report_case`、一時のリポジトリで打つ git は同じファイルの `fixture_git`。JSON の読み書きに python3 を使う。
# 実ライブラリの準備手順の歩は、runner にある jq を使うものがある。jq が無ければ、そのケースは走らせずに `report_unrunnable` で報告する。

# `${{ }}` は fixture に書く Actions の式の字句で、展開させない。
# shellcheck disable=SC2016
set -uo pipefail

lib_dir="$(cd "$(dirname "$0")" && pwd)"
source "$lib_dir/../../hooks/lib/case-table.sh" || exit 1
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
claude_config="$work/claude-config"
base_detect='{"stacks":[],"package_manager":null,"check_commands":[],"ambiguous":[],"github":null}'
base_answers='{"summary":"テスト用のリポジトリ"}'

# plan・sync-plan の出力（`{"actions": [...]}`）から 1 つの値を取り出す。
#
# - `create-paths`: すべて create なら並べたパスの一覧、create 以外があればそれを `<パス>=<action>` で並べた一覧
# - `actions`: action の種類を並べて `,` で繋ぐ。actions が空なら `absent`
# - `action <パス> [<別のパス>=<action>]... [reason=<reason>]`: そのパスの action（無ければ `absent`）。
#   添えた条件が満たされなければ、満たされなかった条件を括弧で添える
# - `unsupported <スタック>`: そのスタックを指す unsupported-stack があれば `unsupported-stack`、無ければ `absent`
# - `unsupported-stacks`: unsupported-stack のパス（`library/<スタック>`）から取り出したスタック名を整列した一覧
# - `ci-unprepared-paths`: ci-unprepared のパスを plan に出た順に並べた一覧
# - `paths`: action の付いたパスを整列した一覧
# - `paths-under <接頭辞>`: action の付いたパスのうち、接頭辞で始まるものを整列した一覧
# - `top <キー>`: 出力の最上位の値（文字列はそのまま、他は JSON。キーが無ければ `absent`）
# - `action-of <パス>`: そのパスの `<action>`、reason が空でなければ `<action>:<reason>`（無ければ `absent`）
# - `generated-of <パス>`: choices_template のそのパスの generated（無ければ `absent`）
projector="$(cat <<'PY'
import json
import sys

mode, rest = sys.argv[1], sys.argv[2:]
output = json.load(sys.stdin)
actions = output["actions"]
by_path = {entry["path"]: entry for entry in actions}


def action_of(path):
    return by_path[path]["action"] if path in by_path else "absent"


def compact(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"))


def create_paths():
    others = sorted(f"{entry['path']}={entry['action']}" for entry in actions if entry["action"] != "create")
    return compact(others if others else sorted(entry["path"] for entry in actions))


def action_kinds():
    return ",".join(sorted({entry["action"] for entry in actions})) or "absent"


def action_with_conditions(path, *conditions):
    got = action_of(path)
    unmet = []
    for condition in conditions:
        key, expected = condition.split("=", 1)
        actual = by_path.get(path, {}).get("reason") if key == "reason" else action_of(key)
        if actual != expected:
            unmet.append(f"{key}={actual}")
    return got if got == "absent" or not unmet else f"{got}({' '.join(unmet)})"


def unsupported(stack):
    hit = any(
        entry["action"] == "unsupported-stack" and (stack in entry["path"] or stack in entry.get("reason", ""))
        for entry in actions
    )
    return "unsupported-stack" if hit else "absent"


def unsupported_stacks():
    return compact(sorted(entry["path"].split("/", 1)[1] for entry in actions if entry["action"] == "unsupported-stack"))


def ci_unprepared_paths():
    return compact([entry["path"] for entry in actions if entry["action"] == "ci-unprepared"])


def paths():
    return compact(sorted(entry["path"] for entry in actions))


def paths_under(prefix):
    return compact(sorted(entry["path"] for entry in actions if entry["path"].startswith(prefix)))


def top(key):
    value = output.get(key, "absent")
    return value if isinstance(value, str) else compact(value)


def action_and_reason(path):
    entry = by_path.get(path)
    if entry is None:
        return "absent"
    return f"{entry['action']}:{entry['reason']}" if entry.get("reason") else entry["action"]


def generated_of(path):
    value = output.get("choices_template", {}).get(path, {}).get("generated", "absent")
    return value if isinstance(value, str) else json.dumps(value)


modes = {
    "create-paths": create_paths,
    "actions": action_kinds,
    "action": action_with_conditions,
    "unsupported": unsupported,
    "unsupported-stacks": unsupported_stacks,
    "ci-unprepared-paths": ci_unprepared_paths,
    "paths": paths,
    "paths-under": paths_under,
    "top": top,
    "action-of": action_and_reason,
    "generated-of": generated_of,
}
print(modes[mode](*rest))
PY
)"

# CLAUDE_CONFIG_DIR を空の一時ディレクトリに作り直して export する。
config_dir() {
  rm -rf "${claude_config:?}"
  mkdir -p "$claude_config/plugins"
  export CLAUDE_CONFIG_DIR="$claude_config"
}

# 対象リポジトリを空にして作り直し、detect と answers を既定に戻し、CLAUDE_CONFIG_DIR を空にする。どのケースもここから始める。
new_repo() {
  config_dir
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

# フィクスチャのライブラリを作る。`common`（rules は観点フォルダ coding/・naming/ に、規範の coding.md・naming.md と、
# 自分だけを `paths:` に持つ判例の枠 case-law.md を並べる）と、選んだときだけ使われる `fixture-stack`（rules は fixture-stack.md）・
# `scoped-stack`（rules は `paths:` を持つ scoped-stack.md）・`nested-stack`（rules は入れ子の sub/nested.md）を持つ。
build_fixture_library() {
  local viewpoint
  rm -rf "${fixture_library:?}"
  mkdir -p "$fixture_library/common/rules/coding" "$fixture_library/common/rules/naming" "$fixture_library/fixture-stack/rules" \
    "$fixture_library/scoped-stack/rules" "$fixture_library/nested-stack/rules/sub"
  printf '%s\n' '{"name":"common","rules":["coding/case-law.md","coding/coding.md","naming/case-law.md","naming/naming.md"]}' \
    >"$fixture_library/common/stack.json"
  printf '%s\n' '# コーディング規約（フィクスチャ）' >"$fixture_library/common/rules/coding/coding.md"
  printf '%s\n' '# 命名規約（フィクスチャ）' >"$fixture_library/common/rules/naming/naming.md"
  for viewpoint in coding naming; do
    printf -- '---\npaths:\n  - rules/%s/case-law.md\n---\n\n# 判例: %s（フィクスチャ）\n' "$viewpoint" "$viewpoint" \
      >"$fixture_library/common/rules/$viewpoint/case-law.md"
  done
  printf '%s\n' '{"name":"fixture-stack","rules":["fixture-stack.md"]}' >"$fixture_library/fixture-stack/stack.json"
  printf '%s\n' '# スタックの規約（フィクスチャ）' >"$fixture_library/fixture-stack/rules/fixture-stack.md"
  printf '%s\n' '{"name":"scoped-stack","rules":["scoped-stack.md"]}' >"$fixture_library/scoped-stack/stack.json"
  frontmatter_case list >"$fixture_library/scoped-stack/rules/scoped-stack.md"
  printf '%s\n' '{"name":"nested-stack","rules":["sub/nested.md"]}' >"$fixture_library/nested-stack/stack.json"
  printf '%s\n' '# 入れ子の規約（フィクスチャ）' >"$fixture_library/nested-stack/rules/sub/nested.md"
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
    return 0
  fi

  if [ -f "$repo/$1" ]; then
    printf 'file'
    return 0
  fi

  printf 'absent'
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

# apply の後の AGENTS.md の `@rules/` の行に並ぶ規約と、rules/ の下にある .md（観点フォルダの中を含む）を、どちらも
# rules/ からの相対パスを整列した JSON で `imported=<並び> written=<並び>` と書く。AGENTS.md が無ければ `absent`。
imported_rules() {
  [ -f "$repo/AGENTS.md" ] || {
    printf 'absent'
    return 0
  }
  python3 -c '
import json, os, re, sys
agents, rules = sys.argv[1:3]
imported = sorted(re.findall(r"^- @rules/(\S+\.md)", open(agents, encoding="utf-8").read(), re.M))
written = sorted(
    os.path.relpath(os.path.join(directory, name), rules)
    for directory, _, files in os.walk(rules)
    for name in files
    if name.endswith(".md")
)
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

# 実ライブラリの common が書き出す規約の、rules/ からの相対パス。
real_common_rules=(
  coding/case-law.md coding/coding.md comments/case-law.md comments/comments.md naming/case-law.md naming/naming.md
  process/case-law.md process/dependencies.md process/github-actions.md process/process.md process/rule-upkeep.md
  structure/case-law.md structure/entity-identity.md structure/structure.md
  testing/case-law.md testing/testing.md
)

# 実ライブラリで common と渡したスタックの規約を書き出したときの、`imported_rules` の期待を書く。スタックごとに、規範
# `<スタック>/<スタック>.md` と判例の枠 `<スタック>/case-law.md` を並べる。@rules/ に入るのは common の paths の無い 4 本だけ。
#
# @param $@ スタック
expected_real_library_rules() {
  python3 -c '
import json, sys
dump = lambda value: json.dumps(value, ensure_ascii=False, separators=(",", ":"))
imported = ["coding/coding.md", "comments/comments.md", "naming/naming.md", "process/process.md"]
common_rules, stacks = sys.argv[1].split(), sys.argv[2:]
stack_rules = [f"{stack}/{name}.md" for stack in stacks for name in (stack, "case-law")]
print(f"imported={dump(imported)} written={dump(sorted(common_rules + stack_rules))}")
' "${real_common_rules[*]}" "$@"
}

build_fixture_library
cases_before=$cases_reported

new_repo
report_case 0 "$(python3 "$scaffold" check-library "$real_library" >/dev/null 2>&1; printf '%s' "$?")" \
  "実ライブラリに誤りが無ければ check-library は exit 0"

new_repo
put rules/coding/coding.md '# 対象リポジトリが持っていた coding.md'
run_scaffold apply >/dev/null
conflict_kept=changed
[ "$(cat "$repo/rules/coding/coding.md")" = '# 対象リポジトリが持っていた coding.md' ] && conflict_kept=unchanged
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
report_case 0 "$(plan_exit_code_with_answers '{"summary":"テスト用のリポジトリ","check_commands":["npm run lint"]}' \
  '{"stacks":[],"package_manager":null,"check_commands":[],"ambiguous":[{"kind":"unreadable-directory","path":"data/unreadable"}],"github":null}')" \
  "ambiguous unreadable-directory は check_commands で解ける"

new_repo
report_case 2 "$(plan_exit_code_with_answers '{"summary":"テスト用のリポジトリ"}' \
  '{"stacks":[],"package_manager":null,"check_commands":[],"ambiguous":[{"kind":"test-script","candidates":["npm run test"]}],"github":null}')" \
  "ambiguous test-script を answers が解いていなければ exit 2"

new_repo
report_case 2 "$(plan_exit_code_with_answers '{"summary":"テスト用のリポジトリ"}' \
  '{"stacks":[],"package_manager":null,"check_commands":[],"ambiguous":[{"kind":"nested-manifest","candidates":["tools/x/package.json"]}],"github":null}')" \
  "ambiguous nested-manifest を answers が解いていなければ exit 2"

new_repo
report_case 0 "$(plan_exit_code_with_answers '{"summary":"テスト用のリポジトリ","stacks":["fixture-stack"]}' \
  '{"stacks":["fixture-stack"],"package_manager":null,"check_commands":[],"ambiguous":[{"kind":"nested-xcode-project","candidates":["ios/App.xcodeproj"]}],"github":null}')" \
  "ambiguous nested-xcode-project は、swift を入れない stacks の答えでも解ける"

new_repo
report_case 2 "$(plan_exit_code_with_answers '{"summary":"テスト用のリポジトリ","check_commands":["npm run lint"]}' \
  '{"stacks":[],"package_manager":null,"check_commands":[],"ambiguous":[{"kind":"nested-xcode-project","candidates":["ios/App.xcodeproj"]}],"github":null}')" \
  "ambiguous nested-xcode-project は check_commands だけでは解けず exit 2"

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
' AGENTS.md CLAUDE.md .claude/rules \
  rules/coding/coding.md rules/coding/case-law.md rules/naming/naming.md rules/naming/case-law.md \
  harness/records/README.md harness/records/count.sh harness/records/count-cases.sh harness/records/frontmatter-cases.txt harness/records/always-loaded-cap \
  harness/githooks/pre-push harness/githooks/set-hooks-path.sh harness/githooks/README.md \
  .github/workflows/pr-closing-issue.yml .github/workflows/harness.yml \
  .github/scripts/check-first-stage-tests.sh .github/scripts/check-first-stage-tests-cases.sh \
  .github/scripts/check-pr-closing-issue.sh .github/scripts/check-pr-closing-issue-cases.sh \
  .github/scripts/comment-duplicate-issue-pr.sh .github/scripts/comment-duplicate-issue-pr-cases.sh \
  .github/ISSUE_TEMPLATE/bugfix.yml .github/ISSUE_TEMPLATE/epic.yml .github/ISSUE_TEMPLATE/feature.yml \
  .github/ISSUE_TEMPLATE/investigation.yml .github/ISSUE_TEMPLATE/perf.yml .github/ISSUE_TEMPLATE/refactor.yml \
  .claude/settings.json harness/scaffold.json)"
report_case "$expected_paths" "$(planned create-paths)" "空のリポジトリではすべて create"

new_repo
run_scaffold apply >/dev/null
report_case same "$(planned actions)" "apply の後にもう一度 plan するとすべて same"

new_repo
put rules/coding/coding.md '# 対象リポジトリが持っていた coding.md'
report_case conflict "$(planned action rules/coding/coding.md)" "違う中身の rules/coding/coding.md は conflict"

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
report_case "$(expected_real_library_rules swift)" \
  "$(imported_rules)" \
  "実ライブラリで swift を選んで apply すると、共通の規約を観点フォルダごとに書き出し、@rules/ は paths の無い 4 本で swift.md を入れない"

new_repo
printf '%s\n' '{"stacks":["aws-cdk","typescript"],"package_manager":null,"check_commands":[],"ambiguous":[],"github":null}' >"$detect_json"
run_scaffold apply "$real_library" >/dev/null
report_case "$(expected_real_library_rules aws-cdk typescript)" \
  "$(imported_rules)" \
  "実ライブラリで aws-cdk と typescript を選んで apply すると、共通の規約を観点フォルダごとに書き出し、@rules/ は paths の無い 4 本で aws-cdk.md と typescript.md を入れない"

new_repo
printf '%s\n' '{"stacks":["java","spring-boot"],"package_manager":null,"check_commands":[],"ambiguous":[],"github":null}' >"$detect_json"
run_scaffold apply "$real_library" >/dev/null
report_case "$(expected_real_library_rules java spring-boot)" \
  "$(imported_rules)" \
  "実ライブラリで java と spring-boot を選んで apply すると、共通の規約を観点フォルダごとに書き出し、@rules/ は paths の無い 4 本で java.md と spring-boot.md を入れない"

new_repo
printf '%s\n' '{"stacks":["react","tanstack-query","typescript"],"package_manager":null,"check_commands":[],"ambiguous":[],"github":null}' >"$detect_json"
run_scaffold apply "$real_library" >/dev/null
report_case "$(expected_real_library_rules react tanstack-query typescript)" \
  "$(imported_rules)" \
  "実ライブラリで react・tanstack-query・typescript を選んで apply すると、共通の規約を観点フォルダごとに書き出し、@rules/ は paths の無い 4 本でスタックの規約を入れない"

new_repo
printf '%s\n' '{"stacks":["react","tanstack-router","typescript"],"package_manager":null,"check_commands":[],"ambiguous":[],"github":null}' >"$detect_json"
run_scaffold apply "$real_library" >/dev/null
report_case "$(expected_real_library_rules react tanstack-router typescript)" \
  "$(imported_rules)" \
  "実ライブラリで react・tanstack-router・typescript を選んで apply すると、共通の規約を観点フォルダごとに書き出し、@rules/ は paths の無い 4 本でスタックの規約を入れない"

new_repo
printf '%s\n' '{"stacks":["react","tanstack-table","typescript"],"package_manager":null,"check_commands":[],"ambiguous":[],"github":null}' >"$detect_json"
run_scaffold apply "$real_library" >/dev/null
report_case "$(expected_real_library_rules react tanstack-table typescript)" \
  "$(imported_rules)" \
  "実ライブラリで react・tanstack-table・typescript を選んで apply すると、共通の規約を観点フォルダごとに書き出し、@rules/ は paths の無い 4 本でスタックの規約を入れない"

new_repo
printf '%s\n' '{"stacks":["cucumber","typescript"],"package_manager":null,"check_commands":[],"ambiguous":[],"github":null}' >"$detect_json"
run_scaffold apply "$real_library" >/dev/null
report_case "$(expected_real_library_rules cucumber typescript)" \
  "$(imported_rules)" \
  "実ライブラリで cucumber と typescript を選んで apply すると、共通の規約を観点フォルダごとに書き出し、@rules/ は paths の無い 4 本で cucumber.md と typescript.md を入れない"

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
report_case 'imported=["coding/coding.md","naming/naming.md"] written=["coding/case-law.md","coding/coding.md","naming/case-law.md","naming/naming.md"]' \
  "$(imported_rules)" "観点フォルダの判例の枠 case-law.md は書き出すが、AGENTS.md の @rules/ には規範だけが入る"

new_repo
printf '%s\n' '{"stacks":["fixture-stack"],"package_manager":null,"check_commands":[],"ambiguous":[],"github":null}' >"$detect_json"
run_scaffold apply >/dev/null
report_case 'imported=["coding/coding.md","fixture-stack.md","naming/naming.md"] written=["coding/case-law.md","coding/coding.md","fixture-stack.md","naming/case-law.md","naming/naming.md"]' \
  "$(imported_rules)" \
  "ライブラリにあるスタックを選ぶと、その rules が書き出され、paths の無い rules は AGENTS.md の @rules/ にも足される"

new_repo
printf '%s\n' '{"summary":"テスト用のリポジトリ","stacks":["fixture-stack"]}' >"$answers_json"
run_scaffold apply >/dev/null
report_case 'imported=["coding/coding.md","fixture-stack.md","naming/naming.md"] written=["coding/case-law.md","coding/coding.md","fixture-stack.md","naming/case-law.md","naming/naming.md"]' \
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
run_scaffold apply >/dev/null
overlap_cases_wired=absent
grep -qE '^ *bash \.github/scripts/comment-duplicate-issue-pr-cases\.sh$' "$repo/harness/githooks/pre-push" 2>/dev/null && overlap_cases_wired=present
report_case present "$overlap_cases_wired" "pre-push に、同じ Issue を閉じる PR の知らせの判定表"

new_repo
run_scaffold apply >/dev/null
first_stage_cases_wired=absent
grep -qE '^ *bash \.github/scripts/check-first-stage-tests-cases\.sh$' "$repo/harness/githooks/pre-push" 2>/dev/null && first_stage_cases_wired=present
report_case present "$first_stage_cases_wired" "pre-push に、第 1 工程のテストの照合の判定表"

new_repo
printf '%s\n' '{"summary":"テスト用のリポジトリ","check_commands":["nosuchtool-s24 --check"]}' >"$answers_json"
run_scaffold apply >/dev/null
skipped_got=absent
if [ -f "$repo/harness/githooks/pre-push" ]; then
  fixture_git "$repo" init -q
  skipped_output="$(cd "$repo" && bash harness/githooks/pre-push 2>&1)"
  skipped_got=$?
  printf '%s\n' "$skipped_output" | grep -qF 'nosuchtool-s24 が無いため飛ばします' ||
    skipped_got="exit=${skipped_got}(飛ばす文言が無い)"
fi
report_case 0 "$skipped_got" "check_commands のツールが無い PATH では pre-push が「飛ばします」と出して exit 0"

new_repo
run_scaffold apply >/dev/null
cdpath_got=absent
if [ -f "$repo/harness/githooks/pre-push" ]; then
  fixture_git "$repo" init -q
  # 自分の置き場を `cd` で解決する、本物の count-cases.sh と同じ形の偽物。閉じる Issue の検査の判定表は、再試行の待ちで 20 秒ほどかかるので空にする。
  printf '%s\n' '[ "$(cd "$(dirname "$0")" && pwd)" = "$PWD/harness/records" ]' >"$repo/harness/records/count-cases.sh"
  : >"$repo/.github/scripts/check-pr-closing-issue-cases.sh"
  (cd "$repo" && CDPATH=.: bash harness/githooks/pre-push >/dev/null 2>&1)
  cdpath_got=$?
fi
report_case 0 "$cdpath_got" "CDPATH を export した環境でも、生成した pre-push は検査の置き場の解決が変わらずに通る"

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
put rules/coding/coding.md '# 対象リポジトリが持っていた coding.md'
run_scaffold apply >/dev/null
recorded_conflict=absent
if [ -f "$repo/harness/scaffold.json" ]; then
  recorded_conflict="$(python3 -c '
import json, sys
files = json.load(open(sys.argv[1], encoding="utf-8")).get("files", {})
print(files.get("rules/coding/coding.md", "absent"))
' "$repo/harness/scaffold.json" 2>/dev/null || printf 'error(json)')"
fi
report_case "$(sha256sum "$fixture_library/common/rules/coding/coding.md" | cut -d' ' -f1)" "$recorded_conflict" \
  "init で conflict を残したパスも、files にはそのとき生成した中身の sha256 が入る"

new_repo
put rules/coding/coding.md $'# 対象リポジトリが持っていた coding.md\n\n生成するものより長い'
put rules/local.md $'# 対象リポジトリだけの規約\n\n1\n2'
run_scaffold apply >/dev/null
report_case match "$(cap_state)" "always-loaded-cap は conflict で残る rules と既存の rules を含めても、生成した count.sh --ratchet と一致"

new_repo
frontmatter_case list >"$repo/AGENTS.md"
run_scaffold apply >/dev/null
report_case match "$(cap_state)" \
  "既存の AGENTS.md が paths: を持つ frontmatter で始まっても常時ロードに数え、生成した count.sh --ratchet と一致"

new_repo
put rules/coding/coding.md '# 対象リポジトリが持っていた coding.md'
diff_output="$(run_scaffold diff)"
diff_got=absent
diff_headers="$(printf '%s\n' "$diff_output" | grep -cE '^(--- a|\+\+\+ b)/rules/coding/coding\.md')"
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
printf '%s\n' '{"stacks":["aws-cdk","cucumber","java","react","rust","spring-boot","storybook","swift","tanstack-query","tanstack-router","tanstack-table","tauri","typescript"],"package_manager":null,"check_commands":[],"ambiguous":[],"github":null}' >"$detect_json"
report_case '[]' "$(run_scaffold plan "$real_library" | python3 -c "$projector" unsupported-stacks 2>/dev/null || printf 'error')" \
  "detect が返す typescript・react・rust・tauri・storybook・swift・aws-cdk・java・spring-boot・tanstack-query・tanstack-router・tanstack-table・cucumber はどれも unsupported-stack にならない"

new_repo
run_scaffold apply "$real_library" >/dev/null
report_case "$(expected_real_library_rules)" \
  "$(imported_rules)" \
  "実ライブラリの共通の規約だけで apply すると、観点フォルダごとに書き出し、@rules/ は paths の無い 4 本で case-law.md・dependencies.md・entity-identity.md・github-actions.md・rule-upkeep.md・structure.md・testing.md を入れない"

new_repo
run_scaffold apply "$real_library" >/dev/null
case_law_tree=absent
[ -e "$repo/harness/case-law" ] && case_law_tree=present
report_case absent "$case_law_tree" "実ライブラリで apply すると harness/case-law/ を書き出さない"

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
report_case 'imported=["coding/coding.md","naming/naming.md"] written=["coding/case-law.md","coding/coding.md","naming/case-law.md","naming/naming.md","scoped-stack.md"]' \
  "$(imported_rules)" \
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

# apply の後の `.github/workflows/` のワークフローを step ごとの {"name","run","uses","with"} に読む
# （`run: |` のブロックだけを run、1 行に 1 つの `<名前>: <JSON の値>` だけを with の入力とみなす）。
# name は JSON の文字列として読む（生成物は name を必ず JSON の文字列で書く）。
# ワークフローが無ければ `absent`、name が JSON の文字列でない・step の形が読めなければ `error(shape)`。
#
# @param $1 ワークフローのファイル名
# @param $2 次のどれか。その name の step が無ければ `no-step`
#           - `names`: name を並べた JSON の配列
#           - `run <name>`: その name の step の run を JSON の文字列
#           - `action <name>`: その name の step の uses（`uses:` の後ろの行末まで）と with を JSON の object（書かれていないものは null）
workflow_steps_of() {
  local workflow="$repo/.github/workflows/$1"
  shift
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
        steps.append({"name": name, "run": None, "uses": None, "with": None})
        body = None
        continue
    action = re.match(r"^        uses: (.*)$", line)
    if steps and action:
        steps[-1]["uses"] = action.group(1)
        continue
    if steps and line == "        with:":
        steps[-1]["with"] = {}
        body = None
        continue
    action_input = re.match(r"^          ([^:]+): (.*)$", line)
    if body is None and steps and steps[-1]["with"] is not None and action_input:
        steps[-1]["with"][action_input.group(1)] = json.loads(action_input.group(2))
        continue
    if steps and line == "        run: |":
        body = []
        steps[-1]["run"] = body
        continue
    if body is not None and (line == "" or line.startswith("          ")):
        body.append(line[10:])
        continue
    body = None
dump = lambda value: json.dumps(value, ensure_ascii=False, separators=(",", ":"))
mode = sys.argv[2]
if mode == "names":
    print(dump([step["name"] for step in steps]))
    sys.exit(0)
named_step = {step["name"]: step for step in steps}.get(sys.argv[3])
if named_step is None:
    print("no-step")
    sys.exit(0)
if mode == "action":
    print(dump({"uses": named_step["uses"], "with": named_step["with"]}))
    sys.exit(0)
run = named_step["run"]
print(dump("\n".join(run).strip("\n") if run is not None else None))
' "$workflow" "$@" 2>/dev/null || printf 'error(shape)'
}

# apply の後の stack-checks.yml を step ごとに読む（`workflow_steps_of` の stack-checks.yml）。
#
# @param $@ `workflow_steps_of` の 2 つ目以降の引数
stack_checks_of() {
  workflow_steps_of stack-checks.yml "$@"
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
  { run_scaffold_keeping_stderr plan >/dev/null; } 2>&1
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

# broken の準備手順を 1 歩だけにして check-library に掛け、出た種別を書く（`problem_kinds_of` と同じ）。
#
# @param $1 歩の JSON
step_problems() {
  problem_kinds_of "$(invalid_setup_library_with "{\"name\":\"broken\",\"rules\":[],\"ci_setup\":{\"fixture-tool\":[$1]}}")"
}

pinned_sha=0123456789abcdef0123456789abcdef01234567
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
  "ci_setup の歩が name と uses だけなら invalid-ci-setup"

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
  "$(step_problems "{\"name\":\"uses も持つ\",\"run\":\"true\",\"uses\":\"actions/setup-node@$pinned_sha\",\"version\":\"v1.2.3\"}")" \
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

for action in actions/setup-fixture github/setup-fixture pnpm/action-setup oven-sh/setup-bun; do
  report_case none "$(step_problems "{\"name\":\"n\",\"uses\":\"$action@$pinned_sha\",\"version\":\"v1.2.3\"}")" \
    "ci_setup の歩に、SHA で固定した $action を書ける"
done

report_case none \
  "$(step_problems "{\"name\":\"n\",\"uses\":\"actions/setup-node@$pinned_sha\",\"version\":\"v1.2.3\",\"with\":{\"cache\":\"\${{ x }}\"}}")" \
  "ci_setup の with の値には Actions の式 \${{ を書ける"

report_case none "$(step_problems "{\"name\":\"n\",\"uses\":\"actions/setup-node@$pinned_sha\",\"version\":\"v10.20.30\"}")" \
  "version の数字がどれも 2 桁でも invalid-ci-setup にしない"

while IFS='|' read -r label step; do
  report_case invalid-ci-setup "$(step_problems "$step")" "$label"
done <<EOF
一覧に無い持ち主の action なら invalid-ci-setup|{"name":"n","uses":"other/setup-node@$pinned_sha","version":"v1.2.3"}
例外にした持ち主の、一覧に無い action なら invalid-ci-setup|{"name":"n","uses":"pnpm/other@$pinned_sha","version":"v1.2.3"}
action をタグで指していれば invalid-ci-setup|{"name":"n","uses":"actions/setup-node@v1.2.3","version":"v1.2.3"}
action の歩に version が無ければ invalid-ci-setup|{"name":"n","uses":"actions/setup-node@$pinned_sha"}
version が v1.2.3 の形でなければ invalid-ci-setup|{"name":"n","uses":"actions/setup-node@$pinned_sha","version":"v4"}
version の後ろに改行があれば invalid-ci-setup|{"name":"n","uses":"actions/setup-node@$pinned_sha","version":"v1.2.3\n"}
action の歩の name が式を含めば invalid-ci-setup|{"name":"\${{ x }}","uses":"actions/setup-node@$pinned_sha","version":"v1.2.3"}
with の入力名に空白や : があれば invalid-ci-setup|{"name":"n","uses":"actions/setup-node@$pinned_sha","version":"v1.2.3","with":{"cache: x":"npm"}}
with の値が文字列でなければ invalid-ci-setup|{"name":"n","uses":"actions/setup-node@$pinned_sha","version":"v1.2.3","with":{"cache":false}}
with の値が 2 行なら invalid-ci-setup|{"name":"n","uses":"actions/setup-node@$pinned_sha","version":"v1.2.3","with":{"cache":"a\nb"}}
with が空の object なら invalid-ci-setup|{"name":"n","uses":"actions/setup-node@$pinned_sha","version":"v1.2.3","with":{}}
action の SHA の後ろに余分な文字があれば invalid-ci-setup|{"name":"n","uses":"actions/setup-node@${pinned_sha}0","version":"v1.2.3"}
uses が文字列でなければ invalid-ci-setup|{"name":"n","uses":1,"version":"v1.2.3"}
version が文字列でなければ invalid-ci-setup|{"name":"n","uses":"actions/setup-node@$pinned_sha","version":1}
with が object でなければ invalid-ci-setup|{"name":"n","uses":"actions/setup-node@$pinned_sha","version":"v1.2.3","with":["cache"]}
歩が object でなければ invalid-ci-setup|"n"
action の SHA が 39 桁なら invalid-ci-setup|{"name":"n","uses":"actions/setup-node@${pinned_sha%?}","version":"v1.2.3"}
with の 2 つ目の入力名に空白や : があれば invalid-ci-setup|{"name":"n","uses":"actions/setup-node@$pinned_sha","version":"v1.2.3","with":{"a":"x","cache: x":"npm"}}
with の 2 つ目の値が 2 行なら invalid-ci-setup|{"name":"n","uses":"actions/setup-node@$pinned_sha","version":"v1.2.3","with":{"a":"x","cache":"a\nb"}}
EOF

new_repo
answer_checks '["broken"]' '["fixture-tool --check"]'
action_step="{\"name\":\"action の準備\",\"uses\":\"actions/setup-node@$pinned_sha\",\"version\":\"v1.2.3\",\"with\":{\"a\":\"\${{ x }}\",\"b\":\"false\"}}"
run_scaffold apply \
  "$(invalid_setup_library_with "{\"name\":\"broken\",\"rules\":[],\"ci_setup\":{\"fixture-tool\":[$action_step]}}")" >/dev/null
report_case "{\"uses\":\"actions/setup-node@$pinned_sha # v1.2.3\",\"with\":{\"a\":\"\${{ x }}\",\"b\":\"false\"}}" \
  "$(stack_checks_of action 'action の準備')" "action の歩は、版のコメントを添えた uses と with になる"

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

new_repo
printf '%s\n' '{"stacks":["swift"],"package_manager":null,"check_commands":["swift build","swift test"],"ambiguous":[],"github":null}' >"$detect_json"
run_scaffold apply "$real_library" >/dev/null
report_case '["Checkout","swift build","swift test"]' "$(stack_checks_of names)" \
  "実ライブラリで swift を選ぶと、準備の step を置かずに swift の検査を CI に入れる"

new_repo
printf '%s\n' '{"stacks":["java"],"package_manager":null,"check_commands":["mvn -B verify","./mvnw -B verify","./gradlew check"],"ambiguous":[],"github":null}' >"$detect_json"
run_scaffold apply "$real_library" >/dev/null
report_case '["Checkout","JDK を選ぶ（.java-version。無ければ runner の既定）","mvn -B verify","./mvnw -B verify","./gradlew check"]' "$(stack_checks_of names)" \
  "実ライブラリで java を選ぶと、Maven・Gradle の検査の前に JDK を選ぶ step を 1 つだけ置く"

new_repo
printf '%s\n' '{"stacks":["java"],"package_manager":null,"check_commands":["gradle check","./gradlew check"],"ambiguous":[],"github":null}' >"$detect_json"
report_case '["ci_setup/gradle"]' "$(run_scaffold plan "$real_library" | python3 -c "$projector" ci-unprepared-paths)" \
  "wrapper を使わない gradle は ci-unprepared に出し、./gradlew は出さない"

for kind in gradle-wrapper unexecutable-wrapper; do
  new_repo
  report_case 0 "$(plan_exit_code_with_answers '{"summary":"テスト用のリポジトリ","check_commands":["mvn -B verify"]}' \
    "{\"stacks\":[],\"package_manager\":null,\"check_commands\":[],\"ambiguous\":[{\"kind\":\"$kind\",\"candidates\":[\"x\"]}],\"github\":null}")" \
    "ambiguous $kind は check_commands で解ける"
done

# 実ライブラリの java の JDK を選ぶ step を、CI と同じ `bash -e` で走らせる。runner の代わりに、8 と 21 の JDK の場所と、
# 何もせず成功する `java` を渡す。
#
# @param $1 .java-version の中身（`-` なら置かない）
# @returns `exit=<終了コード>` に、GITHUB_ENV へ書いた行と `PATH+=<GITHUB_PATH へ書いた行>` を空白で繋いだもの
#          （書かなかったものは付けない）。step が実ライブラリに無ければ `no-step`
jdk_step_result() {
  local step_dir="$work/jdk-step" status written_env written_path
  rm -rf "${step_dir:?}"
  mkdir -p "$step_dir/repo" "$step_dir/bin"
  printf '%s\n' '#!/bin/sh' >"$step_dir/bin/java"
  chmod +x "$step_dir/bin/java"
  : >"$step_dir/env"
  : >"$step_dir/path"
  [ "$1" = "-" ] || printf '%s\n' "$1" >"$step_dir/repo/.java-version"
  python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["ci_setup"]["mvn"][0]["run"])' \
    "$real_library/java/stack.json" >"$step_dir/step.sh" 2>/dev/null || {
    printf 'no-step'
    return 0
  }
  (cd "$step_dir/repo" && env -u JAVA_HOME PATH="$step_dir/bin:$PATH" GITHUB_ENV="$step_dir/env" GITHUB_PATH="$step_dir/path" \
    JAVA_HOME_8_X64=/jdk8 JAVA_HOME_21_X64=/jdk21 bash -e "$step_dir/step.sh" >/dev/null 2>&1)
  status=$?
  written_env="$(cat "$step_dir/env")"
  written_path="$(cat "$step_dir/path")"
  printf 'exit=%s%s%s' "$status" "${written_env:+ $written_env}" "${written_path:+ PATH+=$written_path}"
}

report_case "exit=0 JAVA_HOME=/jdk21 PATH+=/jdk21/bin" "$(jdk_step_result temurin-21.0.2)" \
  ".java-version のメジャー版の JDK を JAVA_HOME と PATH に選ぶ"
report_case "exit=0 JAVA_HOME=/jdk8 PATH+=/jdk8/bin" "$(jdk_step_result 1.8)" ".java-version が 1.8 なら JDK 8 を選ぶ"
report_case "exit=1" "$(jdk_step_result 24)" ".java-version の JDK が runner に無ければ失敗する"
report_case "exit=0" "$(jdk_step_result -)" ".java-version が無ければ、JDK を変えずに成功する"

# 実ライブラリで typescript を選び、検査コマンドを渡して apply する。
#
# @param $1 check_commands の JSON
apply_typescript() {
  new_repo
  answer_checks '["typescript"]' "$1"
  run_scaffold apply "$real_library" >/dev/null
}

node_step='Node を選ぶ（.nvmrc・.node-version・package.json の順。版が無ければ runner の既定）'
pnpm_step='pnpm を入れる（版は package.json の packageManager）'
yarn_step='yarn を入れる（版は package.json の packageManager）'
bun_version_step='bun の版が package.json の packageManager にあるかを見る'
bun_step='bun を入れる（版は package.json の packageManager）'

apply_typescript '["npm run typecheck"]'
report_case "[\"Checkout\",\"$node_step\",\"依存を入れる（npm）\",\"npm run typecheck\"]" "$(stack_checks_of names)" \
  "実ライブラリで npm の検査は、Node と依存の導入の後に走る"

apply_typescript '["pnpm run typecheck"]'
report_case "[\"Checkout\",\"$node_step\",\"$pnpm_step\",\"依存を入れる（pnpm）\",\"pnpm run typecheck\"]" "$(stack_checks_of names)" \
  "実ライブラリで pnpm の検査は、Node・pnpm・依存の導入の後に走る"

apply_typescript '["yarn run typecheck"]'
report_case "[\"Checkout\",\"$node_step\",\"$yarn_step\",\"依存を入れる（yarn）\",\"yarn run typecheck\"]" "$(stack_checks_of names)" \
  "実ライブラリで yarn の検査は、Node・yarn・依存の導入の後に走る"

apply_typescript '["bun run typecheck"]'
report_case "[\"Checkout\",\"$bun_version_step\",\"$bun_step\",\"依存を入れる（bun）\",\"bun run typecheck\"]" "$(stack_checks_of names)" \
  "実ライブラリで bun の検査は、版の確認・bun・依存の導入の後に走る"

new_repo
answer_checks '["typescript"]' '["npm run a","pnpm run a","yarn run a","bun run a","other-tool a"]'
report_case '["ci_setup/other-tool"]' "$(run_scaffold plan "$real_library" | python3 -c "$projector" ci-unprepared-paths)" \
  "typescript を選べば npm・pnpm・yarn・bun は ci-unprepared に出さない"

apply_typescript '["npm run typecheck","pnpm run typecheck"]'
report_case \
  "[\"Checkout\",\"$node_step\",\"依存を入れる（npm）\",\"$pnpm_step\",\"依存を入れる（pnpm）\",\"npm run typecheck\",\"pnpm run typecheck\"]" \
  "$(stack_checks_of names)" "実ライブラリで npm と pnpm の検査を併用すると、Node を選ぶ step を 1 回だけ置く"

while IFS='|' read -r tool install_command; do
  apply_typescript "[\"$tool run typecheck\"]"
  report_case "\"$install_command\"" "$(stack_checks_of run "依存を入れる（${tool}）")" "実ライブラリで $tool の依存は $install_command で入れる"
done <<'EOF'
npm|npm ci
pnpm|pnpm install --frozen-lockfile
bun|bun install --frozen-lockfile
EOF

# 実ライブラリの typescript の準備手順が action に渡す、キャッシュの入力を書く。
#
# @returns `<ツール>:<入力名>=<値>` を stack.json の順に空白で繋いだもの。渡していないツールは出ない
typescript_cache_inputs() {
  python3 -c '
import json, sys
setup = json.load(open(sys.argv[1], encoding="utf-8"))["ci_setup"]
cache_input_names = ("package-manager-cache", "cache", "no-cache")
inputs = [(tool, name, text) for tool, steps in setup.items() for step in steps for name, text in step.get("with", {}).items()]
print(" ".join(f"{tool}:{name}={text}" for tool, name, text in inputs if name in cache_input_names))
' "$real_library/typescript/stack.json"
}

report_case 'npm:package-manager-cache=false pnpm:package-manager-cache=false yarn:package-manager-cache=false bun:no-cache=true' \
  "$(typescript_cache_inputs)" "実ライブラリの npm・pnpm・yarn・bun の準備手順は、action のキャッシュを切る"

# 実ライブラリの typescript の npm・pnpm・yarn の準備手順で、node-version-file の式が選ぶファイルを書く。
# 式は `hashFiles(<ファイル>) != '' && <ファイル> || … || <ファイル>` の形だけを読む。
#
# @param $@ 対象リポジトリにあるファイル
# @returns `<ツール>=<ファイル>` を空白で繋いだもの。式が無い・上の形でなければ `error(expression)`
node_version_files_with() {
  python3 -c '
import json, re, sys
setup = json.load(open(sys.argv[1], encoding="utf-8"))["ci_setup"]
present = sys.argv[2:]
quoted_file = r"\x27([\w./-]+)\x27"
branch = rf"hashFiles\({quoted_file}\) != \x27\x27 && {quoted_file} \|\| "


def chosen_file(steps):
    expression = next(step["with"]["node-version-file"] for step in steps if "node-version-file" in step.get("with", {}))
    if not re.fullmatch(rf"\$\{{\{{ (?:{branch})*{quoted_file} \}}\}}", expression):
        sys.exit(1)
    fallback = re.search(rf"{quoted_file} \}}\}}$", expression).group(1)
    return next((file for probed, file in re.findall(branch, expression) if probed in present), fallback)


print(" ".join(f"{tool}={chosen_file(setup[tool])}" for tool in ("npm", "pnpm", "yarn")))
' "$real_library/typescript/stack.json" "$@" 2>/dev/null || printf 'error(expression)'
}

report_case 'npm=.nvmrc pnpm=.nvmrc yarn=.nvmrc' "$(node_version_files_with .nvmrc .node-version package.json)" \
  ".nvmrc と .node-version の両方があれば、Node の版は .nvmrc から読む"
report_case 'npm=.node-version pnpm=.node-version yarn=.node-version' "$(node_version_files_with .node-version package.json)" \
  ".nvmrc が無く .node-version があれば、Node の版は .node-version から読む"
report_case 'npm=package.json pnpm=package.json yarn=package.json' "$(node_version_files_with package.json)" \
  ".nvmrc も .node-version も無ければ、Node の版は package.json から読む"

# ライブラリの全スタックの準備手順が呼ぶ action を、名前の順の JSON の一覧で書く。
#
# @param $1 ライブラリ
# @returns uses と version の組が 1 通りの action は名前だけ、2 通り以上なら `<名前>: <組>, <組>…`
action_pins_of() {
  python3 -c '
import json, sys
from pathlib import Path
setups = [json.loads(path.read_text(encoding="utf-8")).get("ci_setup", {}) for path in Path(sys.argv[1]).glob("*/stack.json")]
steps = [step for setup in setups for tool_steps in setup.values() for step in tool_steps]
pins = sorted({(step["uses"], step["version"]) for step in steps if "uses" in step})
pins_by_action = {}
for uses, version in pins:
    pins_by_action.setdefault(uses.split("@")[0], []).append(f"{uses} {version}")
summaries = [name if len(found) == 1 else f"{name}: " + ", ".join(found) for name, found in sorted(pins_by_action.items())]
print(json.dumps(summaries, separators=(",", ":")))
' "$1"
}

report_case '["actions/setup-node","oven-sh/setup-bun","pnpm/action-setup"]' "$(action_pins_of "$real_library")" \
  "実ライブラリの準備手順は、同じ action をどのスタック・ツールでも同じ SHA と version で呼ぶ"

# 実ライブラリの typescript の準備手順のうち、名前が一致する歩の run を CI と同じ `bash -e` で走らせる。
# npm と yarn は受け取った引数を控えるだけの偽物に替え、yarn の `--version` だけは package.json の packageManager の版を返す。
#
# @param $1 ツール
# @param $2 歩の名前
# @param $3 package.json の中身
# @returns `exit=<終了コード>` に、呼ばれたコマンドと `PATH+=<GITHUB_PATH へ書いた行>` を空白で繋いだもの
#          （無かったものは付けない）。歩が実ライブラリに無ければ `no-step`
typescript_step_result() {
  local step_dir="$work/typescript-step" status calls written_path
  rm -rf "${step_dir:?}"
  mkdir -p "$step_dir/repo" "$step_dir/bin"
  printf '%s\n' '#!/bin/sh' 'echo "npm $*" >>"$CALLS"' >"$step_dir/bin/npm"
  printf '%s\n' '#!/bin/sh' \
    '[ "$1" = --version ] && exec sed -nE "s/.*yarn@([0-9.]+).*/\1/p" package.json' \
    'echo "yarn $*" >>"$CALLS"' >"$step_dir/bin/yarn"
  chmod +x "$step_dir/bin/npm" "$step_dir/bin/yarn"
  : >"$step_dir/calls"
  : >"$step_dir/path"
  printf '%s\n' "$3" >"$step_dir/repo/package.json"
  python3 -c '
import json, sys
steps = json.load(open(sys.argv[1], encoding="utf-8"))["ci_setup"][sys.argv[2]]
print(next(step["run"] for step in steps if step["name"] == sys.argv[3]))
' "$real_library/typescript/stack.json" "$1" "$2" >"$step_dir/step.sh" 2>/dev/null || {
    printf 'no-step'
    return 0
  }
  (cd "$step_dir/repo" && PATH="$step_dir/bin:$PATH" CALLS="$step_dir/calls" RUNNER_TEMP=/runner-temp \
    GITHUB_PATH="$step_dir/path" bash -e "$step_dir/step.sh" >/dev/null 2>&1)
  status=$?
  calls="$(cat "$step_dir/calls")"
  written_path="$(cat "$step_dir/path")"
  printf 'exit=%s%s%s' "$status" "${calls:+ $calls}" "${written_path:+ PATH+=$written_path}"
}

if command -v jq >/dev/null 2>&1; then
  report_case 'exit=0 npm install -g --prefix /runner-temp/yarn yarn@1.22.22 PATH+=/runner-temp/yarn/bin' \
    "$(typescript_step_result yarn "$yarn_step" '{"packageManager":"yarn@1.22.22"}')" \
    "packageManager が yarn 1 なら yarn のその版を入れ、PATH に足す"
  report_case 'exit=0 npm install -g --prefix /runner-temp/yarn @yarnpkg/cli-dist@4.11.0 PATH+=/runner-temp/yarn/bin' \
    "$(typescript_step_result yarn "$yarn_step" '{"packageManager":"yarn@4.11.0+sha512.abc"}')" \
    "packageManager が yarn 2 以降なら、ハッシュを除いた版の @yarnpkg/cli-dist を入れ、PATH に足す"
  report_case exit=1 "$(typescript_step_result yarn "$yarn_step" '{"name":"x"}')" \
    "packageManager が無ければ、yarn を入れずに失敗する"
  report_case exit=1 "$(typescript_step_result yarn "$yarn_step" '{"packageManager":"pnpm@10.0.0"}')" \
    "packageManager が yarn 以外なら、yarn を入れずに失敗する"
  report_case exit=0 "$(typescript_step_result bun "$bun_version_step" '{"packageManager":"bun@1.3.0"}')" \
    "packageManager に bun の版があれば通す"
  report_case exit=1 "$(typescript_step_result bun "$bun_version_step" '{"name":"x"}')" \
    "packageManager が無ければ、bun を入れる前に失敗する"
  report_case exit=1 "$(typescript_step_result bun "$bun_version_step" '{"packageManager":"bun@latest"}')" \
    "packageManager の bun が版でなければ、bun を入れる前に失敗する"
  report_case 'exit=0 npm install -g --prefix /runner-temp/yarn @yarnpkg/cli-dist@4.0.0-rc.42 PATH+=/runner-temp/yarn/bin' \
    "$(typescript_step_result yarn "$yarn_step" '{"packageManager":"yarn@4.0.0-rc.42"}')" \
    "packageManager の yarn がプレリリース版なら、その版を入れ、PATH に足す"
  report_case exit=0 "$(typescript_step_result bun "$bun_version_step" '{"packageManager":"bun@1.3.0-canary.1"}')" \
    "packageManager の bun がプレリリース版でも通す"
else
  report_unrunnable 走る "jq が無い" "yarn・bun の版を読む準備手順"
fi

report_case 'exit=0 yarn install --frozen-lockfile' \
  "$(typescript_step_result yarn '依存を入れる（yarn）' '{"packageManager":"yarn@1.22.22"}')" "yarn 1 の依存は --frozen-lockfile で入れる"
report_case 'exit=0 yarn install --immutable' \
  "$(typescript_step_result yarn '依存を入れる（yarn）' '{"packageManager":"yarn@4.11.0"}')" "yarn 2 以降の依存は --immutable で入れる"

# macOS で走らせる検査（xcodebuild）。ci-xcode は xcodebuild と fixture-tool に、別々の準備手順を持つ。
xcode_check="xcodebuild test -project App.xcodeproj -scheme 'My App' -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO"
macos_workflow=.github/workflows/stack-checks-macos.yml
mkdir -p "$fixture_library/ci-xcode"
printf '%s\n' '{"name":"ci-xcode","rules":[],"ci_setup":{"xcodebuild":[{"name":"macOS の準備","run":"true macos"}],"fixture-tool":[{"name":"Linux の準備","run":"true linux"}]}}' >"$fixture_library/ci-xcode/stack.json"

new_repo
apply_with_checks '["ci-xcode"]' "[\"$xcode_check\",\"fixture-tool --check\"]"
report_case "[\"Checkout\",\"macOS の準備\",\"$xcode_check\"]" "$(workflow_steps_of stack-checks-macos.yml names)" \
  "xcodebuild の検査コマンドは stack-checks-macos.yml で走らせる"

new_repo
apply_with_checks '["ci-xcode"]' "[\"$xcode_check\"]"
report_case absent "$(link_state_of .github/workflows/stack-checks.yml)" "CI で走らせるのが xcodebuild だけなら stack-checks.yml を書き出さない"

new_repo
apply_with_checks '["ci-xcode"]' "[\"$xcode_check\",\"fixture-tool --check\"]"
report_case '["Checkout","Linux の準備","fixture-tool --check"]' "$(stack_checks_of names)" "xcodebuild の検査コマンドは stack-checks.yml に入れない"

new_repo
apply_with_checks '["ci-xcode"]' '["fixture-tool --check"]'
report_case absent "$(link_state_of "$macos_workflow")" "xcodebuild の検査コマンドが無ければ stack-checks-macos.yml を書き出さない"

new_repo
apply_with_checks '["ci-xcode"]' "[\"$xcode_check\",\"fixture-tool --check\"]"
report_case 'stack-checks.yml:ubuntu-24.04 stack-checks-macos.yml:macos-26' \
  "$(for name in stack-checks.yml stack-checks-macos.yml; do printf '%s:%s\n' "$name" "$(sed -n 's/^    runs-on: //p' "$repo/.github/workflows/$name" 2>/dev/null)"; done | paste -sd ' ')" \
  "stack-checks.yml は ubuntu、stack-checks-macos.yml は macOS の runner で走らせる"

new_repo
apply_with_checks '["ci-xcode"]' "[\"$xcode_check\",\"fixture-tool --check\"]"
report_case 2 "$(sed -n 's/^  group: //p' "$repo"/.github/workflows/stack-checks.yml "$repo"/.github/workflows/stack-checks-macos.yml 2>/dev/null | sort -u | wc -l | tr -d ' ')" \
  "stack-checks.yml と stack-checks-macos.yml の concurrency の group は別で、互いを取り消さない"

new_repo
answer_checks '["ci-alpha"]' "[\"other-tool --check\",\"fixture-tool --check\",\"$xcode_check\"]"
report_case '["ci_setup/other-tool","ci_setup/xcodebuild"]' "$(planned ci-unprepared-paths)" \
  "準備手順の無いツールは、どちらの runner のものも ci-unprepared に出す"

new_repo
printf '{"stacks":["swift"],"package_manager":null,"check_commands":["%s"],"ambiguous":[],"github":null}\n' "$xcode_check" >"$detect_json"
run_scaffold apply "$real_library" >/dev/null
report_case "[\"Checkout\",\"$xcode_check\"]" "$(workflow_steps_of stack-checks-macos.yml names)" \
  "実ライブラリで swift を選ぶと、準備の step を置かずに xcodebuild の検査を macOS の CI に入れる"

new_repo
report_case 0 "$(plan_exit_code_with_answers '{"summary":"テスト用のリポジトリ","check_commands":[]}' \
  '{"stacks":[],"package_manager":null,"check_commands":[],"ambiguous":[{"kind":"xcode-scheme","candidates":[{"path":"App.xcodeproj","schemes":[]}]}],"github":null}')" \
  "ambiguous xcode-scheme は、xcodebuild を入れない check_commands の答えでも解ける"

# ---- harness-sync（init の記録・sync-plan・sync-diff・sync-apply） ----

changed_library_dir="$work/library2"
choices_json="$work/choices.json"
library_line='ライブラリが足した行'
local_line='対象リポジトリが足した行'
fake_sha=1111111111111111111111111111111111111111
other_fake_sha=2222222222222222222222222222222222222222
old_pre_push="$work/pre-push.old"
new_pre_push="$work/pre-push.new"
printf '%s\n' '#!/usr/bin/env bash' '# 古い pre-push' >"$old_pre_push"

# プラグインの写しを作る（.git も __pycache__ も持たない）。
#
# @param $1 写す先（無いこと）
plugin_copy() {
  mkdir -p "$(dirname "${1:?}")"
  cp -R "$plugin_root" "$1"
  rm -rf "${1:?}/scaffold/__pycache__"
}

# 写したプラグインの scaffold.py で、フィクスチャのライブラリを使って apply する。
#
# @param $1 プラグインのディレクトリ
apply_from() {
  python3 "$1/scaffold/scaffold.py" apply "$repo" --detect "$detect_json" --answers "$answers_json" \
    --library "$fixture_library" >/dev/null 2>&1
}

# CLAUDE_CONFIG_DIR の installed_plugins.json を書く。
#
# @param $1 中身
installed_plugins() {
  printf '%s\n' "$1" >"$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json"
}

# installed_plugins.json の entry を 1 つ書く。
#
# @param $1 installPath
# @param $2 gitCommitSha
installed_entry() {
  printf '{"scope":"user","installPath":"%s","version":"0.1.0","gitCommitSha":"%s"}' "$1" "$2"
}

# git の作業ツリーを作って commit する。
#
# @param $1 在る作業ツリー
# @param $@ 残りは `git init` に渡す引数
commit_tree() {
  local tree="$1"
  shift
  fixture_git "$tree" init -q "$@"
  fixture_git "$tree" add -A
  fixture_git "$tree" commit -q -m fixture
}

# harness/scaffold.json から 1 つの値を取り出す（文字列はそのまま、他は JSON）。キーが無い・ファイルが無いなら `absent`。
#
# @param $1 Python の式（`record` が読んだ JSON）
record_value() {
  [ -f "$repo/harness/scaffold.json" ] || {
    printf 'absent'
    return 0
  }
  python3 -c '
import json, sys
record = json.load(open(sys.argv[1], encoding="utf-8"))
try:
    value = eval(sys.argv[2])
except KeyError:
    value = "absent"
print(value if isinstance(value, str) else json.dumps(value, ensure_ascii=False, separators=(",", ":")))
' "$repo/harness/scaffold.json" "$1" 2>/dev/null || printf 'error(json)'
}

# harness/scaffold.json を書き換える。
#
# @param $1 Python の文（`record` が読んだ JSON。書き換えた `record` を書き戻す。`sys.argv[3:]` に残りの引数）
edit_record() {
  python3 -c '
import json, sys
path = sys.argv[1]
record = json.load(open(path, encoding="utf-8"))
exec(sys.argv[2])
open(path, "w", encoding="utf-8").write(json.dumps(record, ensure_ascii=False, indent=2, sort_keys=True) + "\n")
' "$repo/harness/scaffold.json" "$@"
}

# ファイルの中身の sha256 を書く。
#
# @param $1 ファイル
sha_of_file() {
  sha256sum "$1" | cut -d' ' -f1
}

# 文字列（改行を足さない）の sha256 を書く。
#
# @param $1 文字列
sha_of_text() {
  printf '%s' "$1" | sha256sum | cut -d' ' -f1
}

# 対象リポジトリのファイルの末尾に 1 行足す。
#
# @param $1 対象リポジトリからの相対パス
# @param $2 足す行
append_to_repo() {
  printf '%s\n' "$2" >>"$repo/$1"
}

# 対象リポジトリの中のパスを消す（ディレクトリなら中身ごと）。
#
# @param $1 対象リポジトリからの相対パス
remove_from_repo() {
  rm -rf "${repo:?}/${1:?}"
}

# 対象リポジトリを作り直し、フィクスチャのライブラリで apply する。
#
# @param $1 detect の stacks の JSON（既定は `[]`）
applied_repo() {
  new_repo
  printf '{"stacks":%s,"package_manager":null,"check_commands":[],"ambiguous":[],"github":null}\n' "${1:-[]}" >"$detect_json"
  run_scaffold apply >/dev/null
}

# フィクスチャのライブラリを、変えずに `$changed_library_dir` へ写す。
copy_library() {
  rm -rf "${changed_library_dir:?}"
  cp -R "$fixture_library" "$changed_library_dir"
}

# 写したライブラリのファイルの末尾に 1 行足す。
#
# @param $1 写したライブラリからの相対パス
# @param $2 足す行（既定は `library_line`）
change_library_file() {
  printf '%s\n' "${2:-$library_line}" >>"$changed_library_dir/$1"
}

# フィクスチャのライブラリを写し、common の coding/coding.md だけを変える。
changed_library() {
  copy_library
  change_library_file common/rules/coding/coding.md
}

# 写したライブラリのスタックに規約を足し、stack.json の rules にも足す。
#
# @param $1 スタック
# @param $2 rules/ からの相対パス
# @param $3 中身
add_library_rule() {
  mkdir -p "$(dirname "$changed_library_dir/$1/rules/$2")"
  printf '%s\n' "$3" >"$changed_library_dir/$1/rules/$2"
  python3 -c '
import json, sys
path = sys.argv[1]
stack = json.load(open(path, encoding="utf-8"))
stack["rules"] = sorted(stack["rules"] + [sys.argv[2]])
open(path, "w", encoding="utf-8").write(json.dumps(stack) + "\n")
' "$changed_library_dir/$1/stack.json" "$2"
}

# 写したライブラリのスタックから規約を消し、stack.json の rules からも消す。
#
# @param $1 スタック
# @param $2 rules/ からの相対パス
remove_library_rule() {
  rm -f "${changed_library_dir:?}/${1:?}/rules/${2:?}"
  python3 -c '
import json, sys
path = sys.argv[1]
stack = json.load(open(path, encoding="utf-8"))
stack["rules"] = [rule for rule in stack["rules"] if rule != sys.argv[2]]
open(path, "w", encoding="utf-8").write(json.dumps(stack) + "\n")
' "$changed_library_dir/$1/stack.json" "$2"
}

# sync のサブコマンドを対象リポジトリへ当てる（ライブラリは写したライブラリ。後ろの引数の --library が優先する）。
#
# @param $1 サブコマンド（sync-plan / sync-diff / sync-apply）
# @param $@ 残りはサブコマンドへ渡す引数
run_sync() {
  local command="$1"
  shift
  python3 "$scaffold" "$command" "$repo" --library "$changed_library_dir" "$@"
}

# sync-plan を当て、出力から値を取り出す。sync-plan が 0 以外で終わったら `error(exit=N)`。
#
# @param $1 projector のモード
# @param $@ 残りは、`--library` で始まるなら sync-plan へ渡す 2 語、そうでなければ projector の引数
synced() {
  local output status mode="$1" plan_args=()
  shift
  if [ "${1:-}" = --library ]; then
    plan_args=("$1" "$2")
    shift 2
  fi
  output="$(run_sync sync-plan "${plan_args[@]}" 2>/dev/null)"
  status=$?
  if [ "$status" -ne 0 ]; then
    printf 'error(exit=%s)' "$status"
    return 0
  fi
  printf '%s' "$output" | python3 -c "$projector" "$mode" "$@" 2>/dev/null || printf 'error(json)'
}

# sync-plan の終了コードを書く。
sync_plan_exit_code() {
  run_sync sync-plan >/dev/null 2>&1
  printf '%s' "$?"
}

# sync-plan を当て、出力の choices_template を `choices_json` に書く（字下げ 2）。終了コードを `plan_status` に残す
# （出力が読めなければ `json`）。前のケースの choices を使い回さないよう、先に `{}` に戻す。
plan_choices() {
  local output
  printf '%s\n' '{}' >"$choices_json"
  output="$(run_sync sync-plan 2>/dev/null)"
  plan_status=$?
  [ "$plan_status" -eq 0 ] || return 0
  printf '%s' "$output" | python3 -c '
import json, sys
template = json.load(sys.stdin)["choices_template"]
open(sys.argv[1], "w", encoding="utf-8").write(json.dumps(template, ensure_ascii=False, indent=2) + "\n")
' "$choices_json" 2>/dev/null || plan_status=json
}

# `choices_json` の選択を埋める・崩す。キーの無いパスは `{"choice": null, "generated": null}` から始める。
#
# @param $@ `<パス>=<選択>`（choice を置く）/ `<パス>.generated=<値>`（generated を置く。`null` は null、`drop` はキーを消す）/
#           `-<パス>`（そのパスを消す）
fill_choices() {
  python3 -c '
import json, sys
path = sys.argv[1]
choices = json.load(open(path, encoding="utf-8"))
for operation in sys.argv[2:]:
    if operation.startswith("-"):
        choices.pop(operation[1:], None)
        continue
    key, value = operation.split("=", 1)
    if key.endswith(".generated"):
        entry = choices.setdefault(key[: -len(".generated")], {"choice": None, "generated": None})
        if value == "drop":
            entry.pop("generated", None)
            continue
        entry["generated"] = None if value == "null" else value
        continue
    choices.setdefault(key, {"choice": None, "generated": None})["choice"] = value
open(path, "w", encoding="utf-8").write(json.dumps(choices, ensure_ascii=False, indent=2) + "\n")
' "$choices_json" "$@"
}

# sync-plan で choices を作り、選択を埋めて sync-apply を当てる。
#
# @param $@ `fill_choices` の引数
apply_choices() {
  plan_choices
  fill_choices "$@"
  run_sync sync-apply --choices "$choices_json" >/dev/null 2>&1
}

# 対象リポジトリのパスの状態を 1 語で書く（symlink は `link:<向き先>`、通常ファイルは sha256、ディレクトリは `dir`、無ければ `absent`）。
#
# @param $1 対象リポジトリからの相対パス
path_digest() {
  if [ -L "$repo/$1" ]; then
    printf 'link:%s' "$(readlink "$repo/$1")"
    return 0
  fi
  if [ -f "$repo/$1" ]; then
    sha_of_file "$repo/$1"
    return 0
  fi
  if [ -d "$repo/$1" ]; then
    printf 'dir'
    return 0
  fi
  printf 'absent'
}

# 前後の状態が同じなら `same`、違えば `changed` を書く。
#
# @param $1 前
# @param $2 後
same_or_changed() {
  if [ "$1" = "$2" ]; then
    printf 'same'
  else
    printf 'changed'
  fi
}

# 埋めてある `choices_json` で sync-apply を当て、`<exit>:<正しい take の対象>:<拒むべき対象>:<scaffold.json>` を書く
# （拒むべき対象を省くと `<exit>:<正しい take の対象>:<scaffold.json>`）。各値は書く前と同じなら `same`、違えば `changed`。
# 先の plan_choices が 0 以外で終わっていたら `error(sync-plan=N)`。
#
# @param $1 正しい take の対象
# @param $2 拒むべき対象（省いてよい）
apply_tuple() {
  local take_before reject_before="" record_before status reject_part=""
  if [ "$plan_status" != 0 ]; then
    printf 'error(sync-plan=%s)' "$plan_status"
    return 0
  fi
  take_before="$(path_digest "$1")"
  [ -n "${2:-}" ] && reject_before="$(path_digest "$2")"
  record_before="$(path_digest harness/scaffold.json)"
  run_sync sync-apply --choices "$choices_json" >/dev/null 2>&1
  status=$?
  [ -n "${2:-}" ] && reject_part=":$(same_or_changed "$reject_before" "$(path_digest "$2")")"
  printf '%s:%s%s:%s' "$status" "$(same_or_changed "$take_before" "$(path_digest "$1")")" "$reject_part" \
    "$(same_or_changed "$record_before" "$(path_digest harness/scaffold.json)")"
}

# 対象リポジトリのファイルが、新しい中身・古い中身のどちらと同じかを書く（`new` / `old` / `other` / `absent`）。
#
# @param $1 対象リポジトリからの相対パス
# @param $2 新しい中身のファイル
# @param $3 古い中身のファイル
same_as() {
  if [ ! -f "$repo/$1" ]; then
    printf 'absent'
    return 0
  fi
  if cmp -s "$repo/$1" "$2"; then
    printf 'new'
    return 0
  fi
  if cmp -s "$repo/$1" "$3"; then
    printf 'old'
    return 0
  fi
  printf 'other'
}

# scaffold.json の files にあるそのパスの sha256 が、新しい中身・古い中身のどちらのものかを書く（`new` / `old` / `other` / `absent`）。
#
# @param $1 対象リポジトリからの相対パス
# @param $2 新しい中身のファイル
# @param $3 古い中身のファイル
recorded_state() {
  local recorded
  recorded="$(record_value "record[\"files\"][\"$1\"]")"
  if [ "$recorded" = absent ]; then
    printf 'absent'
    return 0
  fi
  if [ "$recorded" = "$(sha_of_file "$2")" ]; then
    printf 'new'
    return 0
  fi
  if [ "$recorded" = "$(sha_of_file "$3")" ]; then
    printf 'old'
    return 0
  fi
  printf 'other'
}

# 対象リポジトリにそのパスがあるかを書く（`present` / `absent`）。
#
# @param $1 対象リポジトリからの相対パス
presence_of() {
  if [ -e "$repo/$1" ] || [ -L "$repo/$1" ]; then
    printf 'present'
  else
    printf 'absent'
  fi
}

# scaffold.json の files にそのパスがあるかを書く（`present` / `absent`）。
#
# @param $1 対象リポジトリからの相対パス
recorded_presence_of() {
  if [ "$(record_value "record[\"files\"][\"$1\"]")" = absent ]; then
    printf 'absent'
  else
    printf 'present'
  fi
}

# templates とフィクスチャのライブラリで、init の時点のプラグインを `$work/base-plugin` に組んで、そのパスを書く。
base_plugin() {
  rm -rf "${work:?}/base-plugin"
  mkdir -p "$work/base-plugin/scaffold"
  cp -R "$fixture_library" "$work/base-plugin/library"
  cp -R "$plugin_root/scaffold/templates" "$work/base-plugin/scaffold/templates"
  printf '%s' "$work/base-plugin"
}

# sync-plan で choices を作り、sync-diff を当てて標準出力を書く（標準エラーは捨てる）。
#
# @param $@ sync-diff へ足す引数
planned_diff() {
  plan_choices
  run_sync sync-diff --choices "$choices_json" "$@" 2>/dev/null
}

# 出力にすべての文字列が入っていれば `present`、1 つでも欠ければ `absent` を書く。
#
# @param $1 出力
# @param $@ 残りは探す文字列
mentions_all() {
  local output="$1" needle
  shift
  for needle in "$@"; do
    printf '%s\n' "$output" | grep -qF -- "$needle" || {
      printf 'absent'
      return 0
    }
  done
  printf 'present'
}

# 埋めてある `choices_json` で sync-diff を当て、`<exit>:<標準出力が空なら empty、でなければ written>` を書く。
diff_exit_and_output() {
  local output status
  output="$(run_sync sync-diff --choices "$choices_json" 2>/dev/null)"
  status=$?
  if [ -z "$output" ]; then
    printf '%s:empty' "$status"
  else
    printf '%s:written' "$status"
  fi
}

head_sha="$(git -C "$plugin_root" rev-parse HEAD)"
copied_plugin="$work/plugin-copy"
plugin_copy "$copied_plugin"

# R: init の記録（apply）

new_repo
printf '%s\n' '{"stacks":[],"package_manager":"pnpm","check_commands":["pnpm run test:run"],"ambiguous":[],"github":null}' >"$detect_json"
run_scaffold apply >/dev/null
report_case '["pnpm run test:run"]' "$(record_value 'record["check_commands"]')" \
  "answers で上書きしていない check_commands は、detect の値が scaffold.json に残る"

new_repo
printf '%s\n' '{"stacks":[],"package_manager":"pnpm","check_commands":["pnpm run test:run"],"ambiguous":[],"github":null}' >"$detect_json"
printf '%s\n' '{"summary":"テスト用のリポジトリ","check_commands":["make check"]}' >"$answers_json"
run_scaffold apply >/dev/null
report_case '["make check"]' "$(record_value 'record["check_commands"]')" \
  "answers で check_commands を上書きしたときは answers の値が scaffold.json に残る"

new_repo
run_scaffold apply >/dev/null
report_case "$head_sha" "$(record_value 'record["source_commit"]')" \
  "ルートに marketplace.json を持つ git 作業ツリーのプラグインから書き出すと、source_commit はその HEAD"

new_repo
installed_plugins "{\"version\":2,\"plugins\":{\"harness-core@agent-harness\":[$(installed_entry "$copied_plugin" "$fake_sha")]}}"
apply_from "$copied_plugin"
report_case "$fake_sha" "$(record_value 'record["source_commit"]')" \
  ".git を持たない写しから書き出すと、source_commit は installed_plugins.json で installPath が一致する entry の gitCommitSha"

new_repo
installed_plugins "{\"version\":2,\"plugins\":{\"harness-core@agent-harness\":[$(installed_entry "$work/elsewhere" "$fake_sha")]}}"
apply_from "$copied_plugin"
report_case null "$(record_value 'record["source_commit"]')" \
  "installPath の一致する entry が無く .git も無ければ source_commit は null"

new_repo
dotfiles="$work/dotfiles"
plugin_copy "$dotfiles/plugins/cache/agent-harness/harness-core/0.1.0"
commit_tree "$dotfiles"
apply_from "$dotfiles/plugins/cache/agent-harness/harness-core/0.1.0"
report_case null "$(record_value 'record["source_commit"]')" \
  "ルートに marketplace.json の無い git 作業ツリー（ドットファイルの repo の下のキャッシュ）の HEAD は source_commit に使わない"

new_repo
installed_plugins '{"version":2,"plugins":'
apply_from "$copied_plugin"
report_case null "$(record_value 'record["source_commit"]')" \
  "installed_plugins.json が JSON として読めなくても落ちず、.git の無い写しでは source_commit は null"

new_repo
ln -s "$copied_plugin" "$work/plugin-copy-link"
installed_plugins "{\"version\":2,\"plugins\":{\"harness-core@agent-harness\":[$(installed_entry "$work/plugin-copy-link" "$fake_sha")]}}"
apply_from "$copied_plugin"
report_case "$fake_sha" "$(record_value 'record["source_commit"]')" \
  "installPath が symlink を通した綴りでも、resolve して一致した entry の gitCommitSha を source_commit に使う"

new_repo
put .claude/settings.json '{"enabledPlugins":'
run_scaffold apply >/dev/null
report_case absent "$(recorded_presence_of .claude/settings.json)" \
  "init で .claude/settings.json が JSON として読めず conflict のとき、files に .claude/settings.json は入らない"

new_repo
sha256_market="$work/sha256-market"
mkdir -p "$sha256_market/.claude-plugin"
cp "$plugin_root/../../.claude-plugin/marketplace.json" "$sha256_market/.claude-plugin/marketplace.json"
plugin_copy "$sha256_market/plugins/harness-core"
commit_tree "$sha256_market" --object-format=sha256
apply_from "$sha256_market/plugins/harness-core"
sha256_head="$(git -C "$sha256_market" rev-parse HEAD)"
report_case 64 "${#sha256_head}" "SHA-256 の作業ツリーの HEAD は 64 桁(下のケースの前提)"
report_case "$sha256_head" "$(record_value 'record["source_commit"]')" \
  "SHA-256 の作業ツリー（toplevel に marketplace.json）から書き出すと、source_commit はその 64 桁の HEAD"

new_repo
installed_plugins "{\"version\":2,\"plugins\":{\"harness-core@agent-harness\":[$(installed_entry "$copied_plugin" "$fake_sha"),$(installed_entry "$copied_plugin" "$other_fake_sha")]}}"
apply_from "$copied_plugin"
report_case null "$(record_value 'record["source_commit"]')" \
  "installPath が一致する entry が 2 つあり gitCommitSha が違うと、.git の無い写しでは source_commit は null"

new_repo
installed_plugins "{\"version\":2,\"plugins\":{\"harness-core@agent-harness\":[$(installed_entry "$copied_plugin" abc1234)]}}"
apply_from "$copied_plugin"
report_case null "$(record_value 'record["source_commit"]')" \
  "installPath が一致する entry の gitCommitSha が commit の形でない（短い sha）と使わず、.git の無い写しでは source_commit は null"

# S: sync-plan（フィクスチャのライブラリで apply した後、写したライブラリを変えて当てる）

new_repo
printf '{"stacks":["ci-xcode"],"package_manager":null,"check_commands":["%s","fixture-tool --check"],"ambiguous":[],"github":null}\n' "$xcode_check" >"$detect_json"
copy_library
printf '%s\n' '{"name":"ci-xcode","rules":[],"ci_setup":{"fixture-tool":[{"name":"Linux の準備","run":"true linux"}]}}' >"$changed_library_dir/ci-xcode/stack.json"
run_scaffold apply "$changed_library_dir" >/dev/null
copy_library
report_case "[\"$macos_workflow\"]" "$(synced paths)" \
  "xcodebuild を CI に入れない版で書き出したリポジトリに、sync-plan は stack-checks-macos.yml だけを出す"
report_case added "$(synced action-of "$macos_workflow")" "xcodebuild を CI に入れない版で書き出したリポジトリに、stack-checks-macos.yml は added で出る"

applied_repo
changed_library
report_case upstream-changed "$(synced action-of rules/coding/coding.md)" "ライブラリだけ変わった規約は upstream-changed"

applied_repo
append_to_repo rules/naming/naming.md "$local_line"
changed_library
report_case '["rules/coding/coding.md"]' "$(synced paths)" "対象だけ変えた規約は出ず、同じ入力でライブラリだけ変えた規約だけが出る"

applied_repo
changed_library
report_case '["rules/coding/coding.md"]' "$(synced paths)" \
  "ライブラリの変更で常時ロードの行が増えても always-loaded-cap と symlink は出ない"

applied_repo
put .claude/settings.json '{"permissions":{"allow":["Bash(ls)"]}}'
changed_library
report_case '["rules/coding/coding.md"]' "$(synced paths)" "対象で .claude/settings.json を書き換えても出ない"

applied_repo
append_to_repo rules/coding/coding.md "$local_line"
changed_library
report_case both-changed "$(synced action-of rules/coding/coding.md)" "両方が違う中身に変わった規約は both-changed"

applied_repo
append_to_repo rules/coding/coding.md "$library_line"
changed_library
report_case converged "$(synced action-of rules/coding/coding.md)" "両方が同じ中身に変わった規約は converged"

applied_repo
copy_library
add_library_rule common zz-new.md '# ライブラリに足された規約'
report_case added "$(synced action-of rules/zz-new.md)" "ライブラリに足された規約で対象に無いものは added"

applied_repo
copy_library
add_library_rule common zz-new.md '# ライブラリに足された規約'
report_case upstream-changed "$(synced action-of AGENTS.md)" \
  "ライブラリに規約が足されると AGENTS.md（@rules/ の並び）も upstream-changed"

applied_repo
copy_library
add_library_rule common zz-new.md '# ライブラリに足された規約'
put rules/zz-new.md '# 対象リポジトリが置いていた同じ名前の規約'
report_case both-changed:unrecorded "$(synced action-of rules/zz-new.md)" \
  "ライブラリに足された規約と同じパスに違う中身があれば both-changed（unrecorded）"

applied_repo
copy_library
remove_library_rule common naming/naming.md
report_case removed "$(synced action-of rules/naming/naming.md)" "ライブラリから消えた規約は、対象が変わっていなければ removed"

applied_repo
append_to_repo rules/naming/naming.md "$local_line"
copy_library
remove_library_rule common naming/naming.md
report_case removed:local-changed "$(synced action-of rules/naming/naming.md)" \
  "ライブラリから消えた規約は、対象が変わっていれば removed（local-changed）"

applied_repo
remove_from_repo rules/coding/coding.md
changed_library
report_case both-changed:deleted-locally "$(synced action-of rules/coding/coding.md)" \
  "記録にあり対象で消したファイルをライブラリが変えたら both-changed（deleted-locally）"

applied_repo
changed_library
report_case "$head_sha" "$(synced top recorded_commit)" "sync-plan の recorded_commit は init で記録した source_commit"

new_repo
copy_library
report_case 2 "$(sync_plan_exit_code)" "harness/scaffold.json が無いと sync-plan は exit 2"

applied_repo
edit_record 'record.pop("check_commands", None)'
copy_library
report_case 2 "$(sync_plan_exit_code)" "scaffold.json に check_commands が無い（#28 より前の init）と sync-plan は exit 2"

new_repo
put rules/naming/naming.md '# 対象リポジトリが持っていた naming.md'
run_scaffold apply >/dev/null
append_to_repo rules/coding/coding.md "$local_line"
copy_library
report_case absent "$(synced actions)" \
  "ライブラリが変わっていなければ、対象だけ変えた規約と init で conflict を残した規約があっても actions は空"

new_repo
run_scaffold apply "$real_library" >/dev/null
report_case absent "$(synced actions --library "$real_library")" "実ライブラリで apply した直後の sync-plan は actions が空"

applied_repo
remove_from_repo rules/naming/naming.md
copy_library
remove_library_rule common naming/naming.md
report_case converged "$(synced action-of rules/naming/naming.md)" "記録にあり、ライブラリから消え、対象でも消した規約は converged"

new_repo
mkdir -p "$repo/.claude/rules"
run_scaffold apply >/dev/null
changed_library
report_case '["rules/coding/coding.md"]' "$(synced paths)" \
  ".claude/rules がディレクトリのまま残ったリポジトリでも、ライブラリだけ変えた規約だけが出る"

applied_repo
remove_from_repo rules/coding/coding.md
mkdir -p "$repo/rules/coding/coding.md"
changed_library
report_case both-changed:not-regular "$(synced action-of rules/coding/coding.md)" \
  "対象で規約のパスがディレクトリになっているのをライブラリが変えたら both-changed（not-regular）"

applied_repo
edit_record 'record["source_commit"] = "abc1234"'
copy_library
report_case 2 "$(sync_plan_exit_code)" "source_commit が null でも 40 桁・64 桁の 16 進でもない scaffold.json は exit 2"

applied_repo
edit_record 'record["files"]["rules/coding/coding.md"] = "abc"'
copy_library
report_case 2 "$(sync_plan_exit_code)" "files の値が 64 桁の 16 進でない scaffold.json は exit 2"

applied_repo
edit_record 'record["check_commands"] = "npm test"'
copy_library
report_case 2 "$(sync_plan_exit_code)" "check_commands が文字列のリストでない scaffold.json は exit 2"

printf '%s\n' '# リポジトリの外のファイル' >"$work/outside"

applied_repo
edit_record 'record["files"]["../outside"] = sys.argv[3]' "$(sha_of_file "$work/outside")"
copy_library
report_case 2 "$(sync_plan_exit_code)" \
  "files のキーに ../outside を持つ scaffold.json は exit 2（ライブラリから消えた規約の removed と同じ形にしても読まない）"

applied_repo
edit_record 'record["files"][sys.argv[3]] = sys.argv[4]' "$work/outside" "$(sha_of_file "$work/outside")"
copy_library
report_case 2 "$(sync_plan_exit_code)" "files のキーに絶対パスを持つ scaffold.json は exit 2"

applied_repo
put .git/hooks/pre-push '# .git の下のファイル'
edit_record 'record["files"][".git/hooks/pre-push"] = sys.argv[3]' "$(sha_of_file "$repo/.git/hooks/pre-push")"
copy_library
report_case 2 "$(sync_plan_exit_code)" "files のキーに .git/ の下のパスを持つ scaffold.json は exit 2"

applied_repo
edit_record 'record["files"]["."] = sys.argv[3]' "$(sha_of_text .)"
copy_library
report_case 2 "$(sync_plan_exit_code)" "files のキーに . を持つ scaffold.json は exit 2"

applied_repo
edit_record 'record["check_commands"] = ["fixture-tool ${{ github.token }}"]'
copy_library
report_case 2 "$(sync_plan_exit_code)" "check_commands に \${{ を含む scaffold.json は exit 2"

applied_repo
remove_from_repo CLAUDE.md
printf '%s' OTHER.md >"$repo/CLAUDE.md"
edit_record 'record["files"]["CLAUDE.md"] = sys.argv[3]' "$(sha_of_text OTHER.md)"
copy_library
report_case both-changed:not-regular "$(synced action-of CLAUDE.md)" \
  "CLAUDE.md が記録の向き先と同じ文字列を中身に持つ通常ファイルなら、記録と違う向き先のとき both-changed（not-regular）"

applied_repo
edit_record 'record["files"]["harness/githooks/pre-push"] = sys.argv[3]' "$(sha_of_file "$old_pre_push")"
rm -rf "${work:?}/outside-githooks"
mkdir -p "$work/outside-githooks"
cp "$old_pre_push" "$work/outside-githooks/pre-push"
remove_from_repo harness/githooks
ln -s "$work/outside-githooks" "$repo/harness/githooks"
copy_library
report_case both-changed:not-regular "$(synced action-of harness/githooks/pre-push)" \
  "harness/githooks がリポジトリの外のディレクトリへの symlink なら、ライブラリが変えた pre-push は both-changed（not-regular）"

applied_repo
edit_record 'record["source_commit"] = sys.argv[3]' "$(sha_of_text sha256-object-format)"
copy_library
report_case 0 "$(sync_plan_exit_code)" "source_commit が 64 桁の 16 進の scaffold.json は受け入れる"

applied_repo
changed_library
report_case "$(sha_of_file "$changed_library_dir/common/rules/coding/coding.md")" "$(synced generated-of rules/coding/coding.md)" \
  "upstream-changed の choices_template の generated は新しい生成物の sha256"

applied_repo
cp "$repo/rules/coding/coding.md" "$work/coding-copy.md"
remove_from_repo rules/coding/coding.md
ln -s "$work/coding-copy.md" "$repo/rules/coding/coding.md"
changed_library
report_case both-changed:not-regular "$(synced action-of rules/coding/coding.md)" \
  "symlink 2 パス以外の規約が記録と同じ中身のファイルへの symlink なら、ライブラリが変えると both-changed（not-regular）"

applied_repo
copy_library
add_library_rule common zz-new.md '# ライブラリに足された規約'
put rules/zz-new.md '# ライブラリに足された規約'
report_case converged "$(synced action-of rules/zz-new.md)" \
  "ライブラリに足された規約と同じ中身のファイルが対象に既にあれば converged"

applied_repo
edit_record 'record["files"][".GIT/hooks/pre-push"] = sys.argv[3]' "$(sha_of_text '# .GIT の下のファイル')"
copy_library
report_case 2 "$(sync_plan_exit_code)" "files のキーに .GIT/ の下のパス（大文字の .git）を持つ scaffold.json は exit 2"

applied_repo
rm -rf "${work:?}/outside-harness"
mv "$repo/harness" "$work/outside-harness"
ln -s "$work/outside-harness" "$repo/harness"
copy_library
report_case 2 "$(sync_plan_exit_code)" \
  "harness/ がリポジトリの外のディレクトリへの symlink なら、scaffold.json を読まずに sync-plan は exit 2"

applied_repo
other_git_tree="$work/other-git-tree"
rm -rf "${other_git_tree:?}"
mkdir -p "$other_git_tree"
printf '%s\n' '# 別のリポジトリ' >"$other_git_tree/README.md"
commit_tree "$other_git_tree"
changed_library
report_case "$head_sha" "$(GIT_DIR="$other_git_tree/.git" synced top current_commit)" \
  "GIT_DIR が別のリポジトリを指していても、sync-plan の current_commit はプラグインの作業ツリーの HEAD"

# D: sync-diff

applied_repo
changed_library
report_case present "$(mentions_all "$(planned_diff)" '--- a/rules/coding/coding.md' '+++ b/rules/coding/coding.md' "+$library_line")" \
  "upstream-changed は a/（対象）→ b/（新しい生成物）の差分を出し、足された行が入る"

applied_repo
append_to_repo rules/coding/coding.md "$local_line"
changed_library
base_diff="$(planned_diff --base-plugin "$(base_plugin)")"
base_diff_got=absent
[ "$(mentions_all "$base_diff" '--- base/rules/coding/coding.md' '+++ new/rules/coding/coding.md' "+$library_line")" = present ] && base_diff_got=lib-only
[ "$base_diff_got" = lib-only ] && [ "$(mentions_all "$base_diff" "$local_line")" = present ] && base_diff_got=mixed
report_case lib-only "$base_diff_got" \
  "both-changed に --base-plugin を渡すと base/ → new/ の差分を出し、そこに対象だけの行は入らない"

applied_repo
append_to_repo rules/coding/coding.md "$local_line"
changed_library
unverified_base="$(base_plugin)"
printf '%s\n' '記録と合わない base の行' >>"$unverified_base/library/common/rules/coding/coding.md"
report_case present "$(mentions_all "$(planned_diff --base-plugin "$unverified_base")" base-unverified)" \
  "base の再生成が記録の sha256 と合わなければ base の差分を出さず base-unverified と書く"

applied_repo
append_to_repo rules/coding/coding.md "$local_line"
changed_library
report_case present "$(mentions_all "$(planned_diff)" '--- a/rules/coding/coding.md' base-unavailable)" \
  "--base-plugin が無いとき both-changed は a/ → b/ の差分と base-unavailable を書く"

applied_repo
copy_library
add_library_rule common zz-new.md '# ライブラリに足された規約'
report_case present "$(mentions_all "$(planned_diff)" '--- /dev/null' '+++ b/rules/zz-new.md')" "added は /dev/null → b/ の差分を出す"

applied_repo
append_to_repo rules/coding/coding.md "$local_line"
changed_library
broken_base="$(base_plugin)"
printf '%s\n' '{"name":"common","rules":' >"$broken_base/library/common/stack.json"
report_case present "$(mentions_all "$(planned_diff --base-plugin "$broken_base")" base-unverified base-library-invalid)" \
  "base のライブラリの stack.json が読めないと、例外で落ちずに base-unverified（base-library-invalid）を書く"

applied_repo
copy_library
add_library_rule common zz-new.md '# ライブラリに足された規約'
put rules/zz-new.md '# 対象リポジトリが置いていた同じ名前の規約'
report_case present "$(mentions_all "$(planned_diff --base-plugin "$(base_plugin)")" '--- a/rules/zz-new.md' 'base-unavailable: unrecorded')" \
  "記録に無いパスの both-changed は、--base-plugin があっても a/ → b/ の差分と base-unavailable: unrecorded を書く"

applied_repo
changed_library
plan_choices
change_library_file common/rules/coding/coding.md 'plan の後にライブラリが足した行'
report_case 2:empty "$(diff_exit_and_output)" "plan の後に写したライブラリを変えると、sync-diff は差分を書かずに exit 2"

applied_repo
changed_library
plan_choices
fill_choices rules/coding/coding.md.generated=null
report_case 2:empty "$(diff_exit_and_output)" \
  "新しい生成物があるパスの generated が null の choices を渡すと、sync-diff は差分を書かずに exit 2"

# A: sync-apply

old_coding="$fixture_library/common/rules/coding/coding.md"
new_coding="$changed_library_dir/common/rules/coding/coding.md"

applied_repo
changed_library
apply_choices rules/coding/coding.md=take
report_case new "$(same_as rules/coding/coding.md "$new_coding" "$old_coding")" "upstream-changed に take を選ぶと、対象が新しい生成物になる"

applied_repo
changed_library
apply_choices rules/coding/coding.md=take
report_case new "$(recorded_state rules/coding/coding.md "$new_coding" "$old_coding")" "take の後の files はそのパスの新しい生成物の sha256"

applied_repo
changed_library
apply_choices rules/coding/coding.md=keep
report_case new "$(recorded_state rules/coding/coding.md "$new_coding" "$old_coding")" \
  "keep を選ぶと files は新しい生成物の sha256 になる（次に出るのはライブラリがまた変わったとき）"

applied_repo
changed_library
apply_choices rules/coding/coding.md=keep
report_case old "$(same_as rules/coding/coding.md "$new_coding" "$old_coding")" "keep を選んだ対象の中身は変わらない"

applied_repo
cp "$repo/harness/githooks/pre-push" "$new_pre_push"
cp "$old_pre_push" "$repo/harness/githooks/pre-push"
chmod 644 "$repo/harness/githooks/pre-push"
edit_record 'record["files"]["harness/githooks/pre-push"] = sys.argv[3]' "$(sha_of_file "$old_pre_push")"
copy_library
apply_choices harness/githooks/pre-push=take
report_case new:755 "$(same_as harness/githooks/pre-push "$new_pre_push" "$old_pre_push"):$(file_mode_of harness/githooks/pre-push)" \
  "記録の sha256 を古い中身に合わせた pre-push に take を選ぶと、新しい生成物になり mode 755"

applied_repo '["scoped-stack"]'
copy_library
remove_library_rule scoped-stack scoped-stack.md
apply_choices rules/scoped-stack.md=take
report_case absent:absent "$(presence_of rules/scoped-stack.md):$(recorded_presence_of rules/scoped-stack.md)" \
  "removed に take を選ぶと対象から消え、files からも消える"

applied_repo
append_to_repo rules/coding/coding.md "$local_line"
changed_library
apply_choices rules/coding/coding.md=keep
report_case new "$(recorded_state rules/coding/coding.md "$new_coding" "$old_coding")" \
  "both-changed に keep を選ぶと、対象は変えずに files を新しい生成物の sha256 にする"

applied_repo
append_to_repo rules/naming/naming.md "$local_line"
changed_library
change_library_file common/rules/naming/naming.md
plan_choices
fill_choices rules/coding/coding.md=take rules/naming/naming.md=take
report_case 2:same:same:same "$(apply_tuple rules/coding/coding.md rules/naming/naming.md)" \
  "both-changed に take を選ぶと、正しい take を混ぜても exit 2 で何も書かない"

applied_repo
changed_library
change_library_file common/rules/naming/naming.md
plan_choices
fill_choices rules/coding/coding.md=take -rules/naming/naming.md
report_case 2:same:same "$(apply_tuple rules/coding/coding.md)" \
  "選択が要るパスの選択が欠けていると、正しい take を混ぜても exit 2 で何も書かない"

applied_repo
append_to_repo rules/naming/naming.md "$local_line"
changed_library
change_library_file common/rules/coding/case-law.md
plan_choices
fill_choices rules/coding/coding.md=take rules/naming/naming.md=take rules/coding/case-law.md=merge
report_case 2:same:same:same "$(apply_tuple rules/coding/coding.md rules/naming/naming.md)" \
  "区分の付いていないパス・take / keep 以外の選択があると、正しい take を混ぜても exit 2 で何も書かない"

applied_repo
edit_record 'record["source_commit"] = sys.argv[3]' "$fake_sha"
changed_library
apply_choices rules/coding/coding.md=take
report_case "$head_sha" "$(record_value 'record["source_commit"]')" \
  "sync-apply が書いた後の scaffold.json の source_commit は今のもの"

applied_repo
changed_library
change_library_file common/rules/naming/naming.md
plan_choices
change_library_file common/rules/naming/naming.md 'plan の後にライブラリが足した行'
fill_choices rules/coding/coding.md=take rules/naming/naming.md=take
report_case 2:same:same:same "$(apply_tuple rules/coding/coding.md rules/naming/naming.md)" \
  "plan の後に写したライブラリの同じ規約を変えると、upstream-changed への take は正しい take を混ぜても exit 2 で何も書かない"

applied_repo
append_to_repo rules/coding/coding.md "$local_line"
changed_library
plan_choices
cp "$new_coding" "$repo/rules/coding/coding.md"
fill_choices rules/coding/coding.md=keep
run_sync sync-apply --choices "$choices_json" >/dev/null 2>&1
merged_status=$?
report_case 0:new "$merged_status:$(recorded_state rules/coding/coding.md "$new_coding" "$old_coding")" \
  "both-changed を手で新しい生成物と同じ中身にしてから keep を選ぶと、exit 0 で files がその sha256 になる"

applied_repo '["scoped-stack"]'
append_to_repo rules/scoped-stack.md "$local_line"
changed_library
remove_library_rule scoped-stack scoped-stack.md
plan_choices
fill_choices rules/coding/coding.md=take rules/scoped-stack.md=take
report_case 2:same:same:same "$(apply_tuple rules/coding/coding.md rules/scoped-stack.md)" \
  "removed（local-changed）に take を選ぶと、正しい take を混ぜても exit 2 で何も書かない"

applied_repo
cp "$repo/harness/githooks/pre-push" "$new_pre_push"
remove_from_repo harness/githooks/pre-push
edit_record 'del record["files"]["harness/githooks/pre-push"]'
copy_library
apply_choices harness/githooks/pre-push=take
report_case new:755 "$(same_as harness/githooks/pre-push "$new_pre_push" "$old_pre_push"):$(file_mode_of harness/githooks/pre-push)" \
  "記録から外して対象から消した pre-push は added で、take を選ぶと新しい生成物が mode 755 で書かれる"

applied_repo
cp "$repo/harness/githooks/pre-push" "$new_pre_push"
remove_from_repo harness/githooks/pre-push
edit_record 'del record["files"]["harness/githooks/pre-push"]'
copy_library
apply_choices harness/githooks/pre-push=keep
report_case absent:new "$(presence_of harness/githooks/pre-push):$(recorded_state harness/githooks/pre-push "$new_pre_push" "$old_pre_push")" \
  "added に keep を選ぶと、対象には書かれず files には新しい生成物の sha256 が入る"

applied_repo '["scoped-stack"]'
copy_library
remove_library_rule scoped-stack scoped-stack.md
apply_choices rules/scoped-stack.md=keep
report_case present:absent "$(presence_of rules/scoped-stack.md):$(recorded_presence_of rules/scoped-stack.md)" \
  "removed に keep を選ぶと、対象のファイルは残り files から消える"

applied_repo '["scoped-stack"]'
remove_from_repo rules/scoped-stack.md
copy_library
remove_library_rule scoped-stack scoped-stack.md
apply_choices
report_case absent "$(recorded_presence_of rules/scoped-stack.md)" \
  "ライブラリから消え対象でも消した規約は、選択が空の sync-apply で files から消える"

applied_repo
remove_from_repo CLAUDE.md
ln -s OTHER.md "$repo/CLAUDE.md"
edit_record 'record["files"]["CLAUDE.md"] = sys.argv[3]' "$(sha_of_text OTHER.md)"
copy_library
apply_choices CLAUDE.md=take
report_case AGENTS.md "$(readlink "$repo/CLAUDE.md")" \
  "記録と向き先を合わせて別の先へ張り替えた CLAUDE.md に take を選ぶと、AGENTS.md への symlink に張り直る"

applied_repo
changed_library
change_library_file common/rules/naming/naming.md
change_library_file common/rules/coding/case-law.md
plan_choices
fill_choices rules/coding/coding.md=take rules/naming/naming.md=take rules/naming/naming.md.generated=drop
report_case 2:same:same:same "$(apply_tuple rules/coding/coding.md rules/naming/naming.md)" \
  "choice が null のまま・generated の欠けた選択があると、正しい take を混ぜても exit 2 で何も書かない"

applied_repo
copy_library
add_library_rule common x/new.md '# 入れ子に足された規約'
put rules/x '# 規約のフォルダと同じ名前のファイル'
plan_choices
fill_choices rules/x/new.md=take AGENTS.md=keep
record_before="$(path_digest harness/scaffold.json)"
failed_write_stderr="$(run_sync sync-apply --choices "$choices_json" 2>&1 >/dev/null)"
failed_write_status=$?
failed_write_trace=no-traceback
printf '%s\n' "$failed_write_stderr" | grep -q Traceback && failed_write_trace=traceback
report_case 2:no-traceback:same \
  "$failed_write_status:$failed_write_trace:$(same_or_changed "$record_before" "$(path_digest harness/scaffold.json)")" \
  "書き出しの途中で OSError になると（added の親がファイル）、exit 2 で traceback を出さず scaffold.json は変わらない"

applied_repo '["scoped-stack"]'
changed_library
remove_library_rule scoped-stack scoped-stack.md
plan_choices
fill_choices rules/coding/coding.md=take rules/scoped-stack.md=take "rules/scoped-stack.md.generated=$(sha_of_text removed)"
report_case 2:same:same:same "$(apply_tuple rules/coding/coding.md rules/scoped-stack.md)" \
  "新しい生成物の無いパスの generated が null でないと、正しい take を混ぜても exit 2 で何も書かない"

applied_repo
changed_library
change_library_file common/rules/naming/naming.md
plan_choices
fill_choices rules/coding/coding.md=take rules/naming/naming.md=take rules/naming/naming.md.generated=null
report_case 2:same:same:same "$(apply_tuple rules/coding/coding.md rules/naming/naming.md)" \
  "新しい生成物のあるパスの generated が null だと、正しい take を混ぜても exit 2 で何も書かない"

applied_repo
changed_library
printf '%s\n' '# 一時名の symlink の先' >"$work/temp-link-target"
temp_target_before="$(sha_of_file "$work/temp-link-target")"
ln -s "$work/temp-link-target" "$repo/rules/coding/.coding.md.harness-sync"
plan_choices
fill_choices rules/coding/coding.md=take
record_before="$(path_digest harness/scaffold.json)"
run_sync sync-apply --choices "$choices_json" >/dev/null 2>&1
temp_status=$?
report_case 2:same:same \
  "$temp_status:$(same_or_changed "$temp_target_before" "$(sha_of_file "$work/temp-link-target")"):$(same_or_changed "$record_before" "$(path_digest harness/scaffold.json)")" \
  "upstream-changed の規約の一時名が既に外への symlink としてあると、take は exit 2 で symlink の先も scaffold.json も変えない"

applied_repo
append_to_repo rules/naming/naming.md "$local_line"
changed_library
plan_choices
fill_choices rules/coding/coding.md=take rules/naming/naming.md=take
report_case 2:same:same:same "$(apply_tuple rules/coding/coding.md rules/naming/naming.md)" \
  "区分の付いていないパスへの take だけがあっても、正しい take を混ぜて exit 2 で何も書かない"

applied_repo
unsynced_before="$(record_value 'record["files"][".claude/settings.json"]'):$(record_value 'record["files"]["harness/records/always-loaded-cap"]')"
changed_library
apply_choices rules/coding/coding.md=take
report_case "$unsynced_before" \
  "$(record_value 'record["files"][".claude/settings.json"]'):$(record_value 'record["files"]["harness/records/always-loaded-cap"]')" \
  "sync-apply の後も、files の .claude/settings.json と always-loaded-cap の記録は init のまま残る"

# ---- library のスタックの githooks（層 2 の検査の書き出しと、pre-push からの呼び出し） ----

hooked_library="$work/hooked-library"
entryless_library="$work/entryless-library"

# ライブラリに githooks/ を持つスタックを足す。規約は `<スタック>.md` を 1 本持ち、githooks/ の下のファイルの中身はそのパスを書いた 1 行。
#
# @param $1 ライブラリ
# @param $2 スタック
# @param $@ 残りは githooks/ からの相対パス
add_githooks_stack() {
  local library="$1" stack="$2" path
  shift 2
  mkdir -p "$library/$stack/rules" || return 1
  printf '{"name":"%s","rules":["%s.md"]}\n' "$stack" "$stack" >"$library/$stack/stack.json"
  printf '# %s の規約（フィクスチャ）\n' "$stack" >"$library/$stack/rules/$stack.md"
  for path in "$@"; do
    mkdir -p "$(dirname "$library/$stack/githooks/$path")" || return 1
    printf '# %s/githooks/%s（フィクスチャ）\n' "$stack" "$path" >"$library/$stack/githooks/$path"
  done
}

# フィクスチャのライブラリを写し、githooks/ を持つスタックを足したライブラリを作る。`hooked_library` は入口と入れ子の補助を持つ
# `hooked-alpha`・`hooked-beta` と、入口と準備手順（githooks_setup）を持つ `hooked-gamma`、`entryless_library` は入口を持たない `entryless`（githooks/helper.sh だけ）を足す。
build_githooks_libraries() {
  rm -rf "${hooked_library:?}" "${entryless_library:?}"
  cp -R "$fixture_library" "$hooked_library" && cp -R "$fixture_library" "$entryless_library" || return 1
  add_githooks_stack "$hooked_library" hooked-alpha pre-push-checks.sh sub/helper.sh &&
    add_githooks_stack "$hooked_library" hooked-beta pre-push-checks.sh sub/helper.sh &&
    add_githooks_stack "$hooked_library" hooked-gamma pre-push-checks.sh &&
    printf '%s\n' '{"name":"hooked-gamma","rules":["hooked-gamma.md"],"githooks_setup":[{"name":"gamma の準備","run":"true gamma\ntrue gamma-second"}]}' >"$hooked_library/hooked-gamma/stack.json" &&
    add_githooks_stack "$entryless_library" entryless helper.sh
}

# githooks/ の入口を持ち stack.json だけに誤りのあるスタック broken を入れた、誤りのあるライブラリを作り直す。
#
# @param $1 broken の stack.json
invalid_githooks_setup_library_with() {
  printf '%s\n' "$1" >"$invalid_githooks_setup_library/broken/stack.json"
  printf '%s' "$invalid_githooks_setup_library"
}

# detect の stacks を書く。
#
# @param $1 stacks の JSON
write_detected_stacks() {
  printf '{"stacks":%s,"package_manager":null,"check_commands":[],"ambiguous":[],"github":null}\n' "$1" >"$detect_json"
}

# 対象リポジトリの harness/githooks/ の下にあるディレクトリを、harness/githooks/ からの相対パスを整列した JSON で書く。
stack_githooks_dirs() {
  python3 -c '
import json, os, sys
root = sys.argv[1]
found = sorted(name for name in os.listdir(root) if os.path.isdir(os.path.join(root, name))) if os.path.isdir(root) else []
print(json.dumps(found, separators=(",", ":")))
' "$repo/harness/githooks"
}

# 生成した pre-push が呼ぶスタックの入口（`bash <パス>/pre-push-checks.sh` で始まる行のパス）を、出てくる順に JSON で書く。
pre_push_entry_calls() {
  python3 -c '
import json, re, sys
try:
    text = open(sys.argv[1], encoding="utf-8").read()
except OSError:
    text = ""
print(json.dumps(re.findall(r"^ *bash (\S+/pre-push-checks\.sh)", text, re.M), separators=(",", ":")))
' "$repo/harness/githooks/pre-push"
}

# 対象リポジトリの 2 つのファイルが、ライブラリの 2 つのファイルとバイト単位で同じかを書く。どちらかが無ければ `absent`、違えば `differs`。
#
# @param $1 ライブラリのスタックの githooks/ のディレクトリ
# @param $2 対象リポジトリの書き出し先のディレクトリ（対象リポジトリからの相対パス）
# @param $@ 残りは githooks/ からの相対パス
same_githooks_files() {
  local source_dir="$1" target_dir="$repo/$2" path
  shift 2
  for path in "$@"; do
    [ -f "$target_dir/$path" ] || { printf 'absent'; return 0; }
  done
  for path in "$@"; do
    cmp -s "$source_dir/$path" "$target_dir/$path" || { printf 'differs'; return 0; }
  done
  printf 'same'
}

# 対象リポジトリにファイルを置き（親のディレクトリも作る）、追跡に入れる。
#
# @param $1 対象リポジトリからの相対パス
# @param $2 中身
place_tracked_file() {
  mkdir -p "$(dirname "$repo/$1")" && printf '%s' "$2" >"$repo/$1" && fixture_git "$repo" add -- "$1"
}

# 生成した pre-push を、git init して crate を追跡した対象リポジトリで標準入力を空にして走らせ、`exit=<N> 置き場所=<有|無> 水準=<有|無>` を書く。
# 置き場所はテストの置き場所の検査の見出し、水準は lint の水準の検査の見出しが出力にあるか。pre-push が無ければ `absent`。
#
# @param $@ 対象リポジトリからの相対パスと中身を交互に並べた、crate のファイル
pre_push_result() {
  local output status placement=無 level=無
  [ -f "$repo/harness/githooks/pre-push" ] || { printf 'absent'; return 0; }
  fixture_git "$repo" init -q || { printf 'error(git init)'; return 0; }
  while [ "$#" -ge 2 ]; do
    if ! place_tracked_file "$1" "$2"; then
      printf 'error(crate を置けない)'
      return 0
    fi
    shift 2
  done
  output="$(cd "$repo" && bash harness/githooks/pre-push </dev/null 2>&1)"
  status=$?
  grep -qF 'テストが実装と同じファイルにあります' <<<"$output" && placement=有
  grep -qF 'deny / forbid 以外の lint の水準' <<<"$output" && level=有
  printf 'exit=%s 置き場所=%s 水準=%s' "$status" "$placement" "$level"
}

# 対象リポジトリの作業ツリーをすべて追跡に入れて commit する。
#
# @param $1 commit のメッセージ
commit_repo() {
  fixture_git "$repo" add -A && fixture_git "$repo" commit -q -m "$1"
}

# 生成した pre-push を標準入力を空にして走らせ、`exit=<N> <呼び名>=<有|無>` を書く。有無は検査の見出しが出力にあるか。
# `CI` は空にする（空でないと、構文解析器が無いときの扱いが変わる）。pre-push が無ければ `absent`。
#
# @param $1 呼び名
# @param $2 見出しに当たる式
# @param $@ 残りは pre-push へ渡す環境変数の `名前=値`
pre_push_finding_result() {
  local label="$1" heading="$2" output status found=無
  shift 2
  [ -f "$repo/harness/githooks/pre-push" ] || { printf 'absent'; return 0; }
  output="$(cd "$repo" && env GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 CI= "$@" bash harness/githooks/pre-push </dev/null 2>&1)"
  status=$?
  grep -q "$heading" <<<"$output" && found=有
  printf 'exit=%s %s=%s' "$status" "$label" "$found"
}

# 生成した pre-push が、足した lint の抑制を見つけたかを `exit=<N> 抑制=<有|無>` で書く。
#
# @param $@ pre-push へ渡す環境変数の `名前=値`
pre_push_suppression_result() {
  pre_push_finding_result 抑制 '^足した lint の抑制' "$@"
}

# 生成した pre-push が、足したコード規約の違反を見つけたかを `exit=<N> 規約=<有|無>` で書く。
#
# @param $@ pre-push へ渡す環境変数の `名前=値`
pre_push_code_style_result() {
  pre_push_finding_result 規約 '^足したコード規約の違反' "$@"
}

# apply の後の stack-githooks.yml の形を `<step の name の JSON の配列> run=<各 step の run を ; で繋いだもの>
# fetch-depth=<有|無> base=<有|無> job=<ジョブの name>` で書く。fetch-depth は `fetch-depth: 2`、base は `PRE_PUSH_BASE: HEAD^1` の行が
# あるか。ファイルが無ければ `absent`。
stack_githooks_workflow_shape() {
  local workflow="$repo/.github/workflows/stack-githooks.yml" names runs="" name run fetch_depth=無 base=無 job
  [ -f "$workflow" ] || { printf 'absent'; return 0; }
  names="$(workflow_steps_of stack-githooks.yml names)"
  while IFS= read -r name; do
    run="$(workflow_steps_of stack-githooks.yml run "$name")"
    runs="${runs:+$runs;}$run"
  done < <(python3 -c 'import json, sys; print("\n".join(json.loads(sys.argv[1])[1:]))' "$names" 2>/dev/null)
  grep -qE '^ +fetch-depth: 2$' "$workflow" && fetch_depth=有
  grep -qE '^ +PRE_PUSH_BASE: HEAD\^1$' "$workflow" && base=有
  job="$(sed -n 's/^    name: //p' "$workflow" | head -n 1)"
  printf '%s run=%s fetch-depth=%s base=%s job=%s' "$names" "$runs" "$fetch_depth" "$base" "$job"
}

build_githooks_libraries || exit 1
rust_package_toml=$'[package]\nname = "a"\nversion = "0.1.0"\nedition = "2024"\n'
inline_tests_lib=$'pub fn f() -> u8 { 1 }\n\n#[cfg(test)]\nmod tests {\n    #[test]\n    fn f_is_one() {}\n}\n'
out_of_line_lib=$'pub fn f() -> u8 { 1 }\n\n#[cfg(test)]\nmod tests;\n'
level_attribute_lib=$'#[allow(dead_code)]\nfn g() {}\n\n#[cfg(test)]\nmod tests;\n'
split_tests=$'#[test]\nfn f_is_one() {}\n'

# A: scaffold.py の形式（フィクスチャのライブラリ）

new_repo
write_detected_stacks '["hooked-alpha"]'
report_case '["harness/githooks/hooked-alpha/pre-push-checks.sh","harness/githooks/hooked-alpha/sub/helper.sh"]' \
  "$(run_scaffold plan "$hooked_library" | python3 -c "$projector" paths-under harness/githooks/hooked-alpha/ 2>/dev/null || printf 'error(json)')" \
  "githooks を持つスタックを選ぶと、入れ子も含めて harness/githooks/<スタック>/ の同じ相対パスへ書き出す"

new_repo
write_detected_stacks '["hooked-alpha"]'
run_scaffold apply "$hooked_library" >/dev/null
report_case same \
  "$(same_githooks_files "$hooked_library/hooked-alpha/githooks" harness/githooks/hooked-alpha pre-push-checks.sh sub/helper.sh)" \
  "書き出した githooks のファイルは library の中身とバイト単位で同じ"

new_repo
write_detected_stacks '["fixture-stack"]'
run_scaffold apply "$hooked_library" >/dev/null
report_case 'paths=[] calls=0' "paths=$(stack_githooks_dirs) calls=$(grep -c 'pre-push-checks\.sh' "$repo/harness/githooks/pre-push" 2>/dev/null)" \
  "githooks を持たないスタックだけを選ぶと、harness/githooks/ にスタックのフォルダを書き出さず、pre-push はスタックの入口を呼ばない"

new_repo
write_detected_stacks '["hooked-alpha"]'
run_scaffold apply "$hooked_library" >/dev/null
entry_line_wired=absent
grep -qxF 'bash harness/githooks/hooked-alpha/pre-push-checks.sh </dev/null' "$repo/harness/githooks/pre-push" 2>/dev/null &&
  entry_line_wired=present
report_case present "$entry_line_wired" \
  "githooks を持つスタックを選ぶと、pre-push がその入口を bash harness/githooks/<スタック>/pre-push-checks.sh </dev/null の 1 行で呼ぶ"

new_repo
write_detected_stacks '["hooked-beta","hooked-alpha"]'
run_scaffold apply "$hooked_library" >/dev/null
report_case '["harness/githooks/hooked-beta/pre-push-checks.sh","harness/githooks/hooked-alpha/pre-push-checks.sh"]' \
  "$(pre_push_entry_calls)" "2 つのスタックが githooks を持てば、pre-push は stacks の順に両方の入口を呼ぶ"

new_repo
write_detected_stacks '["hooked-alpha"]'
report_case create \
  "$(run_scaffold plan "$hooked_library" | python3 -c "$projector" action .github/workflows/stack-githooks.yml 2>/dev/null || printf 'error(json)')" \
  "githooks の入口を持つスタックを選ぶと、.github/workflows/stack-githooks.yml を create で書き出す"

new_repo
write_detected_stacks '["fixture-stack"]'
report_case absent \
  "$(run_scaffold plan "$hooked_library" | python3 -c "$projector" action .github/workflows/stack-githooks.yml 2>/dev/null || printf 'error(json)')" \
  "入口を持たないスタックだけを選ぶと、stack-githooks.yml を書き出さない"

new_repo
write_detected_stacks '["hooked-beta","hooked-alpha"]'
run_scaffold apply "$hooked_library" >/dev/null
report_case '["Checkout","hooked-beta の検査（harness/githooks/hooked-beta/pre-push-checks.sh）","hooked-alpha の検査（harness/githooks/hooked-alpha/pre-push-checks.sh）"] run="bash harness/githooks/hooked-beta/pre-push-checks.sh </dev/null";"bash harness/githooks/hooked-alpha/pre-push-checks.sh </dev/null" fetch-depth=有 base=有 job=library のスタックの githooks' \
  "$(stack_githooks_workflow_shape)" \
  "stack-githooks.yml は Checkout の後に stacks の順で入口を呼ぶ step を並べ、fetch-depth: 2 と PRE_PUSH_BASE: HEAD^1 を持ち、ジョブの name は「library のスタックの githooks」"

githooks_trigger=absent
[ -f "$repo/.github/workflows/stack-githooks.yml" ] && githooks_trigger="$(python3 -c '
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
block = re.search(r"^on:\n((?:  .*\n)+)", text, re.M)
print(" ".join(block.group(1).split()) if block else "no-on")
' "$repo/.github/workflows/stack-githooks.yml")"
report_case 'pull_request: types: [opened, synchronize, reopened]' "$githooks_trigger" \
  "stack-githooks.yml は PR（マージコミットを checkout する）の opened・synchronize・reopened でだけ走る"

new_repo
write_detected_stacks '["hooked-alpha","hooked-gamma"]'
run_scaffold apply "$hooked_library" >/dev/null
report_case '["Checkout","hooked-alpha の検査（harness/githooks/hooked-alpha/pre-push-checks.sh）","gamma の準備","hooked-gamma の検査（harness/githooks/hooked-gamma/pre-push-checks.sh）"]' \
  "$(workflow_steps_of stack-githooks.yml names)" \
  "githooks_setup を持つスタックを選ぶと、stack-githooks.yml は準備手順をそのスタックの入口の step の直前に並べる"

report_case '"true gamma\ntrue gamma-second"' "$(workflow_steps_of stack-githooks.yml run 'gamma の準備')" \
  "stack-githooks.yml の準備手順の step は、githooks_setup の run を複数行のまま走らせる"

invalid_githooks_setup_library="$work/invalid-githooks-setup-library"
cp -R "$invalid_setup_library" "$invalid_githooks_setup_library" && mkdir -p "$invalid_githooks_setup_library/broken/githooks" &&
  printf '# 入口（フィクスチャ）\n' >"$invalid_githooks_setup_library/broken/githooks/pre-push-checks.sh" || exit 1

report_case invalid-githooks-setup \
  "$(problem_kinds_of "$(invalid_githooks_setup_library_with '{"name":"broken","rules":[],"githooks_setup":{"name":"リストでない","run":"true"}}')")" \
  "githooks_setup がリストでなければ invalid-githooks-setup"

report_case invalid-githooks-setup \
  "$(problem_kinds_of "$(invalid_githooks_setup_library_with '{"name":"broken","rules":[],"githooks_setup":{}}')")" \
  "githooks_setup が空の object でも、リストでなければ invalid-githooks-setup"

report_case invalid-githooks-setup \
  "$(problem_kinds_of "$(invalid_githooks_setup_library_with '{"name":"broken","rules":[],"githooks_setup":[{"name":"空の run","run":""}]}')")" \
  "githooks_setup の歩の run が空なら invalid-githooks-setup"

report_case invalid-githooks-setup \
  "$(problem_kinds_of "$(invalid_setup_library_with '{"name":"broken","rules":[],"githooks_setup":[{"name":"入口が無い","run":"true"}]}')")" \
  "githooks/ が無いのに githooks_setup を持てば invalid-githooks-setup"

new_repo
write_detected_stacks '["broken"]'
githooks_action_step="{\"name\":\"検査の道具の準備\",\"uses\":\"actions/setup-node@$pinned_sha\",\"version\":\"v1.2.3\",\"with\":{\"a\":\"x\"}}"
run_scaffold apply \
  "$(invalid_githooks_setup_library_with "{\"name\":\"broken\",\"rules\":[],\"githooks_setup\":[$githooks_action_step]}")" >/dev/null
report_case "{\"uses\":\"actions/setup-node@$pinned_sha # v1.2.3\",\"with\":{\"a\":\"x\"}}" \
  "$(workflow_steps_of stack-githooks.yml action '検査の道具の準備')" \
  "githooks_setup の action の歩は、stack-githooks.yml でも版のコメントを添えた uses と with になる"

report_case missing-githooks-entry "$(problem_kinds_of "$entryless_library")" \
  "githooks/ を持つのに pre-push-checks.sh が無いスタックがあれば check-library は missing-githooks-entry"

new_repo
report_case 2 "$(plan_exit_code "$entryless_library")" "入口の無い githooks を持つライブラリでは plan が exit 2"

applied_repo '["fixture-stack"]'
copy_library
mkdir -p "$changed_library_dir/fixture-stack/githooks" || exit 1
printf '%s\n' '# 足した入口（フィクスチャ）' >"$changed_library_dir/fixture-stack/githooks/pre-push-checks.sh"
report_case added "$(synced action-of harness/githooks/fixture-stack/pre-push-checks.sh)" \
  "githooks の無い版で apply した対象に、ライブラリが githooks を足すと、sync-plan は入口を added で出す"
report_case upstream-changed "$(synced action-of harness/githooks/pre-push)" \
  "githooks の無い版で apply した対象に、ライブラリが githooks を足すと、sync-plan は pre-push を upstream-changed で出す"
report_case added "$(synced action-of .github/workflows/stack-githooks.yml)" \
  "githooks の無い版で apply した対象に、ライブラリが githooks を足すと、sync-plan は stack-githooks.yml を added で出す"

# B: 実ライブラリの rust の書き出し

new_repo
write_detected_stacks '["rust"]'
report_case '["harness/githooks/rust/lint-level-attributes.sh","harness/githooks/rust/lints-inheritance.sh","harness/githooks/rust/pre-push-checks.sh","harness/githooks/rust/test-placement.sh"]' \
  "$(run_scaffold plan "$real_library" | python3 -c "$projector" paths-under harness/githooks/rust/ 2>/dev/null || printf 'error(json)')" \
  "実ライブラリで rust を選ぶと、rust の 4 本の検査スクリプトを書き出す"

new_repo
write_detected_stacks '["typescript"]'
report_case '["harness/githooks/typescript/added-code-style-violations.cjs","harness/githooks/typescript/added-code-style-violations.sh","harness/githooks/typescript/added-lint-suppressions.sh","harness/githooks/typescript/added-violations.cjs","harness/githooks/typescript/base-comparison.sh","harness/githooks/typescript/code-style-violations-of.cjs","harness/githooks/typescript/load-typescript.cjs","harness/githooks/typescript/pre-push-checks.sh","harness/githooks/typescript/script-kind-name-of.cjs"]' \
  "$(run_scaffold plan "$real_library" | python3 -c "$projector" paths-under harness/githooks/typescript/ 2>/dev/null || printf 'error(json)')" \
  "実ライブラリで typescript を選ぶと、harness/githooks/typescript/ に入口と、足した lint の抑制・足したコード規約の違反の検査の 9 ファイルを書き出す"

new_repo
write_detected_stacks '["typescript"]'
run_scaffold apply "$real_library" >/dev/null
report_case '["Checkout","コード規約の検査が使う構文解析器を入れる","typescript の検査（harness/githooks/typescript/pre-push-checks.sh）"]' \
  "$(workflow_steps_of stack-githooks.yml names)" \
  "実ライブラリで typescript を選ぶと、stack-githooks.yml は入口の前に構文解析器を入れる step を持つ"

report_case '"npm install -g --ignore-scripts typescript@6.0.3\necho \"NODE_PATH=$(npm root -g)\" >>\"$GITHUB_ENV\""' \
  "$(workflow_steps_of stack-githooks.yml run 'コード規約の検査が使う構文解析器を入れる')" \
  "実ライブラリの typescript の準備手順は、構文解析器を入れて NODE_PATH を後の step へ渡す"

new_repo
write_detected_stacks '["swift"]'
run_scaffold apply "$real_library" >/dev/null
report_case '[]' "$(stack_githooks_dirs)" "実ライブラリで swift を選ぶと、harness/githooks/ の下にスタックのフォルダを書き出さない"

# H: 生成した pre-push を実際に走らせる（実ライブラリで rust を選んで apply した対象。workspace を置かないので cargo は要らない）

new_repo
write_detected_stacks '["rust"]'
run_scaffold apply "$real_library" >/dev/null
report_case 'exit=1 置き場所=有 水準=無' "$(pre_push_result Cargo.toml "$rust_package_toml" src/lib.rs "$inline_tests_lib")" \
  "実装のファイルに mod tests { #[test] … } を持つ crate では、テストの置き場所で落ち、lint の水準の見出しは出ない"

new_repo
write_detected_stacks '["rust"]'
run_scaffold apply "$real_library" >/dev/null
report_case 'exit=1 置き場所=無 水準=有' \
  "$(pre_push_result Cargo.toml "$rust_package_toml" src/lib.rs "$level_attribute_lib" src/tests.rs "$split_tests")" \
  "#[allow(dead_code)] を持つ（テストは tests.rs に分けた）crate では lint の水準で落ち、置き場所の見出しは出ない"

new_repo
write_detected_stacks '["rust"]'
run_scaffold apply "$real_library" >/dev/null
report_case 'exit=0 置き場所=無 水準=無' \
  "$(pre_push_result Cargo.toml "$rust_package_toml" src/lib.rs "$out_of_line_lib" src/tests.rs "$split_tests")" \
  "テストを tests.rs に分けて属性の無い crate なら pre-push は通る"

new_repo
run_scaffold apply "$real_library" >/dev/null
report_case 'exit=0 置き場所=無 水準=無' "$(pre_push_result Cargo.toml "$rust_package_toml" src/lib.rs "$inline_tests_lib")" \
  "rust を選ばなければ、テストを実装のファイルに持つ crate でも pre-push は通る"

# 実ライブラリで typescript を選んで apply した対象。下の 1 つ目は origin から base を決める経路、
# 2 つ目は PRE_PUSH_BASE を渡す経路。

new_repo
write_detected_stacks '["typescript"]'
run_scaffold apply "$real_library" >/dev/null
rm -rf "${work:?}/origin.git"
{
  fixture_git "$repo" init -q -b main && commit_repo generated &&
    mkdir -p "$work/origin.git" && fixture_git "$work/origin.git" init -q --bare -b main &&
    fixture_git "$repo" remote add origin "$work/origin.git" && fixture_git "$repo" push -q origin main &&
    fixture_git "$repo" checkout -q -b feature &&
    put src/a.ts $'// eslint-disable-next-line no-console\nconsole.log(1);' && commit_repo suppression
} >/dev/null 2>&1 || exit 1
report_case 'exit=1 抑制=有' "$(pre_push_suppression_result)" \
  "typescript を選んだ対象で、origin へ push した後のブランチで抑制を 1 行足すと、PRE_PUSH_BASE を渡さなくても生成した pre-push が足した抑制で落ちる"

new_repo
write_detected_stacks '["typescript"]'
run_scaffold apply "$real_library" >/dev/null
{
  fixture_git "$repo" init -q -b main &&
    put src/a.ts $'// eslint-disable-next-line no-console\nconsole.log(1);\nconst a = 1;' &&
    commit_repo generated && put src/a.ts $'// eslint-disable-next-line no-console\nconsole.log(1);\nconst a = 2;' &&
    commit_repo other-line
} >/dev/null 2>&1 || exit 1
report_case 'exit=0 抑制=無' "$(pre_push_suppression_result 'PRE_PUSH_BASE=HEAD~1')" \
  "typescript を選んだ対象で、既存の抑制を残したまま別の行だけを変えた commit は、PRE_PUSH_BASE=HEAD~1 を渡した生成した pre-push を通る"

# 構文解析器の `typescript` は `npm root -g` のものを NODE_PATH で渡す。node か typescript が無ければ走らせずに報告する。
code_style_label="typescript を選んだ対象で、コード規約の違反を 1 行足した commit は、PRE_PUSH_BASE=HEAD~1 を渡した生成した pre-push で落ちる"
global_modules="$(npm root -g 2>/dev/null)"
code_style_runnable=no
command -v node >/dev/null 2>&1 && [ -n "$global_modules" ] && [ -d "$global_modules/typescript" ] && code_style_runnable=yes
if [ "$code_style_runnable" = yes ]; then
  new_repo
  write_detected_stacks '["typescript"]'
  run_scaffold apply "$real_library" >/dev/null
  # 生成した判定表は別のケースが pre-push ごと走らせる。ここで見ないので空にして、1 回分の時間を省く。
  find "$repo" -name '*-cases.sh' -exec truncate -s 0 {} +
  {
    fixture_git "$repo" init -q -b main && commit_repo generated && put src/a.ts 'if (a && b) {}' && commit_repo violation
  } >/dev/null 2>&1 || exit 1
  report_case 'exit=1 規約=有' "$(pre_push_code_style_result PRE_PUSH_BASE=HEAD~1 "NODE_PATH=$global_modules")" "$code_style_label"
else
  report_unrunnable 'exit=1 規約=有' "node か typescript が無い" "$code_style_label"
fi

# 入口を呼ぶ行の見出し・検査が無いときのコメント・ディレクトリの入口（フィクスチャのライブラリ）

new_repo
write_detected_stacks '["hooked-alpha"]'
run_scaffold apply "$hooked_library" >/dev/null
report_case 'echo "pre-push: hooked-alpha の検査（harness/githooks/hooked-alpha/pre-push-checks.sh）"' \
  "$(awk '$0 == "bash harness/githooks/hooked-alpha/pre-push-checks.sh </dev/null" { print previous; exit } { previous = $0 }' \
    "$repo/harness/githooks/pre-push" 2>/dev/null)" \
  "pre-push は入口を呼ぶ行の直前に、どのスタックの検査かを echo で出す"

new_repo
write_detected_stacks '["fixture-stack"]'
run_scaffold apply "$hooked_library" >/dev/null
report_case 1 "$(grep -c '^# library のスタックの検査は無い' "$repo/harness/githooks/pre-push" 2>/dev/null)" \
  "githooks を持つスタックを選ばなければ、pre-push の置き場には検査が無いことを書いたコメントを 1 行だけ置く"

directory_entry_library="$work/directory-entry-library"
rm -rf "${directory_entry_library:?}"
cp -R "$fixture_library" "$directory_entry_library" || exit 1
add_githooks_stack "$directory_entry_library" directory-entry pre-push-checks.sh/inner.sh || exit 1
report_case missing-githooks-entry "$(problem_kinds_of "$directory_entry_library")" \
  "githooks/pre-push-checks.sh がディレクトリなら、入口が無いとして check-library は missing-githooks-entry"

report_cases_ran scaffold "$cases_before"

exit "$cases_failed"

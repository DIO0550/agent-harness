#!/usr/bin/env bash
#
# Edit / Write / MultiEdit のフックの判定表 3 本(`code-style-cases.sh`・`code-style-typescript7-cases.sh`・`lint-suppression-cases.sh`)が共有する、
# PreToolUse の入力を組んでフックへ流す補助と、検出器だけを落とす python3 のラッパを置く関数。
#
# 使う側は `case-table.sh` を source し、`hook`(判定するフックのパス)と `work_root`(ケースのフォルダを作る一時フォルダ)を
# 決めてから source する。

# 最初のコマンドより前に置いた指示なので、ファイル全体に効く。`hook` と `work_root` は source する側が決めるので、
# このファイルの中では未定義と出る。
# shellcheck disable=SC2154

# 表の綴りを内容へ戻す。
#
# $1 表に書いた内容
cell_text() {
  local text="${1//@@/$'\n'}"
  text="${text//␍/$'\r'}"
  printf '%s' "${text//¦/|}"
}

# ケース 1 件ぶんの一時ディレクトリを作り、そのパスを変数 `project_dir` に入れる。作れなければ、呼んだシェルを 1 で終える。
# パスを標準出力へ書く形にはしない。`$(…)` で受けると止まるのがサブシェルだけになり、呼ぶ側が空のパスのまま続く。
fresh_project() {
  project_dir="$(mktemp -d "$work_root/project.XXXXXX")" || exit 1
}

# 入力の JSON をフックへ流し、判定を `report_case` で報告する。CLAUDE_PROJECT_DIR はファイルを置いたディレクトリ。
#
# $1 期待 / $2 ケース名 / $3 フックへ渡す入力の JSON
report_payload() {
  local expected="$1" label="$2" payload="$3" project verdict
  project="$(jq -r '.tool_input.file_path' <<<"$payload")"
  verdict="$(CLAUDE_PROJECT_DIR="$(dirname "$project")" judge_payload "$hook" "$payload")"
  report_case "$expected" "$(expected_decision "$expected" "$verdict")" "$label"
}

# Write の表を 1 行ずつ走らせる。ファイルはまだ無い状態で書く。
report_write_cases() {
  local expected label file_name content file_path
  while IFS='|' read -r expected label file_name content; do
    fresh_project
    file_path="$project_dir/$file_name"
    mkdir -p "$(dirname "$file_path")"
    report_payload "$expected" "$label" "$(jq -n --arg f "$file_path" --arg c "$(cell_text "$content")" \
      '{tool_name: "Write", tool_input: {file_path: $f, content: $c}}')"
  done
}

# Edit の表を 1 行ずつ走らせる。元の内容を書いたファイルを置いてから、置き換え 1 件を渡す。
report_edit_cases() {
  local expected label file_name original old_string new_string file_path
  while IFS='|' read -r expected label file_name original old_string new_string; do
    fresh_project
    file_path="$project_dir/$file_name"
    cell_text "$original" >"$file_path"
    report_payload "$expected" "$label" "$(jq -n --arg f "$file_path" --arg o "$(cell_text "$old_string")" \
      --arg n "$(cell_text "$new_string")" '{tool_name: "Edit", tool_input: {file_path: $f, old_string: $o, new_string: $n}}')"
  done
}

# MultiEdit の表を 1 行ずつ走らせる。元の内容を書いたファイルを置いてから、置き換えの配列を渡す。
report_multi_edit_cases() {
  local expected label file_name original edits_json file_path
  while IFS='|' read -r expected label file_name original edits_json; do
    fresh_project
    file_path="$project_dir/$file_name"
    cell_text "$original" >"$file_path"
    report_payload "$expected" "$label" "$(jq -n --arg f "$file_path" --argjson e "$edits_json" \
      '{tool_name: "MultiEdit", tool_input: {file_path: $f, edits: $e}}')"
  done
}

# Write の表を 1 行ずつ走らせ、deny の理由に期待する違反の行が載るかを報告する。表は `ケース名|ファイル名|書く内容|タグ|違反の行のうちファイルのパスより後ろ`
# と、任意の 6 列目の期待(`載る` / `載らない`。省けば `載る`)。違反の行は `[<タグ>] <ファイルのパス><ファイルのパスより後ろ>`。
report_reason_cases() {
  local label file_name content tag line_tail expected file_path reason found
  while IFS='|' read -r label file_name content tag line_tail expected; do
    fresh_project
    file_path="$project_dir/$file_name"
    reason="$(jq -n --arg f "$file_path" --arg c "$(cell_text "$content")" '{tool_name: "Write", tool_input: {file_path: $f, content: $c}}' |
      CLAUDE_PROJECT_DIR="$(dirname "$file_path")" bash "$hook" | deny_reason)"
    found="載らない"
    [[ "$reason" == *"[$tag] $file_path$line_tail"* ]] && found="載る"
    report_case "${expected:-載る}" "$found" "$label"
  done
}

# フックが使う bash・grep・dirname・cat と、引数のコマンドだけが居るディレクトリを作り、そのパスを変数 `limited_path` に入れる。
# node や python3 が無い環境の経路を、PATH にこのディレクトリだけを渡して狙って踏む。
#
# @param $1 足すコマンド(省略可)
hook_only_path() {
  local command_name
  fresh_project
  limited_path="$project_dir"
  for command_name in bash grep dirname cat ${1:-}; do
    ln -s "$(command -v "$command_name")" "$limited_path/$command_name"
  done
}

# 引数に検出器のパスがあるときだけ落ち、他の呼び出し(起動の確認・deny の JSON)は本物へ渡す python3 をケースのフォルダに置き、
# その置き場を変数 `failing_python_dir` に入れる。使う側は `$failing_python_dir:$PATH` を PATH にしてフックを走らせる。
# 引数の位置で見ないのは、`-I` などの前置きの引数が付いても検出器の呼び出しだけを落とすため。
# パスも検出器のファイル名も本文へ埋めず環境変数で渡す(理由は `case-table.sh` の `place_encoding_pythons`)。ファイル名は
# 空白で区切って渡し、ラッパが引用せずに割るので、空白と glob の字(`*` `?` `[`)を含む名前は渡せない。
#
# @param $@ 落とす検出器のファイル名
place_failing_python() {
  fresh_project
  failing_python_dir="$project_dir"
  EDIT_TOOL_CASE_PYTHON="$(command -v python3)" || exit 1
  EDIT_TOOL_FAILING_DETECTORS="$*"
  export EDIT_TOOL_CASE_PYTHON EDIT_TOOL_FAILING_DETECTORS
  cat >"$failing_python_dir/python3" <<'SH'
#!/bin/sh
for arg in "$@"; do
  for detector in $EDIT_TOOL_FAILING_DETECTORS; do
    case "$arg" in *"$detector") exit 1 ;; esac
  done
done
exec "${EDIT_TOOL_CASE_PYTHON:?}" "$@"
SH
  chmod +x "$failing_python_dir/python3"
}

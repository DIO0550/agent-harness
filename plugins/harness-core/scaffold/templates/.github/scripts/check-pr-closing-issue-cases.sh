#!/usr/bin/env bash
#
# `check-pr-closing-issue.sh` の判定表。問い合わせ結果を模した JSON を食わせ、
# exit コードと、ステップの出力へ書くラベルが期待どおりかを 1 コマンドで確かめる。
# 空・途中で切れたものなど読めない結果も食わせ、読めない・閉じ忘れのどちらと案内したかも合わせて見る。
#
# 使い方: bash .github/scripts/check-pr-closing-issue-cases.sh
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら判定が変わっている。
#
# **表をここへ置くのは、CI の run が流れると判定の根拠が残らないため。** 覆うのは
# 「問い合わせ結果 → 終了コード」「問い合わせ結果 → ステップの出力のラベル」「5xx のときの再試行」「問い合わせの変数の型」の 4 つ。GraphQL のクエリ本体
# (フィールド名)とワークフローの配線は覆えないので、そこは CI で実際に叩いて確かめる。
#
# **件数(`totalCount`)と中身(`nodes`)は別々に渡す。** クエリは `files(first: 1)` なので
# GitHub は 2 ファイル以上の PR でも `nodes` を 1 件しか返さない。`nodes` の数から
# `totalCount` を作ると、その切り詰められた形を表で 1 度も踏めなくなる。
set -uo pipefail

# CI のステップの中で走るときは、本物の出力のファイルを指している。外さないと、ケースのラベルが本物へ書かれる
unset GITHUB_OUTPUT

script="$(dirname "$0")/check-pr-closing-issue.sh"
failed=0

# 問い合わせ結果を組み立てる。閉じる Issue・変更ファイルの総数・返ってきた 1 件目を差し替える
result_json() {
  jq -n --argjson closing "$1" --argjson total "$2" --argjson files "$3" '{
    data: { repository: { pullRequest: {
      closingIssuesReferences: { nodes: $closing },
      files: { totalCount: $total, nodes: $files }
    } } }
  }'
}

run_case() {
  local expected="$1" closing="$2" total="$3" files="$4" label="$5"
  local json actual=0

  json="$(mktemp)" || exit 1
  result_json "$closing" "$total" "$files" >"$json"
  bash "$script" "$json" >/dev/null 2>&1 || actual=$?
  rm -f "$json"

  if [ "$actual" = "$expected" ]; then
    printf 'ok   exit=%s  %s\n' "$actual" "$label"
    return
  fi
  printf 'NG   exit=%s (期待 %s)  %s\n' "$actual" "$expected" "$label"
  failed=1
}

no_issue='[]'
one_issue='[{"number":517}]'
record='[{"path":"harness/records/pr-1.md","changeType":"ADDED"}]'
record_modified='[{"path":"harness/records/pr-1.md","changeType":"MODIFIED"}]'
sibling_folder='[{"path":"harness/records-old/pr-1.md","changeType":"ADDED"}]'
nested_path='[{"path":"docs/harness/records/pr-1.md","changeType":"ADDED"}]'
records_readme='[{"path":"harness/records/README.md","changeType":"ADDED"}]'

run_case 0 "$no_issue"  1 "$record"          '記録 PR(新規 1 ファイル)は閉じる Issue が無くても通る'
run_case 0 "$one_issue" 1 "$record"          '記録 PR に閉じる Issue があっても落とさない'
run_case 1 "$no_issue"  2 "$record"          '1 件目が記録でも、2 ファイル以上あるなら閉じる Issue が要る'
run_case 0 "$one_issue" 2 "$record"          '記録以外を含んでも閉じる Issue があれば通る'
run_case 1 "$no_issue"  1 "$record_modified" '記録ファイルの変更だけの PR は記録 PR ではない'
run_case 1 "$no_issue"  1 "$sibling_folder"  'harness/records- で始まる別フォルダは記録 PR ではない'
run_case 1 "$no_issue"  1 "$nested_path"     'パスの途中に harness/records/ を含むだけのものは記録 PR ではない'
run_case 1 "$no_issue"  1 "$records_readme"  'harness/records/ でも pr-<番号>.md でなければ記録 PR ではない'

# --- ステップの出力へ書くラベル ---

# 検査を走らせ、`GITHUB_OUTPUT` のファイルへ書いた中身を報告する。
#
# @param $1 期待する中身
# @param $2 問い合わせ結果の JSON
# @param $3 ケース名
run_output_case() {
  local expected="$1" json="$2" label="$3"
  local dir actual

  dir="$(mktemp -d)" || exit 1
  printf '%s\n' "$json" >"$dir/result.json"
  : >"$dir/output"
  GITHUB_OUTPUT="$dir/output" bash "$script" "$dir/result.json" >/dev/null 2>&1
  actual="$(cat "$dir/output")"
  rm -rf "$dir"

  if [ "$actual" = "$expected" ]; then
    printf 'ok   %s  %s\n' "$actual" "$label"
    return
  fi
  printf 'NG   expected=%s got=%s  %s\n' "$expected" "$actual" "$label"
  failed=1
}

labeled_issues='[
  {"number":1,"labels":{"nodes":[{"name":"flow:feature"},{"name":"bug"}]}},
  {"number":2,"labels":{"nodes":[{"name":"flow:bugfix"},{"name":"flow:feature"}]}}
]'
issue_without_flow='[{"number":3,"labels":{"nodes":[{"name":"bug"}]}}]'

run_output_case 'flow_labels=flow:bugfix flow:feature' "$(result_json "$labeled_issues" 2 "$record")" \
  '閉じる Issue が複数なら、flow: のラベルだけを重複なく出力に書く'
run_output_case 'flow_labels=none' "$(result_json "$issue_without_flow" 2 "$record")" \
  '閉じる Issue に flow: のラベルが無ければ none を書く'
run_output_case 'flow_labels=none' "$(result_json "$no_issue" 1 "$record")" '記録 PR なら none を書く'

# --- 読めない結果と閉じ忘れの案内 ---

# 問い合わせ結果の JSON を食わせ、終了コードと、標準エラーに出た読めなかったもの・標準出力の閉じ忘れの案内を合わせて確かめる。
#
# $1 期待(`exit=<終了コード>` に、出ていれば ` 読めない=<読めなかったもの>`・` 閉じ忘れ` を続けたもの)
# $2 問い合わせ結果
# $3 ケースの名前
run_message_case() {
  local expected="$1" result="$2" label="$3" dir actual=0 got unreadable
  dir="$(mktemp -d)" || exit 1
  printf '%s' "$result" >"$dir/result.json"
  bash "$script" "$dir/result.json" >"$dir/stdout" 2>"$dir/stderr" || actual=$?
  got="exit=$actual"
  unreadable="$(sed -n 's/^問い合わせ結果から「\(.*\)」を読めないので.*/\1/p' "$dir/stderr")"
  got="$got${unreadable:+ 読めない=$unreadable}"
  ! grep -q '閉じる Issue がありません' "$dir/stdout" || got="$got 閉じ忘れ"
  rm -rf "$dir"

  if [ "$got" = "$expected" ]; then
    printf 'ok   %s  %s\n' "$got" "$label"
    return
  fi
  printf 'NG   expected=%s got=%s  %s\n' "$expected" "$got" "$label"
  failed=1
}

run_message_case 'exit=1 読めない=閉じる Issue' ''            '結果が空なら、閉じ忘れと言わず読めないと出して落とす'
run_message_case 'exit=1 読めない=閉じる Issue' 'null'        '結果が null なら、読めないと出して落とす'
run_message_case 'exit=1 読めない=閉じる Issue' '{}'          '結果が空のオブジェクトなら、読めないと出して落とす'
run_message_case 'exit=1 読めない=閉じる Issue' '[]'          '結果が配列なら、読めないと出して落とす'
run_message_case 'exit=1 読めない=閉じる Issue' '{"data":'    '結果が途中で切れた JSON なら、読めないと出して落とす'
run_message_case 'exit=1 読めない=閉じる Issue' "$(result_json '[{"number":null}]' 2 "$record")" '閉じる Issue の番号が null なら、読めないと出して落とす'
run_message_case 'exit=1 読めない=閉じる Issue' "$(result_json "$one_issue" 2 "$record"; result_json "$one_issue" 2 "$record")" '結果に JSON の値が 2 つあれば、読めないと出して落とす'
run_message_case 'exit=1 読めない=閉じる Issue' "$(result_json '{}' 2 "$record")" '閉じる Issue の一覧が配列でなければ、閉じ忘れと言わず読めないと出して落とす'
run_message_case 'exit=1 読めない=閉じる Issue' "$(result_json '[{"number":"517"}]' 2 "$record")" '閉じる Issue の番号が文字列なら、読めないと出して落とす'
run_message_case 'exit=1 読めない=変更したファイル' "$(result_json "$no_issue" 1 '[]')" '変更したファイルが 1 件なのに中身が無ければ、閉じ忘れと言わず読めないと出して落とす'
run_message_case 'exit=1 読めない=変更したファイル' "$(result_json "$no_issue" null null)" '変更したファイルの件数が null なら、閉じ忘れと言わず読めないと出して落とす'
run_message_case 'exit=1 読めない=変更したファイル' "$(result_json "$no_issue" '"1"' "$record")" '変更したファイルの件数が文字列なら、閉じ忘れと言わず読めないと出して落とす'
run_message_case 'exit=1 読めない=変更したファイル' "$(result_json "$no_issue" 1 '[{"path":"harness/records/pr-1.md","changeType":null}]')" '変更したファイルの変更の種類が null なら、閉じ忘れと言わず読めないと出して落とす'
run_message_case 'exit=1 読めない=変更したファイル' "$(result_json "$no_issue" 1 '[{"path":null,"changeType":"MODIFIED"}]')" '変更したファイルのパスが null なら、閉じ忘れと言わず読めないと出して落とす'
run_message_case 'exit=1 閉じ忘れ' "$(result_json "$no_issue" 2 "$record")" '閉じる Issue が無いと読めたときは、閉じ忘れの案内を出して落とす'
run_message_case 'exit=0' "$(result_json "$one_issue" null null)" '閉じる Issue があれば、変更したファイルを読めなくても通る'

# --- 問い合わせの再試行と変数の型 ---
#
# `gh` を差し替えて、GitHub の API が 5xx を返したときの振る舞いと、
# 名前の綴りによらず問い合わせの変数を宣言どおりの型で送ることを固定する。
# **待ち時間があるので、5xx を返す 2 ケースだけで 20 秒ほどかかる。**
# いちばん守りたいのは「3 回とも駄目なら赤」。ここが黙って通るようになると、
# 問い合わせに失敗しただけの PR が緑になる。
run_fetch_case() {
  local expected="$1" fail_times="$2" expected_calls="$3" label="$4"
  local dir actual=0 calls

  dir="$(mktemp -d)" || exit 1
  mkdir -p "$dir/bin"
  cat >"$dir/bin/gh" <<'STUB'
#!/usr/bin/env bash
calls=$(( $(cat "$STUB_COUNT_FILE" 2>/dev/null || echo 0) + 1 ))
echo "$calls" >"$STUB_COUNT_FILE"
if [ "$calls" -le "$FAIL_TIMES" ]; then
  echo "gh: HTTP 502" >&2
  exit 1
fi
# 本物の gh の -F は、整数・true・false・null の綴りを文字列でない値にして送る
declared_type_matches=0 previous=''
for argument in "$@"; do
  case "$previous $argument" in
    '-f owner='* | '-f repo='* | '-F number='*) declared_type_matches=$((declared_type_matches + 1)) ;;
    '-F owner='* | '-F repo='*) [[ "${argument#*=}" =~ ^(true|false|null|-?[0-9]+)$ ]] || declared_type_matches=$((declared_type_matches + 1)) ;;
  esac
  previous="$argument"
done
if [ "$declared_type_matches" != 3 ]; then
  echo 'gh: 変数の型が合わない' >&2
  exit 1
fi
echo '{"data":{"repository":{"pullRequest":{"closingIssuesReferences":{"nodes":[{"number":1}]},"files":{"totalCount":9,"nodes":[{"path":"rules/process.md","changeType":"MODIFIED"}]}}}}}'
STUB
  chmod +x "$dir/bin/gh"

  PATH="$dir/bin:$PATH" STUB_COUNT_FILE="$dir/count" FAIL_TIMES="$fail_times" \
    GITHUB_REPOSITORY="${CASE_REPOSITORY:-owner/repo}" PR_NUMBER=1 \
    bash "$script" >/dev/null 2>&1 || actual=$?
  calls="$(cat "$dir/count" 2>/dev/null || echo 0)"
  rm -rf "$dir"

  if [ "$actual" = "$expected" ] && [ "$calls" = "$expected_calls" ]; then
    printf 'ok   exit=%s 呼び出し=%s  %s\n' "$actual" "$calls" "$label"
    return
  fi
  printf 'NG   expected=exit=%s,呼び出し=%s got=exit=%s,呼び出し=%s  %s\n' \
    "$expected" "$expected_calls" "$actual" "$calls" "$label"
  failed=1
}

run_fetch_case 0 0 1 '問い合わせが通れば再試行しない'
run_fetch_case 0 1 2 '一時的な 5xx は再試行して通る'
run_fetch_case 1 9 3 '3 回とも失敗したら赤にする（握りつぶさない）'
CASE_REPOSITORY=2048/true run_fetch_case 0 0 1 'owner が数字だけ、リポジトリ名が true でも問い合わせが通る'

exit "$failed"

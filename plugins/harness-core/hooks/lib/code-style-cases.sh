#!/usr/bin/env bash
#
# `block-code-style-violation.sh`(と、それが呼ぶ `code-style-violations.cjs` / `python-code-style-violations.py` / `rust-code-style-violations.py`)の判定表。
# PreToolUse の入力をフックへ流し、TypeScript / JavaScript・Python・Rust の編集の拒否と素通りが期待どおりかを 1 コマンドで確かめる。
#
# 使い方: bash plugins/harness-core/hooks/lib/code-style-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら判定が変わっている(`CI` が空でなければ、道具の欠けで走らせられなかった表も `NG` で出る)。
#
# 表は 3 つの形。Write の表は `期待|ケース名|ファイル名|書く内容`、Edit の表は `期待|ケース名|ファイル名|元の内容|old_string|new_string`、
# MultiEdit の表は `期待|ケース名|ファイル名|元の内容|edits の JSON`。期待の種類は `case-table.sh` の `expected_decision`。
# 内容の `@@` は改行、`␍` は CR、`¦` は `|` に戻してから渡す。ファイルはケースごとの一時ディレクトリに置き、そこを CLAUDE_PROJECT_DIR にする。
#
# Python と Rust の表を先に、TS / JS の表を後に走らせる。python3 が無い環境では、表を走らせず `report_unrunnable` で報告して終わる
# (判定の読み取り `judge_output` も python3 を使うため)。python3 が 3.11 より古い(`ast.TryStar` が無い)なら、match / except* を含む
# Python の表だけを走らせず `report_unrunnable` で報告する。TS / JS の構文解析器の `typescript` は、対象リポジトリの代わりに
# `npm root -g` から読ませる(NODE_PATH)。node か typescript が無い環境では、TS / JS の表だけを走らせず `report_unrunnable` で報告する。
# 処理系が無い・検出器が異常終了する経路は、PATH を組み替えて踏む。入力を組むのに jq を使う。

set -uo pipefail

lib_dir="$(cd "$(dirname "$0")" && pwd)"
source "$lib_dir/case-table.sh" || exit 1

hook="$lib_dir/../block-code-style-violation.sh"

# judge_output が python3 で判定を読むので、無ければ Python の表に限らず表全体を走らせられない。
if ! command -v python3 >/dev/null 2>&1; then
  report_unrunnable 走る "python3 が無い" "code-style-cases.sh の表全体"
  exit "$cases_failed"
fi

work_root="$(mktemp -d)" || exit 1
trap 'rm -rf -- "$work_root"' EXIT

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

cases_before=$cases_reported
report_write_cases <<'CASES'
deny|elif の 2 段を止める|a.py|if a:@@    pass@@elif b:@@    pass
deny|elif で 3 つ目の分岐を足すのを止める|a.py|if a:@@    pass@@elif b:@@    pass@@elif c:@@    pass@@else:@@    pass
deny|else: の直下に if だけを置いた形も連鎖として止める|a.py|if a:@@    pass@@else:@@    if b:@@        pass
deny|then の中の elif の連鎖も止める|a.py|if x:@@    if a:@@        pass@@    elif b:@@        pass
deny|1 行に書いた枝の elif も止める|a.py|if a: x()@@elif b: y()
pass|if と else の 2 分岐は通す|a.py|if a:@@    pass@@else:@@    pass
pass|else: で if の前に別の文があれば連鎖として数えない|a.py|if a:@@    pass@@else:@@    log()@@    if b:@@        pass
pass|else: で if の後に別の文があれば連鎖として数えない|a.py|if a:@@    pass@@else:@@    if b:@@        pass@@    log()
pass|while の else: に if だけを置いた形は連鎖として数えない|a.py|while c:@@    pass@@else:@@    if b:@@        pass
pass|for の else: に if だけを置いた形は連鎖として数えない|a.py|for i in r:@@    pass@@else:@@    if b:@@        pass
pass|try の else: に if だけを置いた形は連鎖として数えない|a.py|try:@@    run()@@except E:@@    pass@@else:@@    if b:@@        pass
pass|早期 return で並べた if は通す|first.py|def first():@@    if a:@@        return 1@@    if b:@@        return 2@@    return 3
pass|文字列とコメントの中の elif は数えない|a.py|s = 'if a: pass\nelif b: pass'  # elif c
miss|構文エラーの内容は見ない|a.py|if a:@@    pass@@elif b@@
miss|Python の if の組んだ条件は見ない(Python で見るのは elif の連鎖・ネストの深さ・引数の数だけ)|a.py|if a and b:@@    pass
pass|.py で終わらないファイルは Python として見ない|a.py.txt|if a:@@    pass@@elif b:@@    pass
deny|4 段目に入る if を止める(Python)|a.py|if a:@@    if b:@@        if c:@@            if d:@@                pass
pass|3 段までの入れ子は通す(Python)|a.py|if a:@@    if b:@@        if c:@@            pass
deny|for・while・with も 1 段と数える(Python)|a.py|for x in y:@@    while a:@@        with c:@@            if d:@@                pass
deny|try も 1 段と数える(Python)|a.py|try:@@    if a:@@        if b:@@            if c:@@                pass@@except E:@@    pass
deny|except の中も try の 1 段に入る(Python)|a.py|try:@@    pass@@except E:@@    if a:@@        if b:@@            if c:@@                pass
pass|except の中を try と別の段に数えない(Python)|a.py|try:@@    pass@@except E:@@    if a:@@        if b:@@            pass
deny|finally の中も try の 1 段に入る(Python)|a.py|try:@@    pass@@finally:@@    if a:@@        if b:@@            if c:@@                pass
pass|finally の中を try と別の段に数えない(Python)|a.py|try:@@    pass@@finally:@@    if a:@@        if b:@@            pass
deny|async の for と with も 1 段と数える(Python)|a.py|async def run():@@    async for x in y:@@        async with c:@@            if d:@@                if e:@@                    pass
deny|while の else: の中もそのループの 1 段に入る(Python)|a.py|while a:@@    pass@@else:@@    if b:@@        if c:@@            if d:@@                pass
pass|while の else: の中をループと別の段に数えない(Python)|a.py|while a:@@    pass@@else:@@    if b:@@        if c:@@            pass
pass|def の中で数え直す(Python)|a.py|if a:@@    if b:@@        if c:@@            def f():@@                if d:@@                    pass
pass|class の中で数え直す(max-depth と違う)(Python)|a.py|if a:@@    if b:@@        if c:@@            class X:@@                if d:@@                    pass
pass|async def の中で数え直す(Python)|a.py|if a:@@    if b:@@        if c:@@            async def f():@@                if d:@@                    pass
deny|def の本体の中でも 4 段目は止める(Python)|a.py|def f():@@    if a:@@        if b:@@            if c:@@                if d:@@                    pass
deny|引数を 4 つ取る関数を止める(Python)|f.py|def f(a, b, c, d):@@    pass
pass|引数が 3 つの関数は通す(Python)|f.py|def f(a, b, c):@@    pass
deny|位置専用の引数も数える(Python)|f.py|def f(a, b, /, c, d):@@    pass
deny|キーワード専用の引数も数える(Python)|f.py|def f(a, b, *, c, d):@@    pass
deny|*args も 1 つと数える(Python)|f.py|def f(a, b, c, *args):@@    pass
deny|**kwargs も 1 つと数える(Python)|f.py|def f(a, b, c, **kwargs):@@    pass
pass|メソッドの self は数えない(Python)|a.py|class C:@@    def m(self, a, b, c):@@        pass
pass|classmethod の cls は数えない(Python)|a.py|class C:@@    @classmethod@@    def m(cls, a, b, c):@@        pass
pass|位置専用の self も数えない(Python)|a.py|class C:@@    def m(self, /, *, a, b, c):@@        pass
deny|メソッドは self を除いて 4 つなら止める(Python)|a.py|class C:@@    def m(self, a, b, c, d):@@        pass
deny|staticmethod は最初の引数も数える(Python)|a.py|class C:@@    @staticmethod@@    def m(a, b, c, d):@@        pass
deny|クラスの外の関数は self という名前の引数も数える(Python)|f.py|def f(self, a, b, c):@@    pass
deny|メソッドの中に置いた関数は最初の引数も数える(Python)|a.py|class C:@@    def m(self):@@        def inner(x, a, b, c):@@            pass
deny|async メソッドの中に置いた関数も最初の引数を数える(Python)|a.py|class C:@@    async def m(self):@@        def inner(x, a, b, c):@@            pass
pass|メソッドの最初の引数は名前によらず数えない(Python)|a.py|class C:@@    def m(this, a, b, c):@@        pass
pass|クラスの本体の lambda はメソッドとして扱わない(Python)|a.py|class C:@@    f = lambda self, a, b: 0
pass|クラスの本体の if の下のメソッドも self を数えない(Python)|a.py|class C:@@    if x:@@        def m(self, a, b, c):@@            pass
pass|クラスの本体の try の下のメソッドも self を数えない(Python)|a.py|class C:@@    try:@@        def m(self, a, b, c):@@            pass@@    except E:@@        pass
deny|属性の形の staticmethod も最初の引数を数える(Python)|a.py|import builtins@@class C:@@    @builtins.staticmethod@@    def m(a, b, c, d):@@        pass
deny|async def の 4 つも止める(Python)|f.py|async def f(a, b, c, d):@@    pass
deny|lambda の 4 つも止める(Python)|a.py|f = lambda a, b, c, d: 0
miss|Python のテストの入れ子の class は見ない|test_a.py|class TestA:@@    class TestB:@@        def test_x(self):@@            pass
CASES
report_cases_ran "Python の Write の表" "$cases_before"

cases_before=$cases_reported
report_edit_cases <<'CASES'
pass|既存の連鎖の枝の中身を書き換える編集は通す|a.py|if a:@@    x()@@elif b:@@    pass@@|x()|y()
pass|既存の連鎖の上に行を足す編集は通す(行番号で突き合わせない)|a.py|import os@@if a:@@    pass@@elif b:@@    pass@@|import os|import os@@import sys
deny|既存の if と else に elif を挟むのを止める|a.py|if a:@@    pass@@else:@@    pass@@|else:|elif b:@@    pass@@else:
deny|既存の連鎖と同じ綴りの連鎖をもう 1 本足すのを止める|a.py|if a:@@    pass@@elif b:@@    pass@@x = 1@@|x = 1|if a:@@    pass@@elif b:@@    pass
pass|else: の直下の if を elif に書き換える編集は通す|a.py|if a:@@    pass@@else:@@    if b:@@        pass@@|else:@@    if b:@@        pass|elif b:@@    pass
pass|既存の連鎖を直す編集は通す|a.py|if a:@@    pass@@elif b:@@    pass@@|elif b:|if b:
miss|既存の連鎖の末尾に elif を足す編集は止めない(先頭の条件で突き合わせるため)|a.py|if a:@@    pass@@elif b:@@    pass@@|elif b:@@    pass|elif b:@@    pass@@elif c:@@    pass
miss|else: の直下の if に elif を足す編集は止めない(先頭の条件で突き合わせるため)|a.py|if a:@@    pass@@else:@@    if b:@@        pass@@|    if b:@@        pass|    if b:@@        pass@@    elif c:@@        pass
overdeny|既存の連鎖の先頭の条件を書き換える編集は止める(先頭の条件で突き合わせるため)|a.py|if a:@@    pass@@elif b:@@    pass@@|if a:|if ready:
miss|書き換え前が構文エラーなら突き合わせられないので見ない|a.py|if a:@@    pass@@elif b@@|elif b|elif b:@@    pass
pass|old_string が見つからない編集はツールが失敗するので見ない|a.py|x = 1@@|nothing|if a:@@    pass@@elif b:@@    pass
deny|CRLF のファイルでも既存の if と else に elif を挟むのを止める(Python)|a.py|if a:␍@@    pass␍@@else:␍@@    pass␍@@|    pass␍@@else:|    pass␍@@elif b:␍@@    pass␍@@else:
pass|既存の連鎖の複数行の先頭条件を 1 行に直す編集は通す(空白を詰めて突き合わせるため)|a.py|if (a and@@        b):@@    pass@@elif c:@@    pass@@|if (a and@@        b):|if (a and b):
pass|elif は前の if と同じ段に数える(Python)|a.py|if a:@@    pass@@elif b:@@    if c:@@        pass@@|        pass|        if d:@@            pass
deny|else: の直下に if だけを置いた形は elif と違い 1 段深く数える(Python)|a.py|if a:@@    pass@@else:@@    if b:@@        if c:@@            pass@@|            pass|            if d:@@                pass
pass|書き換え前から在った 4 段は、無関係な編集では止めない(Python)|a.py|if a:@@    if b:@@        if c:@@            if d:@@                pass@@x = 1@@|x = 1|x = 2
pass|既存の 4 段の上に行を足す編集は通す(行番号で突き合わせない)(Python)|a.py|import os@@if a:@@    if b:@@        if c:@@            if d:@@                pass@@|import os|import os@@import sys
deny|既存の 3 段の中に 4 段目を足すのを止める(Python)|a.py|if a:@@    if b:@@        if c:@@            pass@@|            pass|            if d:@@                pass
deny|既存の 4 段の中に 5 段目を足すのも止める(Python)|a.py|if a:@@    if b:@@        if c:@@            if d:@@                pass@@|                pass|                if e:@@                    pass
pass|既存の 4 段目の文の本体を書き換える編集は通す(Python)|a.py|if a:@@    if b:@@        if c:@@            if d:@@                x()@@|x()|y()
pass|既存の 4 段目の見出しの行末コメントだけを書き換える編集は通す(見出しにコメントを含めない)(Python)|a.py|if a:@@    if b:@@        if c:@@            if d:  # old@@                pass@@|# old|# new
pass|既存の 4 段を 3 段に直す編集は通す(Python)|a.py|if a:@@    if b:@@        if c:@@            if d:@@                pass@@|            if d:@@                pass|            pass
overdeny|既存の 4 段目の文の条件を書き換える編集は止める(見出しの綴りで突き合わせるため)(Python)|a.py|if a:@@    if b:@@        if c:@@            if d:@@                pass@@|if d:|if ready:
pass|既存の 4 段目の複数行の見出しを 1 行に直す編集は通す(空白を詰めて突き合わせるため)(Python)|a.py|if a:@@    if b:@@        if c:@@            if (d and@@                    e):@@                pass@@|if (d and@@                    e):|if (d and e):
deny|既存の 3 段を if で包んで 4 段にするのを止める(Python)|a.py|if b:@@    if c:@@        if d:@@            pass@@|if b:@@    if c:@@        if d:@@            pass|if a:@@    if b:@@        if c:@@            if d:@@                pass
deny|既存の 4 段と同じ綴りの 4 段をもう 1 つ足すのを止める(Python)|a.py|if a:@@    if b:@@        if c:@@            if d:@@                pass@@x = 1@@|x = 1|if a:@@    if b:@@        if c:@@            if d:@@                pass
pass|既存の 4 段目の for の本体を書き換える編集は通す(Python)|a.py|if a:@@    if b:@@        if c:@@            for v in w:@@                x()@@|x()|y()
pass|既存の 4 段目の while の本体を書き換える編集は通す(Python)|a.py|if a:@@    if b:@@        if c:@@            while d:@@                x()@@|x()|y()
pass|既存の 4 段目の with の本体を書き換える編集は通す(Python)|a.py|if a:@@    if b:@@        if c:@@            with c as f:@@                x()@@|x()|y()
pass|既存の 4 段目の try の本体を書き換える編集は通す(Python)|a.py|if a:@@    if b:@@        if c:@@            try:@@                x()@@            except E:@@                pass@@|x()|y()
overdeny|既存の 4 段目の for のイテレータを書き換える編集は止める(見出しの綴りで突き合わせるため)(Python)|a.py|if a:@@    if b:@@        if c:@@            for v in w:@@                pass@@|in w:|in z:
overdeny|既存の 4 段目の with の 2 つ目の項目の as の先を書き換える編集は止める(見出しの綴りで突き合わせるため)(Python)|a.py|if a:@@    if b:@@        if c:@@            with a as e, c as f:@@                pass@@|c as f:|c as g:
deny|既存の 3 つの関数に引数を 1 つ足すのを止める(Python)|f.py|def f(a, b, c):@@    pass@@|c)|c, d)
deny|既存の 4 つの関数に 5 つ目を足すのも止める(引数の名前の並びで突き合わせるため)(Python)|f.py|def f(a, b, c, d):@@    pass@@|d)|d, e)
pass|既存の 4 つの関数の本体を書き換える編集は通す(Python)|f.py|def f(a, b, c, d):@@    x()@@|x()|y()
pass|既存の 4 つの関数の上に行を足す編集は通す(行番号で突き合わせない)(Python)|f.py|import os@@def f(a, b, c, d):@@    pass@@|import os|import os@@import sys
pass|既存の 4 つの関数の引数の型注釈を書き換える編集は通す(型注釈を綴りに含めない)(Python)|f.py|def f(a: int, b, c, d):@@    pass@@|a: int|a: str
pass|既存の 4 つの関数の引数の既定値を書き換える編集は通す(既定値を綴りに含めない)(Python)|f.py|def f(a, b, c, d=1):@@    pass@@|d=1|d=2
pass|既存の 4 つの関数を 3 つに直す編集は通す(Python)|f.py|def f(a, b, c, d):@@    pass@@|, d)|)
overdeny|既存の 4 つの関数の引数の名前を書き換える編集は止める(引数の名前の並びで突き合わせるため)(Python)|f.py|def f(a, b, c, d):@@    pass@@|d)|value)
overdeny|既存の 5 つの関数を 4 つに減らす編集も止める(Python)|f.py|def f(a, b, c, d, e):@@    pass@@|, e)|)
deny|既存の 4 つの関数と同じ綴りの関数をもう 1 つ足すのを止める(Python)|a.py|class C:@@    def m(self, a, b, c, d):@@        pass@@|class C:|class D:@@    def m(self, a, b, c, d):@@        pass@@class C:
CASES
report_cases_ran "Python の Edit の表" "$cases_before"

cases_before=$cases_reported
report_multi_edit_cases <<'CASES'
pass|MultiEdit で足した elif を後の置き換えで直すなら通す(Python)|a.py|x = 1@@|[{"old_string":"x = 1","new_string":"if a:\n    pass\nelif b:\n    pass"},{"old_string":"elif b:","new_string":"if b:"}]
deny|MultiEdit の最後まで残った elif の連鎖は止める|a.py|x = 1@@|[{"old_string":"x = 1","new_string":"if a:\n    pass\nelif b:\n    pass"},{"old_string":"pass\nelif","new_string":"run()\nelif"}]
pass|置き換え元が見つからない置き換えがあれば、後の置き換えで足した elif も見ない(Python)|a.py|x = 1@@|[{"old_string":"nothing","new_string":"y = 2"},{"old_string":"x = 1","new_string":"if a:\n    pass\nelif b:\n    pass"}]
deny|replace_all は全部置き換えた後の内容で見る(Python)|a.py|for i in r:@@    pass@@MARK = 1@@if a:@@    pass@@MARK = 1@@|[{"old_string":"MARK = 1","new_string":"else:\n    if b:\n        pass","replace_all":true}]
pass|replace_all でなければ最初の 1 つだけ置き換えて見る(Python)|a.py|for i in r:@@    pass@@MARK = 1@@if a:@@    pass@@MARK = 1@@|[{"old_string":"MARK = 1","new_string":"else:\n    if b:\n        pass"}]
CASES
report_cases_ran "Python の MultiEdit の表" "$cases_before"

cases_before=$cases_reported
report_reason_cases <<'CASES'
deny の理由に、タグ・行・見出しを載せる(Python)|a.py|x = 1@@if a:@@    if b:@@        if c:@@            if d:@@                pass|nesting-depth|:5: if d — ブロックのネストは 3 段まで
deny の理由に、関数名と self を除いた引数の並びを載せる(Python)|a.py|x = 1@@class C:@@    def m(self, a, *b, c, **d):@@        pass|parameter-count|:3: m(a, *b, c, **d) — 引数は 3 つまで
deny の理由に、lambda の引数の並びを載せる(Python)|a.py|x = 1@@f = lambda a, b, c, d: 0|parameter-count|:2: lambda a, b, c, d — 引数は 3 つまで
CASES
report_cases_ran "Python の deny の理由の表" "$cases_before"

if python3 -I -c 'import ast; ast.TryStar' >/dev/null 2>&1; then
  cases_before=$cases_reported
  report_write_cases <<'CASES'
deny|match も 1 段と数える(Python)|a.py|match v:@@    case 1:@@        if a:@@            if b:@@                if c:@@                    pass
pass|case を 1 段と数えない(Python)|a.py|match v:@@    case 1:@@        if a:@@            if b:@@                pass
deny|except* の中も try の 1 段に入る(Python)|a.py|try:@@    pass@@except* E:@@    if a:@@        if b:@@            if c:@@                pass
pass|except* の中を try と別の段に数えない(Python)|a.py|try:@@    pass@@except* E:@@    if a:@@        if b:@@            pass
CASES
  report_cases_ran "Python の match / except* の表" "$cases_before"
  cases_before=$cases_reported
  report_edit_cases <<'CASES'
pass|既存の 4 段目の match の本体を書き換える編集は通す(Python)|a.py|if a:@@    if b:@@        if c:@@            match v:@@                case 1:@@                    x()@@|x()|y()
CASES
  report_cases_ran "Python の match の Edit の表" "$cases_before"
else
  report_unrunnable 走る "python3 が 3.11 より古い" "code-style-cases.sh の Python の match / except* の表"
fi

# ast.parse は孤立サロゲートを含む文字列で UnicodeEncodeError(ValueError)を投げる。jq は孤立サロゲートの
# エスケープを読めないので、入力の JSON を printf で組む。
fresh_project
surrogate_path="$project_dir/a.py"
surrogate_payload="$(printf '{"tool_name":"Write","tool_input":{"file_path":"%s","content":"s = \\"\\ud800\\"\\nif a:\\n    pass\\nelif b:\\n    pass\\n"}}' "$surrogate_path")"
report_case miss "$(expected_decision miss "$(judge_payload "$hook" "$surrogate_payload")")" "孤立サロゲートを含む内容は構文解析できないので見ない"

fresh_project
python_chain_payload="$(jq -n --arg f "$project_dir/a.py" '{tool_name: "Write", tool_input: {file_path: $f, content: "if a:\n    pass\nelif b:\n    pass\n"}}')"
hook_only_path
report_case pass "$(expected_decision pass "$(judge_payload "$hook" "$python_chain_payload" "$limited_path")")" "python3 が無ければ .py の編集を通す"
hook_only_path python3
report_case deny "$(expected_decision deny "$(judge_payload "$hook" "$python_chain_payload" "$limited_path")")" "node が無くても .py の編集は見る"

# 引数に検出器のパスがあるときだけ落ち、他の呼び出し(起動の確認・deny の JSON)は本物へ渡す python3 を PATH の先頭に置く。
# 引数の位置で見ないのは、`-I` などの前置きの引数が付いても検出器の呼び出しだけを落とすため。
# パスは本文へ埋めず環境変数で渡す(理由は `case-table.sh` の `place_encoding_pythons`)。
fresh_project
failing_python_dir="$project_dir"
CODE_STYLE_CASE_PYTHON="$(command -v python3)" || exit 1
export CODE_STYLE_CASE_PYTHON
cat >"$failing_python_dir/python3" <<'SH'
#!/bin/sh
for arg in "$@"; do case "$arg" in *python-code-style-violations.py | *rust-code-style-violations.py) exit 1 ;; esac; done
exec "${CODE_STYLE_CASE_PYTHON:?}" "$@"
SH
chmod +x "$failing_python_dir/python3"
# 違反の無い内容で走らせる。違反があると、検出器が落ちなくても通常の違反で deny になり、このケースが落ちない。
fresh_project
python_clean_payload="$(jq -n --arg f "$project_dir/a.py" '{tool_name: "Write", tool_input: {file_path: $f, content: "x = 1\n"}}')"
report_case deny "$(expected_decision deny "$(judge_payload "$hook" "$python_clean_payload" "$failing_python_dir:$PATH")")" "Python の検出器が異常終了したら止める"

report_planted_python_cases "$hook" "$python_chain_payload"

cases_before=$cases_reported
report_write_cases <<'CASES'
deny|if の条件に && で組んだ式を置くのを止める(Rust)|a.rs|if a && b {}
deny|¦¦ で組んだ条件も止める(Rust)|a.rs|if a ¦¦ b {}
deny|条件の中の呼び出しの引数に置いた && も止める(Rust)|a.rs|if f(a && b) {}
deny|文字とライフタイムを括弧と取り違えずに組んだ条件を止める(Rust)|a.rs|fn f<'a>(x: &'a str) {@@ let c = '{';@@ if a && b {}@@}
pass|組んだ条件を名前の付いた変数へ入れてから if に置けば通す(Rust)|a.rs|let ok = a && b;@@if ok {}
pass|参照の && は数えない(Rust)|a.rs|if a == &&b {}
pass|条件の中のクロージャの本体の && は数えない(Rust)|a.rs|if v.iter().any(¦x¦ x.a && x.b) {}
pass|本体をブロックで書いたクロージャの && は数えない(Rust)|a.rs|if v.iter().any(¦x¦ { x.a && x.b }) {}
pass|引数の無いクロージャの ¦¦ を数えない(Rust)|a.rs|if run(¦¦ a && b) {}
pass|move を付けたクロージャの本体の && は数えない(Rust)|a.rs|if f(move ¦x¦ x.a && x.b) {}
pass|ビット演算の & は数えない(Rust)|a.rs|if a & b {}
pass|文字列・raw 文字列・コメントの中は数えない(Rust)|a.rs|let s = "if a && b {}";@@// if a && b {}@@/* if a && b {} */@@let r = r#"if a && b {}"#;
pass|r#if をキーワードの if と読まない(Rust)|a.rs|let v = r#if(a && b);
miss|while の条件は見ない(Rust)|a.rs|while a && b {}
miss|let chain の条件は見ない(Rust)|a.rs|if let Some(x) = o && x > 0 {}
miss|match のガードは見ない(Rust)|a.rs|match o { Some(x) if x > 0 && y => x, _ => 0 };
miss|型引数の閉じの直後の && は単項と読んで数えない(Rust)|a.rs|if v == Foo::<A> && y {}
miss|条件にブロック式を置いた if は、その { を本体と読んで後ろの else if の連鎖を見ない(Rust)|a.rs|if match x { A => true, _ => false } {} else if c {}
miss|条件にブロック式を置いた if は、その { を本体と読んで後ろの && を見ない(Rust)|a.rs|if unsafe { g() } && h {}
pass|ライフタイムの直後の && は参照の単項と読んで数えない(Rust)|a.rs|if f('a: { break 'a &&b }) {}
deny|else if の 2 段を止める(Rust)|a.rs|if a {@@} else if b {@@}
deny|else if で 3 つ目の分岐を足すのを止める(Rust)|a.rs|if a {} else if b {} else if c {} else {}
deny|if だけを包んだ else { if … } も止める(Rust)|a.rs|if a {@@} else {@@ if b {@@ }@@}
deny|値として使う if の else if の連鎖も止める(Rust)|a.rs|let x = if a { 1 } else if b { 2 } else { 3 };
deny|値として使う if の else { if … } も止める(Rust)|a.rs|let x = if a { 1 } else {@@ if b { 2 } else { 3 }@@};
deny|if let のパターンの波括弧を本体と取り違えない(Rust)|a.rs|if let S { a } = s {@@} else if c {@@}
pass|if と else の 2 分岐は通す(Rust)|a.rs|if a {} else {}
pass|else のブロックで if の前に文があれば連鎖に数えない(Rust)|a.rs|if a {} else { log(); if b {} }
pass|else のブロックで if の後に文があれば連鎖に数えない(Rust)|a.rs|if a {} else { if b {} log(); }
pass|早期 return で並べた if は通す(Rust)|a.rs|if a { return 1; }@@if b { return 2; }
deny|値として使う if の枝の値に置いた if を止める(Rust)|a.rs|let x = if a { if b { 1 } else { 2 } } else { 3 };
deny|値として使う if の条件に置いた if を止める(Rust)|a.rs|let x = if (if a { b } else { c }) { 1 } else { 2 };
deny|枝の中で変数に入れた値として使う if も止める(Rust)|a.rs|let x = if a {@@ let y = if b { 1 } else { 2 };@@ y@@} else { 3 };
deny|枝の中のクロージャが返す値として使う if も止める(Rust)|a.rs|let x = if a { v.map(¦y¦ if y { 1 } else { 2 }) } else { w };
overdeny|クロージャの本体に直接書いた unit の if の入れ子も止まる(Rust)|a.rs|v.iter().for_each(¦x¦ if a { if b { h(); } else { i(); } } else { g(); });
pass|本体を { … } で包んだクロージャの unit の if の入れ子は通す(Rust)|a.rs|v.iter().for_each(¦x¦ { if a { if b { h(); } else { i(); } } else { g(); } });
deny|match の腕の値として使う if の中の if も止める(Rust)|a.rs|let r = match v { 0 => if a { if b { 1 } else { 2 } } else { 3 }, _ => 0 };
overdeny|match の腕に直接書いた unit の if の入れ子も止まる(Rust)|a.rs|match v {@@ 0 => if a { if b { h(); } else { i(); } } else { g(); },@@ _ => {}@@}
pass|腕の本体を { … } で包んだ unit の if の入れ子は通す(Rust)|a.rs|match v {@@ 0 => { if a { if b { h(); } else { i(); } } else { g(); } },@@ _ => {}@@}
pass|枝の中の値を選ばない if は通す(Rust)|a.rs|let x = if a {@@ if b {@@ log();@@ }@@ 1@@} else { 2 };
pass|match の腕の if の中の else の無い if は通す(Rust)|a.rs|match v { 0 => if a { if b { h(); } } else { g(); }, _ => {} }
pass|並べた 2 つの値として使う if は入れ子に数えない(Rust)|a.rs|let x = (if a { 1 } else { 2 }) + if b { 3 } else { 4 };
pass|文の if の枝の中の値として使う if は通す(Rust)|a.rs|if a {@@ let y = if b { 1 } else { 2 };@@ use_it(y);@@}
miss|ブロック末尾の値として使う if の入れ子は見ない(Rust)|a.rs|fn f() -> u8 {@@ if a { if b { 1 } else { 2 } } else { 3 }@@}
overdeny|マクロの呼び出しの中の if も数える(Rust)|a.rs|let t = quote! {@@ if a && b {}@@};
miss|閉じない文字列を含む内容は、その手前の違反も見ない(Rust)|a.rs|if a && b {}@@let s = "x;
miss|対にならない括弧を含む内容は見ない(Rust)|a.rs|fn f() {@@ if a && b {}
miss|ブロックを本体に持つ腕の match のガードは見ない(Rust)|a.rs|match o { Some(x) if x > 0 && y => { x } _ => 0 };
pass|matches! のガードの if を本体の無い if と読む(Rust)|a.rs|let m = matches!(x, A if c && d);@@if ok {}
deny|式を本体に持つクロージャの後ろの引数の && は数える(Rust)|a.rs|if f(¦x¦ x.a, b && c) {}
deny|クロージャを渡した呼び出しの後ろの && は数える(Rust)|a.rs|if f(¦x¦ x) && g {}
miss|余分な閉じ括弧を含む内容は見ない(Rust)|a.rs|if a && b {}@@}
deny|値として使う if の else のブロックの末尾に置いた値として使う if を止める(Rust)|a.rs|let x = if a { 1 } else { log(); if b { 2 } else { 3 } };
pass|match r#if(…) の r#if を本体を持つ if と読まない(Rust)|a.rs|match r#if(a && b) { _ => {} }
CASES
report_cases_ran "Rust の Write の表" "$cases_before"

cases_before=$cases_reported
report_edit_cases <<'CASES'
deny|既存の if の後ろへ else if を足して連鎖を作る編集を止める(Rust)|a.rs|fn f() {@@    if a {@@        x();@@    }@@}@@|        x();@@    }|        x();@@    } else if b {@@        y();@@    }
deny|既存の組んだ条件と同じ綴りの 2 つ目を足す編集を止める(Rust)|a.rs|fn f() {@@    if a && b {}@@    let x = 1;@@}@@|    let x = 1;|    if a && b {}
pass|既存の連鎖の枝の中身だけを書き換える編集は通す(Rust)|a.rs|fn f() {@@    if a {@@        x();@@    } else if b {@@        y();@@    }@@}@@|x();|z();
pass|組んだ条件を抱えたファイルへの無関係な編集は通す(Rust)|a.rs|fn f() {@@    if a && b {}@@    let x = 1;@@}@@|let x = 1;|let x = 2;
pass|既存の値として使う if の入れ子の枝の値だけを書き換える編集は通す(Rust)|a.rs|fn f() {@@    let x = if a { if b { 1 } else { 2 } } else { 3 };@@}@@|{ 1 }|{ 4 }
miss|既存の連鎖の末尾に else if を足す編集は止めない(Rust)|a.rs|fn f() {@@    if a {@@    } else if b {@@    }@@}@@|    } else if b {@@    }|    } else if b {@@    } else if c {@@    }
miss|書き換え前が字句に分けられないなら書き換え後を見ない(Rust)|a.rs|fn f() {@@    let s = "x;@@}@@|let s = "x;|let s = "x";@@    if a && b {}
overdeny|既存の連鎖の先頭の条件を書き換える編集は止まる(Rust)|a.rs|fn f() {@@    if a {@@    } else if b {@@    }@@}@@|if a {|if ready {
pass|既存の組んだ条件より上に行を足す編集は通す(Rust)|a.rs|fn f() {@@    if a && b {}@@}@@|fn f() {|// c@@fn f() {
CASES
report_cases_ran "Rust の Edit の表" "$cases_before"

cases_before=$cases_reported
report_multi_edit_cases <<'CASES'
deny|2 つ目の置き換えで連鎖を作る MultiEdit を止める(Rust)|a.rs|fn f() {@@    if a {@@        x();@@    }@@}@@|[{"old_string":"x();","new_string":"y();"},{"old_string":"y();\n    }","new_string":"y();\n    } else if b {\n    }"}]
CASES
report_cases_ran "Rust の MultiEdit の表" "$cases_before"

cases_before=$cases_reported
report_reason_cases <<'CASES'
deny の理由に、タグ・条件の行・条件を載せる(Rust)|a.rs|fn f() {@@ if a && b {}@@}|combined-if-condition|:2: if a && b — 条件を名前の付いた変数へ入れる
deny の理由に、改行をまたぐ条件を空白を詰めて載せる(Rust)|a.rs|fn f() {@@ if a@@    && b {}@@}|combined-if-condition|:2: if a && b — 条件を名前の付いた変数へ入れる
deny の理由に、else if の条件の組んだ条件をその行で載せる(Rust)|a.rs|fn f() {@@ if a {@@ } else if b && c {}@@}|combined-if-condition|:3: if b && c — 条件を名前の付いた変数へ入れる
deny の理由に、連鎖の先頭の条件を載せる(Rust)|a.rs|fn f() {@@ if a {@@ } else if b {}@@}|else-if-chain|:2: if a … else if — else if を連ねない
deny の理由に、内側の if の行と条件を載せる(Rust)|a.rs|fn f() {@@let x = if a {@@ if b { 1 } else { 2 } } else { 3 };}|combined-ternary|:3: if b … else — 値として使う if の中に値として使う if を置かない
deny の理由に、呼び出し・メソッド・文字列を含む条件をソースの綴りのまま載せる(Rust)|a.rs|fn f() {@@ if f(x).y && s == "a" {}@@}|combined-if-condition|:2: if f(x).y && s == "a" — 条件を名前の付いた変数へ入れる
値として使う if の else { if … } は else-if-chain の 1 件だけで、deny の理由の combined-ternary に載せない(Rust)|a.rs|let x = if a { 1 } else {@@ if b { 2 } else { 3 }@@};|combined-ternary|:|載らない
deny の理由に、else if の連鎖の最後の else のブロックの中の値として使う if を載せる(Rust)|a.rs|let x = if a { 1 } else if b { 2 } else { g(if c { 3 } else { 4 }) };|combined-ternary|:1: if c … else — 値として使う if の中に値として使う if を置かない
deny の理由に、別の連鎖の中で続きになった値として使う if も、外側の連鎖の中の if として載せる(Rust)|a.rs|let x = if a { g(if b { 1 } else { if c { 2 } else { 3 } }) } else { 4 };|combined-ternary|:1: if c … else — 値として使う if の中に値として使う if を置かない
deny の理由に、次の行から始まる条件をその行で載せる(Rust)|a.rs|fn f() {@@ if@@ a && b {}@@}|combined-if-condition|:3: if a && b — 条件を名前の付いた変数へ入れる
値として使う if の枝の中の文の if の else if は、deny の理由の combined-ternary に載せない(Rust)|a.rs|let x = if a { if c {} else if d {} else {}; 1 } else { 2 };|combined-ternary|:|載らない
CASES
report_cases_ran "Rust の deny の理由の表" "$cases_before"

fresh_project
rust_chain_payload="$(jq -n --arg f "$project_dir/a.rs" '{tool_name: "Write", tool_input: {file_path: $f, content: "fn f() {\n    if a {\n    } else if b {\n    }\n}\n"}}')"
hook_only_path
report_case pass "$(expected_decision pass "$(judge_payload "$hook" "$rust_chain_payload" "$limited_path")")" "python3 が無ければ .rs の編集を通す"

fresh_project
rust_clean_payload="$(jq -n --arg f "$project_dir/a.rs" '{tool_name: "Write", tool_input: {file_path: $f, content: "fn f() {}\n"}}')"
report_case deny "$(expected_decision deny "$(judge_payload "$hook" "$rust_clean_payload" "$failing_python_dir:$PATH")")" "Rust の検出器が異常終了したら止める"

report_planted_python_cases "$hook" "$rust_chain_payload" "" "Rust: "

fresh_project
report_stdio_encoding_cases "$hook" <<ENCODING_CASES
deny|非 ASCII を含む elif の連鎖を、UTF-8 のときと同じ理由で止める|$(jq -nc --arg f "$project_dir/a.py" '{tool_name: "Write", tool_input: {file_path: $f, content: "if a == \"あ\":\n    pass\nelif b:\n    pass\n"}}')
deny|非 ASCII を含む else if の連鎖を、UTF-8 のときと同じ理由で止める(Rust)|$(jq -nc --arg f "$project_dir/a.rs" '{tool_name: "Write", tool_input: {file_path: $f, content: "fn f() {\n    if a == \"あ\" {\n    } else if b {\n    }\n}\n"}}')
ENCODING_CASES

if ! command -v node >/dev/null 2>&1; then
  report_unrunnable 走る "node が無い" "code-style-cases.sh の TS / JS の表"
  exit "$cases_failed"
fi
NODE_PATH="${NODE_PATH:+$NODE_PATH:}$(npm root -g 2>/dev/null)"
export NODE_PATH
if ! node -e 'require.resolve("typescript")' >/dev/null 2>&1; then
  report_unrunnable 走る "typescript が無い" "code-style-cases.sh の TS / JS の表(npm install -g typescript で入る)"
  exit "$cases_failed"
fi

cases_before=$cases_reported
report_write_cases <<'CASES'
deny|if の条件に && を直接置くのを止める|a.ts|if (ready && visible) {}
deny|if の条件に ¦¦ を直接置くのを止める|a.ts|if (a ¦¦ b) {}
deny|否定で包んだ組み合わせも止める|a.ts|if (!(a && b)) {}
pass|名前を付けた変数へ入れてから if に置く形は通す|a.ts|const isShown = ready && visible;@@if (isShown) {}
pass|単独の条件は通す|a.ts|if (list.length === 0) {}
pass|if の条件の中のコールバックの && は数えない|a.ts|if (items.some(item => item.a && item.b)) {}
pass|?? は条件の組み合わせとして数えない|a.ts|if (value ?? fallback) {}
miss|while の条件の && は見ない(規範が if だけ)|a.ts|while (a && b) {}
deny|else の枝に三項演算子を連ねるのを止める|a.ts|const size = small ? 1 : medium ? 2 : 3;
deny|then の枝に三項演算子を入れるのを止める|a.ts|const size = a ? (b ? 1 : 2) : 3;
deny|条件に三項演算子を入れるのを止める|a.ts|const size = (a ? b : c) ? 1 : 2;
deny|枝の中の関数呼び出しの引数の三項演算子も止める|a.ts|const label = a ? format(b ? 1 : 2) : '';
deny|JSX の中の入れ子も止める|View.tsx|export const View = () => (a ? <A x={b ? 1 : 2} /> : null);
pass|並べただけの三項演算子は通す|a.ts|const pair = [a ? 1 : 2, b ? 3 : 4];
pass|条件型の入れ子は三項演算子ではないので通す|a.ts|type Kind<T> = T extends string ? 'text' : T extends number ? 'number' : 'other';
pass|?. と省略可能な引数を三項演算子と取り違えない|pick.ts|const pick = (x?: number) => x?.toString() ?? '';
pass|JSX の本文の ' と ? で読み違えない|View.tsx|export function View() {@@  return <p>Don't you know? {a ? 'y' : 'n'}</p>;@@}
deny|else if で 3 つ目の分岐を足すのを止める|a.ts|if (a) {} else if (b) {} else {}
deny|else を置かない if と else if の 2 段も止める|a.ts|if (a) {} else if (b) {}
deny|ブロックを持たない else if の連鎖も止める|a.ts|if (a) x(); else if (b) y(); else z();
deny|else のブロックに if だけを置いた形も連鎖として止める|a.ts|if (a) {} else { if (b) {} }
deny|then のブロックの中の else if の連鎖も止める|a.ts|if (x) {@@  if (a) {} else if (b) {}@@}
pass|if と else の 2 分岐は通す|a.ts|if (a) {} else {}
pass|else のブロックで if の前に別の文があれば連鎖として数えない|a.ts|if (a) {} else { log(); if (b) {} }
pass|else のブロックで if の後に別の文があれば連鎖として数えない|a.ts|if (a) {} else { if (b) {} log(); }
pass|早期 return で並べた if は通す|first.ts|export function first() {@@  if (a) return 1;@@  if (b) return 2;@@  return 3;@@}
pass|文字列とコメントの中の else if は数えない|a.ts|const s = 'if (a) {} else if (b) {}'; // else if (c)
deny|.cjs の else if も止める|run.cjs|if (a) {} else if (b) {}
deny|関数名がファイル名と違うのを止める|format-date.ts|export function toLabel() {}
deny|トップレベルの関数を 2 つ置くのを止める|Button.tsx|export function Button() {}@@function helper() {}
deny|アロー関数を入れた const も関数として数える|Button.tsx|export const Button = () => null;@@const helper = async () => 1;
deny|as で包んだ関数も数える|Button.tsx|export function Button() {}@@export const other = (() => 1) as () => number;
pass|ケバブケースのファイル名とキャメルケースの関数名は同じとみなす|use-toggle.ts|export const useToggle = () => {};
pass|ファイル名と同じ名前の関数 1 つと値は通す|Button.tsx|const Size = 3;@@export function Button() { const inner = () => Size; return inner(); }
pass|オーバーロードのシグネチャは数えない|parse.ts|export function parse(x: string): number;@@export function parse(x: number): number;@@export function parse(x: unknown) { return 0; }
pass|無名の default export は数えない|whatever.ts|export default function () {}
pass|index は関数を束ねるので外す|index.ts|export function a() {}@@export function b() {}
pass|テストファイルは外す|format.test.ts|function setup() {}@@function other() {}
pass|__tests__ の下は外す|__tests__/helpers.ts|export function a() {}@@export function b() {}
pass|型宣言ファイルは外す|global.d.ts|declare function a(): void;@@declare function b(): void;
pass|本体の無い declare の関数は 1 ファイル 1 関数に数えない|f.ts|declare function g(): void;@@export function f() {}
pass|ストーリーは外す|Button.stories.tsx|export const Primary = () => null;@@export const Secondary = () => null;
pass|設定ファイルは外す|vite.config.ts|export default defineConfig({});@@function plugin() {}@@function other() {}
miss|呼び出しで包んだ関数(memo 等)は数えない|Button.tsx|export function Button() {}@@export const Row = memo(() => null);
pass|.js も対象で、規約どおりなら通す|sum.js|export function sum(a, b) { return a + b; }
deny|.mjs の違反も止める|run.mjs|if (a && b) {}
pass|対象外の拡張子は見ない|a.rb|if a and b then end
pass|対象外の拡張子(.json)は見ない|a.json|{"if (a && b)": 1}
deny|4 段目に入る if を止める|a.ts|if (a) { if (b) { if (c) { if (d) {} } } }
pass|3 段までの入れ子は通す|a.ts|if (a) { if (b) { if (c) {} } }
deny|for・for in・for of・while も 1 段と数える|a.ts|for (;;) { for (const k in o) { for (const v of w) { while (a) {} } } }
deny|do も 1 段と数える|a.ts|do { if (a) { if (b) { if (c) {} } } } while (z);
deny|switch と try も 1 段と数える|a.ts|switch (k) { case 1: try { if (a) { if (b) {} } } finally {} }
deny|catch の中も try の 1 段に入る|a.ts|try {} catch (e) { if (a) { if (b) { if (c) {} } } }
pass|catch の中を try と別の段に数えない|a.ts|try {} catch (e) { if (a) { if (b) {} } }
deny|finally の中も try の 1 段に入る|a.ts|try {} finally { if (a) { if (b) { if (c) {} } } }
pass|finally の中を try と別の段に数えない|a.ts|try {} finally { if (a) { if (b) {} } }
deny|with も 1 段と数える|a.js|with (o) { if (a) { if (b) { if (c) {} } } }
deny|then にブロックを置かず続けた if も 1 段と数える(max-depth と違う)|a.ts|if (a) if (b) if (c) if (d) x();
pass|case を 1 段と数えない|a.ts|switch (k) { case 1: if (a) { if (b) {} } }
pass|ラベル付き文を段に数えない|a.ts|L: for (;;) { if (a) { if (b) {} } }
pass|素のブロックを段に数えない|a.ts|for (;;) { { if (a) { if (b) {} } } }
pass|namespace の本体を段に数えない|a.ts|namespace N { if (a) { if (b) { if (c) {} } } }
pass|関数の中で数え直す|a.ts|if (a) { if (b) { if (c) { const run = () => { if (d) {} }; } } }
pass|メソッドの中で数え直す|a.ts|if (a) { if (b) { if (c) { const o = { run() { if (d) {} } }; } } }
pass|static ブロックの中で数え直す|a.ts|if (a) { if (b) { if (c) { class X { static { if (d) {} } } } } }
deny|関数の本体の中でも 4 段目は止める|a.ts|export function a() { if (a) { if (b) { if (c) { if (d) {} } } } }
deny|4 段目に ) が欠けた文を置くのも止める(構文エラーも回復した構文木で見る)|a.ts|if (a) { if (b) { if (c) { if (d {} } } }
deny|引数を 4 つ取る関数を止める|f.ts|export function f(a, b, c, d) {}
pass|引数が 3 つの関数は通す|f.ts|export function f(a, b, c) {}
deny|アロー関数の 4 つも止める|a.ts|run((a, b, c, d) => 0);
deny|関数式の 4 つも止める|a.ts|run(function (a, b, c, d) {});
deny|クラスのメソッドの 4 つも止める|a.ts|class C { m(a, b, c, d) {} }
deny|オブジェクトのメソッドの 4 つも止める|a.ts|const o = { m(a, b, c, d) {} };
deny|コンストラクタの 4 つも止める|a.ts|class C { constructor(a, b, c, d) {} }
deny|コンストラクタの引数プロパティも 1 つと数える|a.ts|class C { constructor(private a: number, private b: number, c: number, d: number) {} }
deny|無名の default export の関数の 4 つも止める|whatever.ts|export default function (a, b, c, d) {}
deny|残余引数も 1 つと数える|f.ts|export function f(a, b, c, ...d) {}
pass|分割代入 1 つは 1 つと数える|f.ts|export function f({ a, b, c, d }) {}
deny|分割代入と既定値の引数も 1 つずつ数える|f.ts|export function f({ a }, [b], c, d = 1) {}
pass|this 引数は数えない(max-params の既定と違う)|f.ts|export function f(this: Window, a: number, b: number, c: number) {}
deny|this 引数を除いて 4 つなら止める|f.ts|export function f(this: Window, a: number, b: number, c: number, d: number) {}
deny|.js の 4 つも止める|sum.js|export function sum(a, b, c, d) { return a + b + c + d; }
miss|本体の無いオーバーロードは数えない(max-params と違う)|f.ts|export function f(a: number, b: number, c: number, d: number): void;@@export function f(...args: number[]) {}
miss|関数型の型注釈は数えない(max-params と違う)|a.ts|type Handler = (a: A, b: B, c: C, d: D) => void;
miss|) が欠けた関数は本体の無い宣言と読まれるので数えない(検出器は落ちない)|f.ts|export function f(a, b, c, d {}
overdeny|呼ぶ側が引数の数を決めるコールバックも止める(Express のエラーミドルウェア)|a.ts|app.use((err, req, res, next) => {});
deny|describe の中の describe を止める|a.test.ts|describe('a', () => {@@  describe('b', () => {});@@});
pass|ファイル直下に並べた test は通す|a.test.ts|test('a', () => {});@@test('b', () => {});
pass|1 段の describe の中に並べた test は通す|a.test.ts|describe('a', () => {@@  test('b', () => {});@@  test('c', () => {});@@});
pass|並べた describe は通す|a.test.ts|describe('a', () => {});@@describe('b', () => {});
pass|トップレベルの describe.each は 1 段と数える(表を渡す呼び出しをグルーピングと数えない)|a.test.ts|describe.each([[1], [2]])('n=%i', n => {@@  test('b', () => {});@@});
deny|間の関数をまたいだ入れ子も止める|a.test.ts|describe('a', () => {@@  [1, 2].forEach(n => {@@    describe(`n=${n}`, () => {});@@  });@@});
deny|function 式を本体にした入れ子も止める|a.test.js|describe('a', function () {@@  describe('b', function () {});@@});
deny|.spec. のファイルも見る|a.spec.ts|describe('a', () => {@@  describe('b', () => {});@@});
deny|__tests__ の下のファイルも見る|__tests__/a.ts|describe('a', () => {@@  describe('b', () => {});@@});
deny|.tsx のテストも見る|View.test.tsx|describe('a', () => {@@  describe('b', () => {});@@});
pass|テストでないファイルの入れ子は見ない|a.ts|describe('a', () => {@@  describe('b', () => {});@@});
pass|ストーリーのファイルの入れ子は見ない(1 ファイル 1 関数の例外のうちテストの綴りだけで見分ける)|a.stories.ts|describe('a', () => {@@  describe('b', () => {});@@});
deny|context も describe と同じグルーピングと数える|a.test.js|describe('a', () => {@@  context('b', () => {});@@});
deny|xcontext もグルーピングと数える|a.test.js|xcontext('a', () => {@@  describe('b', () => {});@@});
deny|suite もグルーピングと数える|a.test.ts|suite('a', () => {@@  describe('b', () => {});@@});
deny|fdescribe もグルーピングと数える|a.test.ts|fdescribe('a', () => {@@  describe('b', () => {});@@});
deny|xdescribe もグルーピングと数える|a.test.ts|xdescribe('a', () => {@@  describe('b', () => {});@@});
deny|Playwright の test.describe もグルーピングと数える|a.spec.ts|test.describe('a', () => {@@  describe('b', () => {});@@});
pass|test.describe 以外の test の呼び出しはグルーピングと数えない|a.spec.ts|test.describe('a', () => {@@  test.beforeEach(() => {});@@  test('b', () => {});@@});
pass|グルーピングの名前に修飾でない名前が続く呼び出しは数えない|a.spec.ts|test.describe('a', () => {@@  test.beforeEach(async ({ context }) => {@@    await context.route('**', route => route.continue());@@  });@@});
deny|describe.each(表)(名前, 本体) の入れ子も止める|a.test.ts|describe('a', () => {@@  describe.each([[1], [2]])('n=%i', n => {});@@});
deny|タグ付きテンプレートの describe.each の入れ子も止める|a.test.ts|describe('a', () => {@@  describe.each`@@    n@@    ${1}@@  `('n=$n', ({ n }) => {});@@});
deny|describe.for の入れ子も止める|a.test.ts|describe('a', () => {@@  describe.for([1, 2])('n=%i', n => {});@@});
deny|describe.only の中の入れ子も止める|a.test.ts|describe.only('a', () => {@@  describe('b', () => {});@@});
deny|describe.skip の入れ子も止める|a.test.ts|describe('a', () => {@@  describe.skip('b', () => {});@@});
deny|describe.concurrent の入れ子も止める|a.test.ts|describe('a', () => {@@  describe.concurrent('b', () => {});@@});
deny|describe.sequential の入れ子も止める|a.test.ts|describe('a', () => {@@  describe.sequential('b', () => {});@@});
deny|describe.shuffle の入れ子も止める|a.test.ts|describe('a', () => {@@  describe.shuffle('b', () => {});@@});
deny|describe.skipIf(条件)(名前, 本体) の入れ子も止める|a.test.ts|describe('a', () => {@@  describe.skipIf(ci)('b', () => {});@@});
deny|describe.runIf(条件)(名前, 本体) の入れ子も止める|a.test.ts|describe('a', () => {@@  describe.runIf(ci)('b', () => {});@@});
deny|test.describe.fixme の入れ子も止める|a.spec.ts|test.describe('a', () => {@@  test.describe.fixme('b', () => {});@@});
deny|test.describe.serial の入れ子も止める|a.spec.ts|test.describe('a', () => {@@  test.describe.serial('b', () => {});@@});
deny|test.describe.parallel の入れ子も止める|a.spec.ts|test.describe('a', () => {@@  test.describe.parallel('b', () => {});@@});
deny|修飾を連ねた入れ子も止める|a.spec.ts|test.describe('a', () => {@@  test.describe.serial.only('b', () => {});@@});
pass|本体の関数を渡さない呼び出しはグルーピングと数えない|a.test.ts|describe('a', () => {@@  describe.skip('b');@@  test('c', () => {});@@});
deny|閉じ括弧が欠けた入れ子も止める(構文エラーも回復した構文木で見る)|a.test.ts|describe('a', () => {@@  describe('b', () => {
overdeny|テストの枠組み以外から読んだ同じ名前の関数の入れ子も止める(名前だけで見るため)|a.test.ts|import { describe } from './dsl';@@describe('a', () => {@@  describe('b', () => {});@@});
miss|外の関数に置いた describe を describe の中から呼ぶ形は止めない(呼び出し先を辿らない)|a.test.ts|function cases() {@@  describe('b', () => {});@@}@@describe('a', () => {@@  cases();@@});
miss|mocha の既定の置き場(test/ の下で .test. を持たない)のファイルは見ない(テストのファイルとみなす綴りの外)|test/a.js|describe('a', () => {@@  describe('b', () => {});@@});
pass|条件に関数を渡した skipIf の 1 段は通す|a.test.ts|describe.skipIf(() => ci)('b', () => {});
miss|本体を名前で渡す入れ子は見ない(本体の関数を引数に持つ呼び出しだけをグルーピングと数える)|a.test.ts|describe('a', () => {@@  describe('b', body);@@});
deny|オプションを名前と本体の間に置いた入れ子も止める|a.spec.ts|test.describe('a', () => {@@  test.describe('b', { tag: '@slow' }, () => {});@@});
deny|本体の後に引数を置いた入れ子も止める|a.test.ts|describe('a', () => {@@  describe('b', () => {}, 1000);@@});
pass|1 段の describe の中に並べた it は通す|a.test.ts|describe('a', () => {@@  it('b', () => {});@@});
pass|名前でない式から始まる呼び出しは数えない|a.test.ts|describe('a', () => {@@  this.describe('b', () => {});@@});
CASES
report_cases_ran "Write の表" "$cases_before"

cases_before=$cases_reported
report_edit_cases <<'CASES'
deny|既存のファイルへ組んだ条件を足すのを止める|a.ts|const x = 1;|const x = 1;|const x = 1;@@if (a && b) {}
pass|書き換え前から在った違反は、無関係な編集では止めない|a.ts|if (a && b) {}@@const x = 1;|const x = 1;|const x = 2;
deny|既存の違反があっても、同じ綴りの違反を 1 つ増やせば止める|a.ts|if (a && b) {}@@const x = 1;|const x = 1;|if (a && b) {}
pass|既存の違反を直す編集は通す|a.ts|if (a && b) {}|if (a && b) {}|const ok = a && b;@@if (ok) {}
pass|書き換え前から 2 つあった関数の片方を直す編集は通す|Button.tsx|export function Button() {}@@function helper() { return 1; }|return 1|return 2
deny|既存のファイルに 2 つ目の関数を足すのを止める|Button.tsx|export function Button() {}|export function Button() {}|export function Button() {}@@function helper() {}
deny|既存の else if の条件に組んだ条件を足すのを止める|a.ts|if (a) {} else if (b) {}|else if (b)|else if (b && c)
pass|既存の連鎖の枝の中身を書き換える編集は通す|a.ts|if (a) { x(); } else if (b) {}|x();|y();
deny|既存の if と else に else if を挟むのを止める|a.ts|if (a) {} else {}|} else {}|} else if (b) {} else {}
miss|既存の連鎖の末尾に else if を足す編集は止めない(先頭の条件で突き合わせるため)|a.ts|if (a) {} else if (b) {}|else if (b) {}|else if (b) {} else if (c) {}
miss|else { if } の連鎖の中に else if を足す編集は止めない(先頭の条件で突き合わせるため)|a.ts|if (a) {} else { if (b) {} }|if (b) {}|if (b) {} else if (c) {}
overdeny|既存の連鎖の先頭の条件を書き換える編集は止める(先頭の条件で突き合わせるため)|a.ts|if (a) {} else if (b) {}|if (a)|if (ready)
pass|old_string が見つからない編集はツールが失敗するので見ない|a.ts|const x = 1;|nothing|if (a && b) {}
deny|CRLF のファイルでも既存の if と else に else if を挟むのを止める|a.ts|if (a) {␍@@} else {␍@@}␍@@|{␍@@} else {|{␍@@} else if (b) {␍@@} else {
pass|else if は前の if と同じ段に数える|a.ts|if (a) {} else if (b) { if (c) {} }|if (c) {}|if (c) { if (d) {} }
deny|else のブロックに if だけを置いた形は else if と違い 1 段深く数える|a.ts|if (a) {} else { if (b) { if (c) {} } }|if (c) {}|if (c) { if (d) {} }
pass|書き換え前から在った 4 段は、無関係な編集では止めない|a.ts|if (a) { if (b) { if (c) { if (d) {} } } }@@const x = 1;|const x = 1;|const x = 2;
pass|既存の 4 段の上に行を足す編集は通す(行番号で突き合わせない)|a.ts|const x = 1;@@if (a) { if (b) { if (c) { if (d) {} } } }|const x = 1;|const x = 1;@@const y = 2;
deny|既存の 3 段の中に 4 段目を足すのを止める|a.ts|if (a) { if (b) { if (c) {} } }|if (c) {}|if (c) { if (d) {} }
deny|既存の 4 段の中に 5 段目を足すのも止める|a.ts|if (a) { if (b) { if (c) { if (d) {} } } }|if (d) {}|if (d) { if (e) {} }
deny|既存の 3 段を if で包んで 4 段にするのを止める|a.ts|if (b) { if (c) { if (d) {} } }|if (b) { if (c) { if (d) {} } }|if (a) { if (b) { if (c) { if (d) {} } } }
deny|既存の 4 段と同じ綴りの 4 段をもう 1 つ足すのを止める|a.ts|if (a) { if (b) { if (c) { if (d) {} } } }@@const x = 1;|const x = 1;|if (a) { if (b) { if (c) { if (d) {} } } }
pass|既存の 4 段目の文の本体を書き換える編集は通す|a.ts|if (a) { if (b) { if (c) { if (d) { x(); } } } }|x();|y();
pass|既存の 4 段目の do の本体を書き換える編集は通す(do の見出しに本体を含めない)|a.ts|if (a) { if (b) { if (c) { do { x(); } while (z); } } }|x();|y();
pass|既存の 4 段を 3 段に直す編集は通す|a.ts|if (a) { if (b) { if (c) { if (d) {} } } }|{ if (d) {} }|{}
overdeny|既存の 4 段目の文の条件を書き換える編集は止める(見出しの綴りで突き合わせるため)|a.ts|if (a) { if (b) { if (c) { if (d) {} } } }|if (d)|if (ready)
pass|既存の 4 段目の複数行の見出しを 1 行に直す編集は通す(空白を詰めて突き合わせるため)|a.ts|if (a) { if (b) { if (c) { for (const v of@@  w) {} } } }|for (const v of@@  w)|for (const v of w)
miss|既存の 4 段目の文を消して、同じ綴りの 4 段目を別の場所に足す編集は止めない(綴りの数で突き合わせるため)|a.ts|if (a) { if (b) { if (c) { if (d) {} } } }@@for (;;) { while (e) { switch (k) {} } }|if (a) { if (b) { if (c) { if (d) {} } } }@@for (;;) { while (e) { switch (k) {} } }|if (a) { if (b) { if (c) {} } }@@for (;;) { while (e) { switch (k) { default: if (d) {} } } }
pass|書き換え前から 4 段目に ) が欠けた文を持つファイルでも、無関係な編集では止めない(検出器が落ちない)|a.ts|if (a) { if (b) { if (c) { if (d {} } } }@@const x = 1;|const x = 1;|const x = 2;
pass|既存の 4 段目の try の本体を書き換える編集は通す(try の見出しに本体を含めない)|a.ts|if (a) { if (b) { if (c) { try { x(); } finally {} } } }|x();|y();
pass|既存の 4 段目の switch の本体を書き換える編集は通す|a.ts|if (a) { if (b) { if (c) { switch (k) { case 1: x(); } } } }|x();|y();
pass|既存の 4 段目の for の本体を書き換える編集は通す|a.ts|if (a) { if (b) { if (c) { for (;;) { x(); } } } }|x();|y();
pass|既存の 4 段目の while の本体を書き換える編集は通す|a.ts|if (a) { if (b) { if (c) { while (z) { x(); } } } }|x();|y();
pass|既存の 4 段目の with の本体を書き換える編集は通す|a.js|if (a) { if (b) { if (c) { with (o) { x(); } } } }|x();|y();
pass|既存の 4 段目の本体の前のコメントだけを書き換える編集は通す(見出しに本体の前のコメントを含めない)|a.ts|if (a) { if (b) { if (c) { if (d) /* old */ {} } } }|/* old */|/* new */
pass|既存の 4 段目の文の直前の行コメントだけを書き換える編集は通す(見出しに文の前のコメントを含めない)|a.ts|if (a) { if (b) { if (c) {@@// old@@if (d) {} } } }|// old|// new
overdeny|既存の 4 段目の do の条件を書き換える編集は止める(見出しの綴りで突き合わせるため)|a.ts|if (a) { if (b) { if (c) { do {} while (z); } } }|while (z)|while (ready)
deny|既存の 3 つの関数に引数を 1 つ足すのを止める|f.ts|export function f(a, b, c) {}|c)|c, d)
deny|既存の 4 つの関数に 5 つ目を足すのも止める(引数の名前の並びで突き合わせるため)|f.ts|export function f(a, b, c, d) {}|d)|d, e)
pass|既存の 4 つの関数の本体を書き換える編集は通す|f.ts|export function f(a, b, c, d) { x(); }|x();|y();
pass|既存の 4 つの無名のアロー関数の本体を書き換える編集は通す|a.ts|run((a, b, c, d) => x());|x()|y()
pass|既存の 4 つの関数の上に行を足す編集は通す(行番号で突き合わせない)|f.ts|const x = 1;@@export function f(a, b, c, d) {}|const x = 1;|const x = 1;@@const y = 2;
pass|既存の 4 つの関数の引数の型を書き換える編集は通す(型を綴りに含めない)|f.ts|export function f(a: number, b, c, d) {}|a: number|a: string
pass|既存の 4 つの関数の引数の既定値を書き換える編集は通す(既定値を綴りに含めない)|f.ts|export function f(a, b, c, d = 1) {}|d = 1|d = 2
pass|分割代入の中の既定値を書き換える編集は通す|f.ts|export function f({ a = 1 }, b, c, d) {}|a = 1|a = 2
pass|配列の分割代入の中の既定値を書き換える編集は通す|f.ts|export function f([a = 1], b, c, d) {}|a = 1|a = 2
pass|計算されたプロパティ名の中の空白を整える編集は通す|a.ts|class C { [k  +  j](a, b, c, d) {} }|[k  +  j]|[k + j]
pass|既存の 4 つの関数を 3 つに直す編集は通す|f.ts|export function f(a, b, c, d) {}|, d)|)
overdeny|既存の 4 つの関数の引数の名前を書き換える編集は止める(引数の名前の並びで突き合わせるため)|f.ts|export function f(a, b, c, d) {}|d)|value)
overdeny|既存の 4 つのメソッドの名前を書き換える編集は止める(関数名で突き合わせるため)|a.ts|class C { m(a, b, c, d) {} }|m(|run(
overdeny|既存の 5 つの関数を 4 つに減らす編集も止める|f.ts|export function f(a, b, c, d, e) {}|, e)|)
pass|既存の 5 つの関数を一度に 3 つまで減らす編集は通す|f.ts|export function f(a, b, c, d, e) {}|, d, e)|)
deny|既存の 4 つの関数と同じ綴りの関数をもう 1 つ足すのを止める|a.ts|class C { m(a, b, c, d) {} }|class C {|class D { m(a, b, c, d) {} }@@class C {
pass|既存の 4 つの無名の default export の関数を持つファイルでも、無関係な編集では止めない(検出器が落ちない)|whatever.ts|export default function (a, b, c, d) {}@@const x = 1;|const x = 1;|const x = 2;
deny|既存の 1 段の describe の中に describe を足すのを止める|a.test.ts|describe('a', () => {@@  test('x', () => {});@@});|  test('x', () => {});|  describe('b', () => {});
pass|書き換え前から在った入れ子は、無関係な編集では止めない|a.test.ts|describe('a', () => {@@  describe('b', () => {});@@});@@const x = 1;|const x = 1;|const x = 2;
pass|既存の入れ子の上に行を足す編集は通す(行番号で突き合わせない)|a.test.ts|const x = 1;@@describe('a', () => {@@  describe('b', () => {});@@});|const x = 1;|const x = 1;@@const y = 2;
pass|既存の入れ子の内側の本体を書き換える編集は通す|a.test.ts|describe('a', () => {@@  describe('b', () => {@@    test('x', () => {});@@  });@@});|test('x'|test('y'
pass|既存の入れ子の外側の名前を書き換える編集は通す(外側の名前を綴りに含めない)|a.test.ts|describe('a', () => {@@  describe('b', () => {});@@});|describe('a'|describe('A'
pass|既存の内側の describe.each の表を書き換える編集は通す(表を綴りに含めない)|a.test.ts|describe('a', () => {@@  describe.each([[1]])('n=%i', n => {});@@});|[[1]]|[[2]]
overdeny|既存の入れ子の内側の名前を書き換える編集は止める(内側の名前で突き合わせるため)|a.test.ts|describe('a', () => {@@  describe('b', () => {});@@});|describe('b'|describe('c'
deny|既存の入れ子と同じ綴りの入れ子をもう 1 つ足すのを止める|a.test.ts|describe('a', () => {@@  describe('b', () => {});@@});@@const x = 1;|const x = 1;|describe('a', () => {@@  describe('b', () => {});@@});
deny|既存の入れ子の内側にもう 1 段足すのも止める|a.test.ts|describe('a', () => {@@  describe('b', () => {@@    test('x', () => {});@@  });@@});|    test('x', () => {});|    describe('c', () => {});
pass|既存の入れ子を平らに直す編集は通す|a.test.ts|describe('a', () => {@@  describe('b', () => {@@    test('x', () => {});@@  });@@});|  describe('b', () => {@@    test('x', () => {});@@  });|  test('x', () => {});
pass|書き換え前から閉じ括弧が欠けた入れ子を持つファイルでも、無関係な編集では止めない(検出器が落ちない)|a.test.ts|const x = 1;@@describe('a', () => {@@  describe('b', () => {|const x = 1;|const x = 2;
deny|既存の describe を新しい describe で包むのを止める|a.test.ts|describe('b', () => {@@  test('x', () => {});@@});|describe('b', () => {@@  test('x', () => {});@@});|describe('a', () => {@@  describe('b', () => {@@    test('x', () => {});@@  });@@});
pass|既存の入れ子の内側のオプションを書き換える編集は通す(見出しに名前の引数だけを含める)|a.test.ts|describe('a', () => {@@  describe('b', { timeout: 1000 }, () => {});@@});|1000|2000
pass|既存の入れ子の内側の Playwright のタグを書き換える編集は通す(見出しに名前の引数だけを含める)|a.spec.ts|test.describe('a', () => {@@  test.describe('b', { tag: '@slow' }, () => {});@@});|'@slow'|'@fast'
pass|既存の入れ子の skipIf の条件の関数を書き換える編集は通す|a.test.ts|describe('a', () => {@@  describe.skipIf(() => ci)('b', () => {});@@});|() => ci|() => !ci
pass|既存の入れ子の skipIf の条件を関数に書き換える編集は通す(条件に関数を渡した skipIf の入れ子を 1 件と数える)|a.test.ts|describe('a', () => {@@  describe.skipIf(ci)('b', () => {});@@});|skipIf(ci)|skipIf(() => ci)
pass|既存の入れ子の内側の名前の引数の中の空白だけを変える編集は通す(見出しの空白を詰める)|a.test.ts|describe('a', () => {@@  describe('b' + 'c', () => {});@@});|'b' + 'c'|'b'  +  'c'
CASES
report_cases_ran "Edit の表" "$cases_before"

cases_before=$cases_reported
report_multi_edit_cases <<'CASES'
pass|MultiEdit で足した違反を後の置き換えで直すなら通す|a.ts|const x = 1;@@|[{"old_string":"const x = 1;","new_string":"if (a && b) {}"},{"old_string":"if (a && b) {}","new_string":"const ok = a && b; if (ok) {}"}]
deny|MultiEdit の最後まで残った違反は止める|a.ts|const x = 1;@@|[{"old_string":"const x = 1;","new_string":"if (a && b) {}"},{"old_string":"if (a && b) {}","new_string":"if (a && b) { run(); }"}]
pass|置き換え元が見つからない置き換えがあれば、後の置き換えで足した違反も見ない|a.ts|const x = 1;@@|[{"old_string":"nothing","new_string":"const y = 2;"},{"old_string":"const x = 1;","new_string":"if (a) {} else if (b) {}"}]
deny|replace_all は全部置き換えた後の内容で見る|a.ts|const s = 'MARK';@@MARK;@@|[{"old_string":"MARK","new_string":"if (a && b) {}","replace_all":true}]
pass|replace_all でなければ最初の 1 つだけ置き換えて見る|a.ts|const s = 'MARK';@@MARK;@@|[{"old_string":"MARK","new_string":"if (a && b) {}"}]
CASES
report_cases_ran "MultiEdit の表" "$cases_before"

cases_before=$cases_reported
report_reason_cases <<'CASES'
deny の理由に、タグ・行・見出しを載せる|a.ts|const x = 1;@@if (a) {@@  if (b) {@@    if (c) {@@      if (d) {}@@    }@@  }@@}|nesting-depth|:5: if (d) — ブロックのネストは 3 段まで
deny の理由に、関数名と this を除いた引数の並びを載せる|f.ts|const x = 1;@@export function f(this: Window, a: number, b = 2, { c }, ...d) {}|parameter-count|:2: f(a, b, {…}, ...d) — 引数は 3 つまで
deny の理由に、無名のアロー関数の引数の並びを載せる|a.ts|const x = 1;@@run((a, b, c, d) => 0);|parameter-count|:2: (a, b, c, d) => — 引数は 3 つまで
deny の理由に、コンストラクタの引数の並びを constructor の名前で載せる|a.ts|const x = 1;@@class C { constructor(a, b, c, d) {} }|parameter-count|:2: constructor(a, b, c, d) — 引数は 3 つまで
deny の理由に、名前の無い関数式の引数の並びを function の形で載せる|a.ts|const x = 1;@@run(function (a, b, c, d) {});|parameter-count|:2: function (a, b, c, d) — 引数は 3 つまで
deny の理由に、タグ・行・内側のグルーピングの見出しを載せる|a.test.ts|describe('a', () => {@@  describe.each([[1]])('n=%i', n => {});@@});|test-nesting|:2: describe.each('n=%i') — グルーピングの中にグルーピングを置かない
deny の理由に、条件に関数を渡した skipIf の入れ子を名前を渡す呼び出しの見出しで載せる(件数は Edit の表の「条件を関数に書き換える」行が見る)|a.test.ts|describe('a', () => {@@  describe.skipIf(() => ci)('b', () => {});@@});|test-nesting|:2: describe.skipIf('b') — グルーピングの中にグルーピングを置かない
CASES
report_cases_ran "deny の理由の表" "$cases_before"

# 構文解析器の有無と異常終了。NODE_PATH を差し替えた一時ディレクトリの `typescript` を読ませる。
#
# 書く内容は期待と逆の答えになるものを選ぶ。pass を期待するなら違反を含む内容(違反の無い内容だと、構文解析器が無いので通したのか違反が無いので通したのか区別できない)、
# deny を期待するなら違反の無い内容(検出器が落ちなくても通常の違反で deny になり、ケースが落ちなくなる)。
#
# $1 期待 / $2 ケース名 / $3 一時の typescript の index.js の中身(空なら typescript を置かない)
parser_case() {
  local expected="$1" label="$2" module_body="$3" project modules file_path content payload output status=0
  content='if (a && b) {}'
  [ "$expected" = "deny" ] && content='const x = 1;'

  fresh_project
  project="$project_dir"
  modules="$project/modules"
  mkdir -p "$modules"
  if [ -n "$module_body" ]; then
    mkdir -p "$modules/typescript"
    printf '%s\n' "$module_body" >"$modules/typescript/index.js"
  fi
  file_path="$project/a.ts"
  payload="$(jq -n --arg f "$file_path" --arg c "$content" '{tool_name: "Write", tool_input: {file_path: $f, content: $c}}')"
  output="$(cd "$project" && printf '%s' "$payload" | NODE_PATH="$modules" CLAUDE_PROJECT_DIR="$project" bash "$hook")" || status=$?
  report_case "$expected" "$(expected_decision "$expected" "$(judge_output "$output" "$status")")" "$label"
}
parser_case pass "typescript が見つからなければ通す" ""
parser_case pass "コンパイラ API を持たない typescript(7 系の形)なら通す" "module.exports = {};"
parser_case deny "検出器が異常終了したら止める" "module.exports = { createSourceFile() { throw new Error('boom'); }, SyntaxKind: {}, ScriptKind: {}, ScriptTarget: {} };"

# node が無い環境は通す。
fresh_project
no_node_payload="$(jq -n --arg f "$project_dir/a.ts" '{tool_name: "Write", tool_input: {file_path: $f, content: "if (a && b) {}"}}')"
hook_only_path
report_case pass "$(expected_decision pass "$(judge_payload "$hook" "$no_node_payload" "$limited_path")")" "node が無ければ通す"

exit "$cases_failed"

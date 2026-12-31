#!/usr/bin/env bash
#
# 判定表の走行部。フックへ JSON を流し、期待どおりの判定になるかを 1 行ずつ報告する。
# 走行部を使う表と、`report_case` / `report_cases_ran` だけを使い期待の語を自前で持つ表がある
# (下の 4 つの期待はフックの表の話)。どれがどちらかは `hooks/README.md`「配線」。走行部も `report_case` だけでもない表
# (`unrunnable-cases.sh`・`stdio-encoding-report-cases.sh`・`post-edit-rust-cases.sh`・`harness/githooks/inherited-git-env-cases.sh`・`harness/githooks/lint-shell-scripts-cases.sh`・`harness/githooks/pre-push-cases.sh`・`harness/githooks/failed-checks-cases.sh`・`../skills/verify-storybook/scripts/verify-storybook-cases.sh`・`../library/rust/cases/lint-level-attributes-cases.sh`・`../library/rust/cases/lints-inheritance-cases.sh`・`../library/rust/cases/pre-push-checks-cases.sh`・`../library/typescript/cases/added-code-style-violations-cases.sh`・`../skills/implementation-flow/scripts/diff-line-mutations-cases.sh`・`../scaffold/lib/scaffold-cases.sh`)も、何を使うかは同じ「配線」が持つ。
#
# 使い方: `source "…/case-table.sh" || exit 1` のあとで次のどれかを呼ぶ。source した時点で、git がリポジトリに固有とする環境変数(`GIT_DIR` など)と `GIT_TEMPLATE_DIR` が外れる。
#   run_case_table <フックのパス>              # 標準入力から `期待|コマンド` の表を読む
#   run_labeled_case_table <フックのパス>      # 標準入力から `期待|ケース名|コマンド` の表を読む
#   hook_judge <フックのパス> <コマンド>       # 1 件だけ判定する
#   judge_payload <フックのパス> <JSON>        # 入力の JSON を組んで 1 件だけ判定する
#   judge_output <出力> <終了コード>           # 走らせ終えたフックの出力から判定する
#   expected_decision <期待> <判定>            # `miss` / `overdeny` を表の綴りへ戻す
#   report_case <期待> <判定> <ケースの名前>   # 1 件の結果を `ok` / `NG` で報告する
#   report_cases_ran <表の名前> <回す前の件数> # 表のケースが 1 件以上走ったかを報告する
#   report_planted_python_cases <フックのパス> <JSON> [<環境変数>] [<見出し>] # python3 を乗っ取る json.py などを置いても止まるかを報告する
#   planted_python_verdict <フックのパス> <作業ディレクトリ> <環境変数> # 標準入力の JSON を、場所と環境を変えたフックへ流して判定する
#   report_stdio_encoding_cases <フックのパス>  # python3 の標準入出力が ASCII / EUC-JP でも、UTF-8 のときと同じ判定になるかを報告する
#   report_unrunnable <期待> <理由> <ケース名>  # 道具やロケールが欠けて走らせられなかったケースを、CI が空なら skip、空でなければ NG で報告する
#   deny_reason                                 # 標準入力の deny の JSON から理由を書く
#   path_without <外すコマンド> <置き場>        # PATH から 1 つのコマンドを外した PATH を書く
#   fixture_git <ディレクトリ> <git の引数…>    # 表が作る一時のリポジトリで、走らせる人の git の設定を外して git を打つ
#
# 食い違いは `report_case` の戻り値と、変数 `cases_failed`(1 件でもあれば 1)の両方で分かる。
# 表をループで回す判定表は、最後の文を `exit "$cases_failed"` にする。
#
# 期待は 4 つ(表ごと飛ばすときの `走る` は `report_unrunnable`)。`miss` / `overdeny` の綴りを `pass` / `deny` と分けてあるのは、並べると
# 次に読む人がバグ・意図した挙動と読み違えてフック側の Why not ごと消しにいくため。
#
# | 期待 | 意味 |
# | --- | --- |
# | `deny` | 止まってほしい |
# | `pass` | 止まってはいけない(誤検知したら信用を失う側) |
# | `miss` | **意図した取りこぼし。** 止められれば理想だが、誤検知を避けるために諦めた形 |
# | `overdeny` | **受け入れた誤検知。** 止まってほしくないが、避けるコストが釣り合わない形 |
#
# **判定表は共有してよいが、フック本体は共有しない。** 表は `source` が失敗すれば
# その場で落ちて分かるが、フックは PreToolUse のフェイルオープンに吸われて黙って
# 素通りする(hooks/README.md「強制力の序列」)。この非対称が、フック側で
# 入力の取り出しを各自持っている理由。
#
# JSON の組み立てと読み取りに python3 を使う。フック本体が外部コマンドへ依存しないのは
# フックが素通りしても気づけないからで、手で走らせるこの表は落ちれば分かる。
# 標準入力から渡すのは、長さの上限を固定するケースが argv では
# `Argument list too long` でフックまで届かないため(実測)。

# 最初のコマンドより前に置いた指示なので、ファイル全体に効く。`cases_failed` は source した側が読み、
# このファイルの中では書くだけなので未使用と出る。
# shellcheck disable=SC2034

# 食い違ったケースがあれば 1 になる。
cases_failed=0

# `report_case` を呼んだ回数。
cases_reported=0

# 呼び出し元(linked worktree からの push で GIT_DIR を渡す pre-push など)の git の環境変数を外す。残すと、判定表が一時リポジトリへ
# 打つ `git init` や commit が、その指す先のリポジトリに当たる。git が無ければ固有の環境変数は外さずに続ける(そのときは表も git を打てない)。
# `GIT_CONFIG_COUNT` で渡した `safe.directory` なども消える(global の設定に書けば効く)が、渡されたリポジトリを守るほうを優先する。
# 固有の一覧に入らない `GIT_TEMPLATE_DIR` も外す。残すと、設定を外した git でも、走らせる人の template のフックを一時リポジトリへ写す。
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars 2>/dev/null) GIT_TEMPLATE_DIR

# フックへ 1 件流し、判定を標準出力へ書く。
#
# @param $1 フックのパス
# @param $2 フックへ渡すコマンド本文
# @param $3 フックを走らせるときの PATH(既定は呼び出し側のまま)。フックが外部コマンドの
#           有無で経路を変える場合に、無い側の経路を狙って踏むために渡す
# @returns `deny` / `pass`、または期待に無い結果だったことを示す `error(...)`
#
# **`deny` は「出力が空でない」では見ない。** permissionDecision を `allow` に変えても、
# hookEventName を変えても、JSON を壊しても、末尾に `exit 1` を足しても出力は空でないので、
# それだけ見る表は全件通ってしまう(実測)。JSON として読んで決定の中身を確かめ、
# フックが 0 で終わることまで見る(PreToolUse は exit 2 以外の異常終了を素通りさせる)。
hook_judge() {
  local hook="$1" command_text="$2" hook_env_path="${3:-$PATH}" payload
  payload="$(printf '%s' "$command_text" |
    python3 -c 'import json,sys; print(json.dumps({"tool_input":{"command":sys.stdin.read()}}))')"
  judge_payload "$hook" "$payload" "$hook_env_path"
}

# 組んだ入力の JSON をフックへ 1 件流し、判定を標準出力へ書く。`hook_judge` の
# `tool_input.command` だけでは足りない入力(`session_id` やツール名を持つもの)に使う。
#
# @param $1 フックのパス
# @param $2 フックへ渡す入力の JSON
# @param $3 フックを走らせるときの PATH(`hook_judge` と同じ)
# @returns `hook_judge` と同じ
judge_payload() {
  local hook="$1" payload="$2" hook_env_path="${3:-$PATH}" output status
  output="$(printf '%s' "$payload" | PATH="$hook_env_path" bash "$hook")"
  status=$?
  judge_output "$output" "$status"
}

# 走らせ終えたフックの出力と終了コードから判定を標準出力へ書く。フックを走らせる前に PATH や
# 置き場を差し替える判定表が、`judge_payload` を通さずに使う。
#
# @param $1 フックの標準出力
# @param $2 フックの終了コード
# @returns `hook_judge` と同じ
judge_output() {
  local output="$1" status="$2"
  if [ "$status" -ne 0 ]; then
    printf 'error(exit=%s)' "$status"
    return 0
  fi
  if [ -z "$output" ]; then
    printf 'pass'
    return 0
  fi
  printf '%s' "$output" | python3 -c '
import json, sys

try:
    output = json.load(sys.stdin)["hookSpecificOutput"]
except Exception as error:
    print("error(json: %s)" % type(error).__name__)
    raise SystemExit(0)

event = output.get("hookEventName")
decision = output.get("permissionDecision")
if event != "PreToolUse":
    print("error(event=%s)" % event)
    raise SystemExit(0)
if decision == "deny":
    print("deny")
else:
    print("error(decision=%s)" % decision)
'
}

# 標準入力の表を 1 行ずつ走らせ、`ok` / `NG` を報告する。
#
# @param $1 フックのパス
# @param $2 フックを走らせるときの PATH(既定は呼び出し側のまま。`hook_judge` と同じ)
# @param $3 報告する行に付ける見出し(既定は無し)。同じフックを条件を変えて 2 回走らせる
#           ときに、どちらの表の行かを読み分けるために渡す
# @returns 表の形は `期待|コマンド`。コマンド中の `@@` は改行に置き換わる
#          (1 行に収めるため。改行区切りで連ねた形も 1 ケースとして書ける)
#          食い違いが 1 件でもあれば 1、すべて期待どおりなら 0 で返る
run_case_table() {
  local hook="$1" hook_env_path="${2:-$PATH}" label_prefix="${3:-}"
  local expected case_command decision failed=0
  while IFS='|' read -r expected case_command; do
    [ -n "$case_command" ] || continue
    case_command="${case_command//@@/$'\n'}"
    decision="$(hook_judge "$hook" "$case_command" "$hook_env_path")"
    report_case "$expected" "$(expected_decision "$expected" "$decision")" "$label_prefix$case_command" || failed=1
  done
  return "$failed"
}

# 標準入力の `期待|ケース名|コマンド` の表を 1 行ずつ走らせ、`ok` / `NG` をケース名で報告する。
# ケース名に止める・通す理由を書きたい表(取り込み元のまま残した形など)に使う。
#
# @param $1 フックのパス
# @returns コマンドは最後の列なので `|` を含んでよい。`@@` は改行に、`⇥` はタブに置き換わる
#          (`<<-` の字下げのようにタブそのものが意味を持つケースを 1 行に書くため)。
#          食い違いが 1 件でもあれば 1、すべて期待どおりなら 0 で返る
run_labeled_case_table() {
  local hook="$1" expected label case_command decision failed=0
  while IFS='|' read -r expected label case_command; do
    [ -n "$case_command" ] || continue
    case_command="${case_command//@@/$'\n'}"
    case_command="${case_command//⇥/$'\t'}"
    decision="$(hook_judge "$hook" "$case_command")"
    report_case "$expected" "$(expected_decision "$expected" "$decision")" "$label" || failed=1
  done
  return "$failed"
}

# 意図した取りこぼし・受け入れた誤検知は、`pass` / `deny` になるのが正解なので表の綴りへ戻す。
#
# @param $1 表に書かれた期待
# @param $2 実際の判定
# @returns 戻した判定(当たらなければ $2 のまま)
expected_decision() {
  local expected="$1" decision="$2"
  [ "$expected" = "miss" ] && [ "$decision" = "pass" ] && decision="miss"
  [ "$expected" = "overdeny" ] && [ "$decision" = "deny" ] && decision="overdeny"
  printf '%s' "$decision"
}

# 1 件の結果を `ok` / `NG` の 1 行で報告し、`cases_reported` を 1 増やす。食い違えば `cases_failed` を立てる。
#
# @param $1 期待
# @param $2 実際の判定
# @param $3 報告する行に出すケースの名前
# @returns 期待どおりなら 0、食い違えば 1
report_case() {
  local expected="$1" decision="$2" label="$3"
  cases_reported=$((cases_reported + 1))
  if [ "$decision" = "$expected" ]; then
    printf 'ok   %-8s %s\n' "$expected" "$label"
    return 0
  fi
  printf 'NG   expected=%s got=%s  %s\n' "$expected" "$decision" "$label"
  cases_failed=1
  return 1
}

# 表のケースが 1 件以上走ったか(表を回す前より `cases_reported` が増えたか)を 1 行で報告する。
#
# 表の行を消す・`read` の列がずれて全行を読み飛ばすと、ループは `report_case` を 1 回も呼ばずに終わり、
# `exit "$cases_failed"` は 0 のまま通る。回す前の件数を先に数値か確かめるのは、空の綴りを 0 と読むと
# 表の前に報告した件数だけで ok になるため。
#
# @param $1 報告に出す表の名前
# @param $2 表を回す前の `cases_reported`
# @returns 1 件以上走ったなら 0、1 件も走っていないか回す前の件数が数値でなければ 1
report_cases_ran() {
  local table="$1" before="${2:-}"
  if ! [[ "$before" =~ ^[0-9]+$ ]]; then
    printf 'NG   %s を回す前の件数が数値ではない(%s)\n' "$table" "${before:-空}"
    cases_failed=1
    return 1
  fi
  if [[ "$cases_reported" -gt "$before" ]]; then
    printf 'ok   %s のケースが走った\n' "$table"
    return 0
  fi
  printf 'NG   %s のケースが 1 件も走っていない\n' "$table"
  cases_failed=1
  return 1
}

# python3 が読みにいく場所(作業ディレクトリ・PYTHONPATH の先)に、import すると黙って終わる・落ちる `json.py` や、起動時に
# 落ちる `sitecustomize.py` を置いてフックへ 1 件流し、それでも止まるかを 4 ケース報告する。置いたものはフックにだけ掛け、
# 判定の読み取り(`judge_output`)は呼び出し側の環境で行う。異常終了の deny は、検査が走らずに止まっただけなので NG にする。
# 置き場(`mktemp -d` と `plant_python_modules`)を作れなければ、4 ケースともフックを走らせずに `error(mktemp)` /
# `error(置き場づくり)` の NG にする。置けないまま走らせると、何も置かない入力なので deny になり黙って ok になる。
# 表の置き場が `cwd` / `raising_cwd` / `pythonpath` / `site` のどれでもなければ、フックを走らせずに `error(placement=<置き場>)`
# の NG にする。既知の置き場へ寄せると、名前を間違えたケースが別の置き場の検査として黙って ok になる。
#
# 環境は引数でだけ渡す。`$( )` やパイプの中から呼ばない(`cases_failed` が親へ戻らない)。
#
# @param $1 フックのパス
# @param $2 フックへ渡す入力の JSON(`judge_payload` の第 2 引数と同じ)。何も置かなければ deny になるもの
# @param $3 フックに足す環境変数(`名前=値` を 1 行に 1 つ。既定は無し)
# @param $4 報告する行に付ける見出し(既定は無し)。同じフックを入力を変えて 2 回走らせるときに、どちらの入力の行かを読み分けるために渡す
# @returns 4 ケースとも deny なら 0、それ以外は 1
report_planted_python_cases() {
  local hook="$1" payload="$2" environment="${3:-}" label_prefix="${4:-}" planted_dir="" planting_error="error(mktemp)"
  local placement label work_dir python_path verdict failed=0
  planted_dir="$(mktemp -d)" || planted_dir=""
  if [ -n "$planted_dir" ]; then
    planting_error="error(置き場づくり)"
    plant_python_modules "$planted_dir" && planting_error=""
  fi
  while IFS='|' read -r placement label; do
    verdict="$planting_error"
    case "$placement" in
      cwd | raising_cwd)
        work_dir="$planted_dir/$placement"
        python_path="${PYTHONPATH:-}"
        ;;
      pythonpath | site)
        work_dir="$planted_dir/neutral"
        python_path="$planted_dir/$placement"
        ;;
      *) verdict="error(placement=$placement)" ;;
    esac
    [ -n "$verdict" ] ||
      verdict="$(printf '%s' "$payload" |
        planted_python_verdict "$hook" "$work_dir" "${environment:+$environment$'\n'}PYTHONPATH=$python_path")"
    report_case deny "$verdict" "$label_prefix$label" || failed=1
  done <<'CASES'
cwd|作業ディレクトリに import で黙って終わる json.py があっても止める
pythonpath|PYTHONPATH の先に import で黙って終わる json.py があっても止める
site|PYTHONPATH の先の sitecustomize.py が起動時に落ちても止める
raising_cwd|作業ディレクトリに import で落ちる json.py があっても止める
CASES
  [ -z "$planted_dir" ] || rm -rf -- "$planted_dir"
  return "$failed"
}

# `report_planted_python_cases` が使う置き場を作る。`cwd` と `pythonpath` に黙って終わる `json.py`、`raising_cwd` に
# 落ちる `json.py`、`site` に `sitecustomize.py`、`neutral` は空(PYTHONPATH のケースの作業ディレクトリ)。
#
# @param $1 置き場の親ディレクトリ
# @returns ディレクトリとファイルをすべて作れたら 0、どれかで失敗したら 0 以外(そこから先は作らない)
plant_python_modules() {
  local planted_dir="$1"
  mkdir -p "$planted_dir/cwd" "$planted_dir/raising_cwd" "$planted_dir/pythonpath" "$planted_dir/site" "$planted_dir/neutral" &&
    printf 'raise SystemExit(0)\n' >"$planted_dir/cwd/json.py" &&
    printf 'raise RuntimeError("planted")\n' >"$planted_dir/raising_cwd/json.py" &&
    printf 'raise SystemExit(0)\n' >"$planted_dir/pythonpath/json.py" &&
    printf 'raise SystemExit(1)\n' >"$planted_dir/site/sitecustomize.py"
}

# 標準入力の JSON を、作業ディレクトリと環境変数を変えたフックへ流し、判定を標準出力へ書く。
#
# @param $1 フックのパス
# @param $2 フックを走らせる作業ディレクトリ
# @param $3 フックに足す環境変数(`名前=値` を 1 行に 1 つ)
# @returns `judge_output` と同じ。ただし理由に「異常終了」を含む deny は `error(異常終了の deny)`
planted_python_verdict() {
  local hook="$1" work_dir="$2" assignments output status verdict reason
  mapfile -t assignments < <(printf '%s' "$3")
  output="$(cd "$work_dir" && env "${assignments[@]}" bash "$hook")"
  status=$?
  verdict="$(judge_output "$output" "$status")"
  if [ "$verdict" != deny ]; then
    printf '%s' "$verdict"
    return 0
  fi
  reason="$(printf '%s' "$output" | deny_reason)"
  [[ "$reason" == *異常終了* ]] && verdict="error(異常終了の deny)"
  printf '%s' "$verdict"
}

# 標準入力の deny の JSON から理由を書く。
#
# @returns 理由を書けたら 0。JSON でない・理由が無いときは何も書かず 0 以外
deny_reason() {
  python3 -c 'import json, sys; print(json.load(sys.stdin)["hookSpecificOutput"]["permissionDecisionReason"])' 2>/dev/null
}

# python3 の標準入出力の文字コードを ASCII(`LC_ALL=C`)と EUC-JP(`localedef` で作った `ja_JP.eucJP`)に変えて、標準入力の
# 表の入力をフックへ流し、1 ケースにつき 2 行報告する。表は 1 行 1 ケースで `期待|ケースの文|入力の JSON`(期待は `deny` /
# `pass`)。判定は `encoding_verdict` が、UTF-8 モードの python3 で同じ入力を走らせた基準と比べて決める(pass の行も比べる)。
# どちらの文字コードも UTF-8 モードを `-X utf8=0` で切った python3 を PATH の先頭に置く(C ロケールでは既定で入るため)。
# PYTHONIOENCODING で変えないのは、フックの python3 が `-I` で読まないため。
# EUC-JP のロケールを使えなければ EUC-JP の行は走らせず、`report_unrunnable` で報告する(使えるかは localedef の終了コードや
# ファイルの有無ではなく、python3 がそのロケールで EUC-JP として書くかで見る)。ラッパかロケールの置き場を作れなければ、全ケースを
# フックを走らせずに `error(置き場づくり)` の NG にする(置けないまま走らせると PATH の先の本物の python3 が UTF-8 で読み、黙って
# ok になる)。表の行が 1 件も走らなければ `report_cases_ran` の NG を出す。
#
# 環境は引数でだけ渡す。`$( )` やパイプの中から呼ばない(`cases_failed` が親へ戻らない)。
#
# @param $1 フックのパス
# @returns NG を 1 行でも出したら 1(食い違い・python3 か置き場が無い・`CI` が空でないのに EUC-JP のロケールを使えない・
#          表の行が 1 件も走らない)、出さなければ 0(`skip` の行は NG に数えない)
report_stdio_encoding_cases() {
  local hook="$1" python root expected label payload python_environment baseline planting_error=""
  local encoding locale locale_dir locale_environment case_label euc_jp_locale_dir="" failed=0 before="$cases_reported"
  python="$(command -v python3)" ||
    { report_case pass "error(python3 が無い)" "標準入出力の文字コードを変えた python3 の呼び先"; return 1; }
  root="$(mktemp -d)" || { report_case pass "error(mktemp)" "標準入出力の文字コードを変えた python3 の置き場"; return 1; }
  place_encoding_pythons "$root" || planting_error="error(置き場づくり)"
  env LOCPATH="$root/locale" LC_ALL=ja_JP.eucJP "$python" -I -X utf8=0 -c \
    'import codecs, sys; sys.exit(codecs.lookup(sys.stdout.encoding).name != "euc_jp")' 2>/dev/null &&
    euc_jp_locale_dir="$root/locale"
  python_environment="ENCODING_CASE_PYTHON=$python"
  while IFS='|' read -r expected label payload; do
    [ -n "$planting_error" ] ||
      baseline="$(encoding_hook_output "$hook" "$root" "$python_environment"$'\n'"ENCODING_CASE_UTF8_MODE=1" <<<"$payload")"
    while IFS='|' read -r encoding locale locale_dir; do
      case_label="標準入出力が ${encoding} の python3 でも、${label}"
      if [ -n "$planting_error" ]; then
        report_case "$expected" "$planting_error" "$case_label" || failed=1
        continue
      fi
      if [ -z "$locale_dir" ]; then
        report_unrunnable "$expected" ロケールを作れない "$case_label" || failed=1
        continue
      fi
      locale_environment="ENCODING_CASE_UTF8_MODE=0"$'\n'"LOCPATH=$locale_dir"$'\n'"LC_ALL=$locale"
      report_case "$expected" "$(encoding_verdict "$baseline" "$(encoding_hook_output "$hook" "$root" \
        "$python_environment"$'\n'"$locale_environment" <<<"$payload")")" "$case_label" || failed=1
    done <<ENCODINGS
ASCII|C|$root/locale
EUC-JP|ja_JP.eucJP|$euc_jp_locale_dir
ENCODINGS
  done
  rm -rf -- "$root"
  report_cases_ran "標準入出力の文字コードを変えた表" "$before" || failed=1
  return "$failed"
}

# 道具やロケールが欠けて走らせられなかったケース(表ごと飛ばすなら表)を報告する。環境変数 `CI` が空なら `skip` の 1 行、
# 空でなければ NG にする。理由に欠けたものの語を入れるのは、`unrunnable-cases.sh` がその語で行を探すため。
#
# @param $1 表の期待。表ごと飛ばすときは `走る`(4 つの期待の外の語で、表が走ることを期待する)
# @param $2 理由(`typescript が無い` / `ロケールを作れない` など)
# @param $3 ケースか表の名前
# @returns `skip` を出したら 0、NG を出したら 1
report_unrunnable() {
  if [ -z "${CI:-}" ]; then
    printf 'skip     %s: %s\n' "$2" "$3"
    return 0
  fi
  report_case "$1" "error($2)" "$3"
}

# `report_stdio_encoding_cases` が使う python3 とロケールを置く。`python3` は環境変数 `ENCODING_CASE_PYTHON` の python3 を
# `-X utf8=$ENCODING_CASE_UTF8_MODE` で呼ぶ。`locale` は EUC-JP のロケール(使えるかは呼ぶ側が確かめる)の置き場。
# パスはラッパの本文へ埋めず環境変数で渡す。`%s` で埋めると空白で割れ、`%q` は C ロケールだと非 ASCII を含むパスで dash の読めない
# `$'…'` を出す。
#
# @param $1 置き場のディレクトリ
# @returns ラッパとロケールの置き場を作れたら 0、どれかで失敗したら 0 以外(ロケールを使えるかは返さない)
place_encoding_pythons() {
  local root="$1"
  mkdir -p "$root/locale" &&
    cat >"$root/python3" <<'SH' &&
#!/bin/sh
exec "${ENCODING_CASE_PYTHON:?}" -X "utf8=${ENCODING_CASE_UTF8_MODE:?}" "$@"
SH
    chmod +x "$root/python3" || return 1
  localedef -i ja_JP -f EUC-JP "$root/locale/ja_JP.eucJP" >/dev/null 2>&1
  return 0
}

# 標準入力の JSON を、PATH の先頭に置いた python3 を通してフックへ流す。
#
# @param $1 フックのパス / $2 PATH の先頭に置く python3 の置き場 / $3 フックに足す環境変数(`名前=値` を 1 行に 1 つ)
# @returns `<終了コード> <標準出力>` の 1 つの文字列(終了コードと出力を空白 1 つで区切る。出力が空なら `<終了コード> `)
encoding_hook_output() {
  local hook="$1" python_dir="$2" assignments output status
  mapfile -t assignments < <(printf '%s' "$3")
  output="$(env "${assignments[@]}" PATH="$python_dir:$PATH" bash "$hook" 2>/dev/null)"
  status=$?
  printf '%s %s' "$status" "$output"
}

# 基準(UTF-8 モード)の出力と比べた判定を書く。
# 異常終了の deny を error にしないのは、文字コードを変えたこのケースでは異常終了そのものが症状だから(乗っ取りのケースでは、置いた
# 部品が検出器を壊して想定の経路に届いていないことを指すので error にする)。
#
# @param $1 基準の `encoding_hook_output` / $2 判定する `encoding_hook_output`
# @returns `judge_output` と同じ。ただし判定するほうが deny か pass で、基準が deny でも pass でもなければ
#          `error(基準=<基準の判定>)`。pass は、基準が deny なら `基準が deny の pass`。deny は、判定するほうの理由を
#          読めなければ `error(理由を読めない)`、理由に「異常終了」を含めば `異常終了の deny`、基準が pass なら
#          `基準が pass の deny`、基準の理由を読めなければ `error(理由を読めない)`、基準と理由が同じなら `deny`、
#          違えば `理由の違う deny`
encoding_verdict() {
  local verdict reason baseline baseline_reason
  verdict="$(judge_output "${2#* }" "${2%% *}")"
  baseline="$(judge_output "${1#* }" "${1%% *}")"
  case "$verdict $baseline" in
    "pass deny") printf '基準が deny の pass'; return 0 ;;
    "pass pass") printf 'pass'; return 0 ;;
    "deny deny" | "deny pass") ;;
    "deny "* | "pass "*) printf 'error(基準=%s)' "$baseline"; return 0 ;;
    *) printf '%s' "$verdict"; return 0 ;;
  esac
  reason="$(printf '%s' "${2#* }" | deny_reason)" || { printf 'error(理由を読めない)'; return 0; }
  [[ "$reason" == *異常終了* ]] && { printf '異常終了の deny'; return 0; }
  [ "$baseline" = pass ] && { printf '基準が pass の deny'; return 0; }
  baseline_reason="$(printf '%s' "${1#* }" | deny_reason)" || { printf 'error(理由を読めない)'; return 0; }
  [ "$reason" = "$baseline_reason" ] && { printf 'deny'; return 0; }
  printf '理由の違う deny'
}

# PATH から 1 つのコマンドを外した PATH を書く。そのコマンドを持つディレクトリは、中のほかのファイルへの symlink を並べた
# ディレクトリに差し替える(ディレクトリごと外すと、同じ場所にある python3 や bash まで消えるため)。
# `/` で始まらない項目と空の項目は、呼んだ時点の作業ディレクトリから見た絶対パスに直して書く。
#
# @param $1 外すコマンド
# @param $2 差し替えたディレクトリを作る置き場(呼び出し側が消す)
path_without() {
  local command_name="$1" dir farm new_path=""
  local -a dirs
  # `read` は末尾の空の項目を 1 つ捨てるので、区切りを 1 つ足して渡す。
  IFS=: read -ra dirs <<<"$PATH:"
  for dir in "${dirs[@]}"; do
    [[ "$dir" == /* ]] || dir="$PWD/$dir"
    farm="$dir"
    if [ -e "$dir/$command_name" ]; then
      farm="$(mktemp -d "$2/without-$command_name.XXXXXX")" || exit 1
      ln -s "$dir"/* "$farm"/
      rm -f -- "$farm/$command_name"
    fi
    new_path="${new_path:+$new_path:}$farm"
  done
  printf '%s' "$new_path"
}

# 表が作る一時のリポジトリで git を打つ。走らせる人の global・system の設定(`init.templateDir`・署名など)を外し、commit の
# 名前を決める(`GIT_COMMITTER_NAME` などの環境変数があれば、そちらが勝つ)。呼んだ git にだけ効き、表のほかの git と、
# 表が自分で起動するフックや検査には及ぼさない。
#
# @param $1 git を打つディレクトリ(`init` なら作るリポジトリそのもの。無ければ git が落ちる)
# @param $@ 残りは git へ渡す引数
fixture_git() {
  local dir="$1"
  shift
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$dir" -c user.name=case-table \
    -c user.email=case-table@example.invalid "$@"
}

#!/usr/bin/env bash
#
# `check-candidates.py` の判定表。ケースごとに一時の git リポジトリと試作の差分を組み、案ごとの結果・終了コード・後に残るものが
# 期待どおりかを 1 コマンドで確かめる。
#
# 使い方: bash plugins/harness-core/skills/arena/scripts/check-candidates-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら判定が変わっている。
#
# 期待は `verdict` が書く 1 語。案ごとに `checked:<終了コード>` か `rejected` を `,` で並べ、`exit=<終了コード>` を続ける。スクリプトの
# 一時ディレクトリに何か残れば `+残った` が付く。報告は `hooks/lib/case-table.sh` の `report_case` / `report_cases_ran` だけを使う。

# ケース名の中のバッククォートは Markdown の字句、`bash -c` へ渡す本文の `$1` は渡した先で展開させる綴り。
# shellcheck disable=SC2016
set -uo pipefail

scripts_dir="$(cd "$(dirname "$0")" && pwd)"
script="$scripts_dir/check-candidates.py"
# shellcheck source=../../../hooks/lib/case-table.sh
source "$scripts_dir/../../../hooks/lib/case-table.sh"

# 呼び出し元から渡った git の環境(pre-push の GIT_DIR など)が、一時リポジトリへの git の操作に効かないよう外す。
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_TEMPLATE_DIR
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=cases GIT_AUTHOR_EMAIL=cases@example.invalid
export GIT_COMMITTER_NAME=cases GIT_COMMITTER_EMAIL=cases@example.invalid

work="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$work"' EXIT
mkdir "$work/tmp"

# `value` を標準出力へ、印を付けて標準エラーへ書き、`fail` なら 7 で終わる検査。
cat >"$work/check.sh" <<'CHECK'
cat value
echo "err-$(cat value)" >&2
[ "$(cat value)" != fail ] || exit 7
CHECK
check=(-- bash "$work/check.sh")

# `value` と `protected` を持つ一時リポジトリを作って cd する。
init_repo() {
  local repo
  repo="$(mktemp -d "$work/repo.XXXX")"
  cd "$repo" || exit 1
  git init -q -b main
  echo base >value
  echo base >protected
  git add value protected
  git commit -qm base
}

# 1 行のファイルを書き換える差分を `$work/<名前>.patch` に書く。
#
# @param $1 名前
# @param $2 書き換えた後の行
# @param $3 パス(省くと `value`)
write_patch() {
  local path="${3:-value}"
  printf 'diff --git a/%s b/%s\n--- a/%s\n+++ b/%s\n@@ -1 +1 @@\n-base\n+%s\n' \
    "$path" "$path" "$path" "$path" "$2" >"$work/$1.patch"
}

# スクリプトを走らせる python3 と、足す環境変数。差し替えたケースが、終わりに戻す。
trial_python=(python3 -I)
trial_env=(TMPDIR="$work/tmp")

# スクリプトを走らせ、結果を 1 語にして書く。標準出力と標準エラーは `$work/out`・`$work/err` に残す。
#
# @param $@ スクリプトへ渡す引数
verdict() {
  local status rows left=
  env "${trial_env[@]}" "${trial_python[@]}" "$script" "$@" >"$work/out" 2>"$work/err"
  status=$?
  [ -z "$(ls -A "$work/tmp")" ] || left=+残った
  rows="$(jq -r '[.[] | if .status == "checked" then "checked:\(.returncode)" else .status end] | join(",")' "$work/out")"
  printf '%s exit=%s%s' "$rows" "$status" "$left"
}

# 案 a と b を、`--allow value` で走らせた結果を書く。
#
# @param $@ `--` と検査のコマンド
two_candidates() {
  verdict --allow value "$work/a.patch" "$work/b.patch" "$@"
}

# 直前に走らせた結果から、案ごとの 1 項目を `,` で並べて書く。
#
# @param $1 項目の名前
field() {
  jq -r --arg name "$1" '[.[][$name] | rtrimstr("\n")] | join(",")' "$work/out"
}

# 控えた PID のどれかが動いているかを書く。止められたプロセスが消えるまで少し待つ。
#
# @param $1 PID を 1 行に 1 つ控えたファイル
# @returns `stopped` / `running`。1 つも控えていなければ `no-pid`、確かめる `ps` が無ければ `no-ps`
background_state() {
  local pids state
  command -v ps >/dev/null || { printf 'no-ps'; return 0; }
  [ -s "$1" ] || { printf 'no-pid'; return 0; }
  pids="$(paste -sd, "$1")"
  for _ in $(seq 20); do
    # 回収する親がいない環境ではゾンビが残るので、動いていないものに数える。
    state="$(ps -o stat= -p "$pids" | grep -v '^Z')"
    [ -n "$state" ] || { printf 'stopped'; return 0; }
    sleep 0.1
  done
  printf 'running'
}

# 背景の `sleep 30` が終わるまで待っていれば `+待った` を書く。
#
# @param $1 走らせる前の `SECONDS`
waited_mark() {
  [ $((SECONDS - $1)) -lt 25 ] || printf '+待った'
}

write_patch a a
write_patch b b
write_patch c c

# --- 案ごとの結果 ---

init_repo
report_case "checked:0,checked:0 exit=0" "$(two_candidates "${check[@]}")" "2 案とも検査に通ったら、0 で終わる"
report_case "a,b" "$(field stdout)" "結果は差分を渡した順に、案ごとの標準出力を持つ"
report_case "err-a,err-b" "$(field stderr)" "結果は案ごとの標準エラーを持つ"
report_case "checked:0,checked:0,checked:0 exit=0" \
  "$(verdict --allow value "$work/"{a,b,c}.patch "${check[@]}")" "3 案も走らせる"

write_patch fail fail
report_case "checked:7,checked:0 exit=1" \
  "$(verdict --allow value "$work/"{fail,b}.patch "${check[@]}")" "検査に落ちた案があっても次の案を検査し、1 で終わる"

# 1 案目が退けられ、理由に語があれば、`verdict` の結果をそのまま書く。
#
# @param $1 理由に含むはずの語
# @param $@ 2 つ目からは `verdict` の引数
rejected_verdict() {
  local word="$1" got
  shift
  got="$(verdict "$@")"
  [ "$got" = "rejected,checked:0 exit=1" ] || { printf '%s' "$got"; return 0; }
  jq -r '.[0].reason' "$work/out" | grep -qF -- "$word" && printf '%s' "$got" && return 0
  printf 'rejected:理由が違う'
}

before="$cases_reported"
write_patch no-context x && sed -i.bak 's/-base/-missing/' "$work/no-context.patch"
{ cat "$work/a.patch"; write_patch outside x protected; cat "$work/outside.patch"; } >"$work/mixed.patch"
printf 'diff --git a/protected b/value2\nsimilarity index 100%%\nrename from protected\nrename to value2\n' >"$work/rename.patch"
write_patch unchanged base
while IFS='|' read -r name word label; do
  report_case "rejected,checked:0 exit=1" \
    "$(rejected_verdict "$word" --allow value --allow value2 "$work/$name.patch" "$work/b.patch" "${check[@]}")" "$label"
done <<'CASES'
no-context|当たらない|当たらない差分は退け、次の案は検査する
no-context|value|当たらない理由に、git が挙げたファイル名が入る
mixed|['protected']|`--allow` のファイルと一緒に外のファイルを変えた差分は退ける
rename|['protected']|`--allow` に無いファイルを、あるパスへ改名する差分は退ける
unchanged|何も変わらない|当てても何も変わらない差分は退ける
CASES
report_cases_ran "退ける差分の表" "$before"

printf -- '--- a/value\n+++ b/value\n@@ -1,9 +1,9 @@\n-base\n+a\n' >"$work/miscounted.patch"
report_case "checked:0,checked:0 exit=0" \
  "$(verdict --allow value "$work/"{miscounted,b}.patch "${check[@]}")" "\`@@\` の行数が違うだけの差分は、数え直して当てる"

printf '%s' "$(cat "$work/a.patch")" >"$work/no-newline.patch"
{ cat "$work/b.patch"; echo; } >"$work/blank-line.patch"
report_case "checked:0,checked:0 exit=0" \
  "$(verdict --allow value "$work/"{no-newline,blank-line}.patch "${check[@]}")" "末尾の改行が無い差分も、空行が余る差分も当てる"

two_candidates -- bash -c 'printf "\377"; printf "\377" >&2' >/dev/null
report_case "�,�" "$(field stdout)" "UTF-8 でない標準出力は、読めないバイトを置き換えて返す"
report_case "�,�" "$(field stderr)" "UTF-8 でない標準エラーは、読めないバイトを置き換えて返す"

two_candidates -- printf '%s ' x -- y >/dev/null
report_case "x -- y ,x -- y " "$(field stdout)" "検査のコマンドの引数にある \`--\` は、そのまま渡す"

trial_python=(python3 -I -X utf8=0)
trial_env+=(LC_ALL=C)
two_candidates -- printf '値' >/dev/null
report_case "値,値" "$(field stdout)" "標準出力の文字コードが ASCII でも、結果を UTF-8 で書く"
trial_python=(python3 -I)
trial_env=(TMPDIR="$work/tmp")

init_repo
echo base >値
git add 値
git commit -qm non-ascii
write_patch non-ascii x 値
report_case "checked:0,checked:0 exit=0" \
  "$(verdict --allow value --allow 値 "$work/"{non-ascii,b}.patch "${check[@]}")" "ASCII 以外のファイル名も \`--allow\` で許せる"

# --- どの環境で試すか ---

init_repo
other="$(mktemp -d "$work/other.XXXX")"
git init -q "$other"
trial_env+=(GIT_DIR="$other/.git" GIT_WORK_TREE="$other" GIT_INDEX_FILE="$other/.git/index")
report_case "checked:0,checked:0 exit=0" "$(two_candidates "${check[@]}")" "\`GIT_DIR\` などが別のリポジトリを指していても、作業ディレクトリのリポジトリで試す"
trial_env=(TMPDIR="$work/tmp")

init_repo
mkdir "$work/hooks"
printf '#!/bin/sh\ntouch "%s/hook-ran"\nexit 1\n' "$work" >"$work/hooks/post-checkout"
chmod +x "$work/hooks/post-checkout"
git config --file "$work/hooks.config" core.hooksPath "$work/hooks"
trial_env+=(GIT_CONFIG_GLOBAL="$work/hooks.config")
report_case "checked:0,checked:0 exit=0" "$(two_candidates "${check[@]}")" "利用者の設定に落ちる post-checkout があっても試せる"
report_case absent "$([ -e "$work/hook-ran" ] && echo present || echo absent)" "試作の木を作るとき、利用者の設定の post-checkout を走らせない"
trial_env=(TMPDIR="$work/tmp")

init_repo
git config --file "$work/whitespace.config" apply.whitespace error
trial_env+=(GIT_CONFIG_GLOBAL="$work/whitespace.config")
write_patch trailing-space 'a '
verdict --allow value "$work/"{trailing-space,b}.patch "${check[@]}" >/dev/null
report_case "a ,b" "$(field stdout)" "行末の空白を拒む設定があっても、差分をそのまま当てる"
trial_env=(TMPDIR="$work/tmp")

init_repo
git config --file "$work/remote.config" clone.defaultRemoteName elsewhere
trial_env+=(GIT_CONFIG_GLOBAL="$work/remote.config")
report_case "checked:0,checked:0 exit=0" "$(two_candidates "${check[@]}")" "clone のリモートの名前を変える設定があっても試せる"
trial_env=(TMPDIR="$work/tmp")

init_repo
two_candidates -- python3 -I -c 'import os; print(os.environ["PWD"] == os.getcwd())' >/dev/null
report_case "True,True" "$(field stdout)" "検査に渡る \`PWD\` は試作の木を指す"

before="$cases_reported"
while IFS='|' read -r name number; do
  report_case "checked:-$number,checked:-$number exit=1" \
    "$(two_candidates -- bash -c 'kill -s "$1" $$; exit 0' _ "$name")" "検査のプロセスは SIG$name で終わる"
done <<'CASES'
TERM|15
HUP|1
INT|2
CASES
report_cases_ran "検査のプロセスが信号を受ける表" "$before"

init_repo
printf leaked | two_candidates -- cat >/dev/null
report_case "0 , 0 " "$(jq -r '[.[] | "\(.returncode) \(.stdout)"] | join(", ")' "$work/out")" "標準入力を読む検査には、空の入力を渡す"

init_repo
started="$SECONDS"
got="$(two_candidates -- bash -c 'sleep 30 & echo $! >>"$1"' _ "$work/background")"
got+="$(waited_mark "$started")"
report_case "checked:0,checked:0 exit=0 stopped" "$got $(background_state "$work/background")" "検査が残した背景のプロセスを待たず、止める"

cat >"$work/trap-term.sh" <<'TRAP'
trap : TERM
echo $$ >>"$1"
touch ready
for _ in $(seq 30); do sleep 1; done
TRAP
got="$(two_candidates -- bash -c 'bash "$1" "$2" & until [ -e ready ]; do sleep 0.1; done' _ "$work/trap-term.sh" "$work/trapped")"
report_case "checked:0,checked:0 exit=0 stopped" "$got $(background_state "$work/trapped")" "SIGTERM で終わらない背景のプロセスも止める"

# --- 親を変えない ---

before="$cases_reported"
while IFS='|' read -r command label; do
  init_repo
  parent="$(git config --local --list; git for-each-ref; ls .git/hooks)"
  got="$(two_candidates -- bash -c "$command")"
  [ "$(git config --local --list; git for-each-ref; ls .git/hooks)" = "$parent" ] || got+=+親が変わった
  report_case "checked:0,checked:0 exit=0" "$got" "$label"
done <<'CASES'
git config core.hooksPath elsewhere|検査が設定を変えても、親の設定は変わらない
git branch made; git push -q origin HEAD:refs/heads/made; true|検査が参照を作って push しても、親の参照は変わらない
mkdir -p "$(git rev-parse --git-common-dir)/hooks"; echo x >"$(git rev-parse --git-common-dir)/hooks/made"|検査がフックを置いても、親のフックは変わらない
CASES
report_cases_ran "検査が親と別の状態を変える表" "$before"

# --- 比べずに止まる ---

# 止まり、標準出力が空で、理由に語があるかを書く。
#
# @param $1 理由に含むはずの語
# @param $@ 2 つ目からは `verdict` の引数
stop_verdict() {
  local word="$1" got
  shift
  got="$(verdict "$@")"
  [ "$got" = " exit=2" ] || { printf '%s' "$got"; return 0; }
  [ ! -s "$work/out" ] || { printf 'stop:標準出力が空でない'; return 0; }
  grep -qF -- "$word" "$work/err" && printf 'stop:ok' && return 0
  printf 'stop:理由が違う'
}

init_repo
report_case stop:ok "$(stop_verdict '2 つか 3 つ' --allow value "$work/a.patch" "${check[@]}")" "1 案なら止まる"
report_case stop:ok "$(stop_verdict '2 つか 3 つ' --allow value "$work/"{a,b,c,a}.patch "${check[@]}")" "4 案なら止まる"
report_case stop:ok "$(stop_verdict 'コマンドが無い' --allow value "$work/"{a,b}.patch)" "検査のコマンドが無ければ止まる"
report_case stop:ok "$(stop_verdict '--bad\udcff' $'--bad\xff' --allow value "$work/"{a,b}.patch "${check[@]}")" "知らないオプションは、UTF-8 でないバイトを含んでいても、理由を書いて止まる"
report_case stop:ok "$(stop_verdict 'missing.patch' --allow value "$work/"{a,missing}.patch "${check[@]}")" "差分のファイルが無ければ止まる"
trial_python=(python3 -I -X utf8=0)
trial_env+=(LC_ALL=C)
report_case stop:ok "$(stop_verdict '2 つか 3 つ' --allow value "$work/a.patch" "${check[@]}")" "標準エラーの文字コードが ASCII でも、理由を UTF-8 で書く"
trial_python=(python3 -I)
trial_env=(TMPDIR="$work/tmp")
report_case stop:ok "$(stop_verdict 'no-such-command' --allow value "$work/"{a,b}.patch -- no-such-command)" "検査のコマンドを起動できなければ止まる"
echo changed >value
report_case stop:ok "$(stop_verdict 'コミットしていない' --allow value "$work/"{a,b}.patch "${check[@]}")" "追跡済みのファイルに変更があれば止まる"
git checkout -q value
echo x >untracked
git config status.showUntrackedFiles no
report_case stop:ok "$(stop_verdict 'コミットしていない' --allow value "$work/"{a,b}.patch "${check[@]}")" "未追跡ファイルを隠す設定でも、未追跡ファイルがあれば止まる"

init_repo
echo 'value filter=broken' >.gitattributes
git add .gitattributes
git commit -qm attributes
git config --file "$work/filter.config" filter.broken.clean cat
git config --file "$work/filter.config" filter.broken.smudge false
git config --file "$work/filter.config" filter.broken.required true
trial_env+=(GIT_CONFIG_GLOBAL="$work/filter.config")
report_case stop:ok "$(stop_verdict 'smudge filter broken' --allow value "$work/"{a,b}.patch "${check[@]}")" "試作の木を作れなければ、案を退けずに、git の文を理由にして止まる"
trial_env=(TMPDIR="$work/tmp")

init_repo
report_case " exit=2+残った" "$(two_candidates -- bash -c 'd="${PWD%/*}"; mv "$d" "$d.moved"; touch "$d"')" "一時ディレクトリを消せなければ、結果を出さずに止まる"
rm -rf "$work/tmp"
mkdir "$work/tmp"

before="$cases_reported"
while IFS='|' read -r command label; do
  init_repo
  report_case stop:ok "$(stop_verdict '親の作業ツリー' --allow value "$work/"{a,b}.patch -- bash -c "$command" _ "$PWD")" "$label"
done <<'CASES'
echo x >"$1/value"|検査が親の作業ツリーを変えたら、結果を出さずに止まる
git -C "$1" commit -q --allow-empty -m made|検査が親の HEAD を進めたら、結果を出さずに止まる
git -C "$1" checkout -q -B made|検査が親のブランチを同じコミットのまま切り替えたら、結果を出さずに止まる
CASES
report_cases_ran "検査が親を変える表" "$before"

# --- 途中で止められたとき ---

before="$cases_reported"
while IFS='|' read -r name expected; do
  init_repo
  rm -rf "$work/interrupted" "$work/tmp"
  mkdir "$work/tmp"
  started="$SECONDS"
  env "${trial_env[@]}" "${trial_python[@]}" "$script" --allow value "$work/"{a,b}.patch -- \
    bash -c 'sleep 30 & echo $! >"$1"; wait' _ "$work/interrupted" >/dev/null 2>&1 &
  running=$!
  while kill -0 "$running" 2>/dev/null && [ ! -s "$work/interrupted" ]; do sleep 0.1; done
  kill -s "$name" "$running" 2>/dev/null
  wait "$running"
  status=$?
  left=空
  [ -z "$(ls -A "$work/tmp")" ] || left=残った
  left+="$(waited_mark "$started")"
  report_case "$expected stopped 空" "$status $(background_state "$work/interrupted") $left" \
    "検査の途中で SIG$name を受けたら、孫プロセスも一時ディレクトリも残さない"
done <<'CASES'
TERM|143
HUP|129
INT|130
CASES
report_cases_ran "途中で止める表" "$before"

# 検査として走り、後始末がファイルを消し始めたら、スクリプトを一時停止して SIGTERM を送る。送った時点で消し残りがあれば、
# 引数のファイルに `後始末の途中` と書く。
cat >"$work/terminate-in-cleanup.py" <<'CHECK'
import os
import signal
import sys

runner = os.getppid()
os.mkdir("../many")
many = os.open("../many", os.O_RDONLY)
for number in range(20000):
    os.close(os.open(str(number), os.O_CREAT | os.O_WRONLY, dir_fd=many))
filled = os.fstat(many).st_mtime_ns
ready, unready = os.pipe()
if os.fork():
    os.close(unready)
    os.read(ready, 1)
    sys.exit()
# 検査のプロセスグループに残ると、後始末の前に止められる。
os.setsid()
os.close(unready)
while os.fstat(many).st_mtime_ns == filled:
    os.kill(runner, 0)
os.kill(runner, signal.SIGSTOP)
os.kill(runner, signal.SIGTERM)
if os.listdir(many):
    with open(sys.argv[1], "w", encoding="utf-8") as report:
        report.write("後始末の途中")
os.kill(runner, signal.SIGCONT)
CHECK
init_repo
rm -rf "$work/tmp"
mkdir "$work/tmp"
got="$(two_candidates -- python3 -I "$work/terminate-in-cleanup.py" "$work/moment")"
report_case "後始末の途中 exit=143" "$(cat "$work/moment")$got" "後始末の途中で SIGTERM を受けても、一時ディレクトリを残さない"

exit "$cases_failed"

#!/usr/bin/env bash
#
# `verify-storybook.mjs` の判定表。偽の静的 Storybook を組み、ケースごとに CLI を node で走らせ、終了コード・使い方の出先・
# `report.json` が期待どおりかを 1 コマンドで確かめる。
#
# 使い方: bash plugins/harness-core/skills/verify-storybook/scripts/verify-storybook-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら振る舞いが変わっている。
#
# 期待は `verdict` が書く 1 語で、`key=value` を空白で並べる。`exit` と `usage` を先に並べ、`report.json` が無ければ `report=none` で
# 打ち切る。Chrome・`WebSocket` が無い、root で sandbox を外さない Chrome しか無い、で走らせられない行は `report_unrunnable` で
# 報告する(`CI` が空なら skip、空でなければ NG)。報告は `hooks/lib/case-table.sh` の `report_case` / `report_cases_ran` /
# `report_unrunnable` を使う。
set -uo pipefail

scripts_dir="$(cd "$(dirname "$0")" && pwd)"
script="$scripts_dir/verify-storybook.mjs"
skill_dir="$(cd "$scripts_dir/.." && pwd)"
# shellcheck source=../../../hooks/lib/case-table.sh
source "$scripts_dir/../../../hooks/lib/case-table.sh" || exit 1

if ! command -v node >/dev/null; then
  report_unrunnable 走る "node が無い" "Storybook の動作検証スクリプトの判定表"
  exit "$cases_failed"
fi

work="$(mktemp -d)" || exit 1
trap 'rm -rf -- "$work"' EXIT
work="$(cd "$work" && pwd -P)" || exit 1

# 前もって置くファイル(`--out` の `report.json` や撮影先の PNG)の中身。
marker="目印"

# 使い方の行の印。CLI の呼び方の行にだけ、スクリプト名と `--storybook-dir` が並ぶ。
usage_line='verify-storybook[.]mjs.*--storybook-dir'

# Chrome の無い PATH。node だけを置く。
node_only="$work/node-only"
mkdir "$node_only" && ln -s "$(command -v node)" "$node_only/node" || exit 1

# CDP を開かない偽の Chrome。`--version` には 0 で答え、起動されるとプロファイルの `DevToolsActivePort` に接続できない
# ポートを書いて待つ。
fake_chrome="$work/fake-chrome"
cat >"$fake_chrome" <<'SH' || exit 1
#!/bin/sh
[ "$1" != --version ] || exit 0
for argument; do
  case "$argument" in
    --user-data-dir=*) printf '1\n/devtools/browser/fake\n' >"${argument#--user-data-dir=}/DevToolsActivePort" ;;
  esac
done
exec sleep 60
SH
chmod +x "$fake_chrome" || exit 1

# 偽の静的 Storybook。どの story も同じ `iframe.html` を開き、`fixture.js` が URL の `id` で振る舞いを変える。
fixture="$work/storybook"
mkdir "$fixture" || exit 1
cat >"$fixture/index.json" <<'JSON' || exit 1
{
  "entries": {
    "fixture--primary": { "id": "fixture--primary", "title": "Fixture", "name": "Primary", "type": "story" },
    "fixture--alternate": { "id": "fixture--alternate", "title": "Fixture", "name": "Alternate", "type": "story" },
    "dup--one": { "id": "dup--one", "title": "Dup", "name": "Same", "type": "story" },
    "dup--two": { "id": "dup--two", "title": "Dup", "name": "Same", "type": "story" },
    "fixture--broken": { "id": "fixture--broken", "title": "Fixture", "name": "Broken", "type": "story" },
    "fixture--pending": { "id": "fixture--pending", "title": "Fixture", "name": "Pending", "type": "story" },
    "fixture--docs": { "id": "fixture--docs", "title": "Fixture", "name": "Docs", "type": "docs" }
  }
}
JSON
# `entries` を持たない(v3 の形の)`index.json` だけを置いた静的 Storybook。
v3_fixture="$work/storybook-v3"
mkdir "$v3_fixture" || exit 1
printf '%s\n' '{"v":3,"stories":{"fixture--alternate":{"id":"fixture--alternate","title":"Fixture","name":"Alternate"}}}' \
  >"$v3_fixture/index.json" || exit 1
cat >"$fixture/iframe.html" <<'HTML' || exit 1
<!doctype html>
<meta charset="utf-8">
<style>
  .buttons { position: relative; width: 150px; height: 40px; }
  .buttons button { position: absolute; inset: 1px; }
  .cover { display: none; }
  #hover:hover .cover, #second.covered .cover { display: block; }
  .clip { position: relative; width: 160px; height: 40px; overflow: hidden; }
  .clip span { position: absolute; height: 20px; }
  #partial { top: 30px; }
  #clipped { top: 60px; }
</style>
<body class="sb-show-main">
<main id="storybook-root">
  <fieldset disabled><input id="disabled"></fieldset>
  <input id="redirected"><input id="microtask-redirected"><input id="other" autofocus>
  <output id="typed"></output>
  <div id="hover" class="buttons"><button id="hover-target">Target</button><button id="hover-cover" class="cover">Cover</button></div>
  <div id="second" class="buttons"><button id="first-target">Target</button><button id="second-cover" class="cover">Cover</button></div>
  <output id="clicked"></output>
  <div class="clip"><span id="partial">partly visible</span><span id="clipped">fully clipped</span></div>
  <p id="title">操作前の題名</p>
  <button id="press-target">Press</button><output id="state"></output>
  <span class="twin">x</span><span class="twin">x</span>
</main>
<script src="fixture.js"></script>
HTML
cat >"$fixture/fixture.js" <<'JS' || exit 1
const storyId = new URLSearchParams(location.search).get("id");
const phase = storyId === "fixture--pending" ? "rendering" : "finished";
globalThis.__STORYBOOK_PREVIEW__ = { currentRender: { id: storyId, phase } };
const byId = (id) => document.getElementById(id);
byId("redirected").addEventListener("focus", () => byId("other").focus());
byId("microtask-redirected").addEventListener("focus", () => queueMicrotask(() => byId("other").focus()));
byId("other").addEventListener("input", () => { byId("typed").textContent = byId("other").value; });
byId("first-target").addEventListener("click", () => byId("second").classList.add("covered"));
function recordCover() { byId("clicked").textContent = "cover was pressed"; }
byId("hover-cover").addEventListener("pointerdown", recordCover);
byId("second-cover").addEventListener("pointerdown", recordCover);
byId("press-target").addEventListener("pointerdown", () => { byId("state").textContent = "pressed"; });
byId("press-target").addEventListener("pointerup", () => { byId("state").textContent = "released"; });
if (storyId === "fixture--broken") {
  document.body.className = "sb-show-errordisplay";
  const message = document.createElement("pre");
  message.id = "error-message";
  message.textContent = "描画に失敗しました";
  document.body.append(message);
}
JS

# ケースのディレクトリに、空のディレクトリ・操作ファイル・前もって置くファイルを用意する。
#
# @param $1 ケースのディレクトリ
# @param $2 操作ファイルの中身(`-` なら置かない)
# @param $3 `--out` の下に前もって置くファイルの名前(`-` なら置かない)
prepare_case() {
  local case_dir="$1" steps="$2" placed="$3"
  mkdir "$case_dir/empty" || exit 1
  [ "$steps" = - ] || printf '%s\n' "$steps" >"$case_dir/steps.json" || exit 1
  [ "$placed" != - ] || return 0
  { mkdir "$case_dir/out" && printf '%s\n' "$marker" >"$case_dir/out/$placed" && printf '%s' "$placed" >"$case_dir/placed"; } ||
    exit 1
}

# 表の引数の列を CLI の引数へ直し、配列 `cli_arguments` に入れる。`@F` は偽の Storybook、`@O` は `--out` の先、`@E` は空の
# ディレクトリ、`@M` は無いディレクトリ。操作ファイルを置いたケースは `--steps` を足す。
# `@V` は `entries` を持たない `index.json` の静的 Storybook。
#
# @param $1 ケースのディレクトリ
# @param $2 表の引数の列(空白区切り)
# @param $3 操作ファイルの中身(`-` なら `--steps` を足さない)
set_cli_arguments() {
  local case_dir="$1" token tokens
  read -ra tokens <<<"$2"
  cli_arguments=()
  for token in "${tokens[@]}"; do
    case "$token" in
      @F) cli_arguments+=("$fixture") ;;
      @O) cli_arguments+=("$case_dir/out") ;;
      @E) cli_arguments+=("$case_dir/empty") ;;
      @M) cli_arguments+=("$case_dir/missing") ;;
      @V) cli_arguments+=("$v3_fixture") ;;
      *) cli_arguments+=("$token") ;;
    esac
  done
  [ "$3" = - ] || cli_arguments+=(--steps "$case_dir/steps.json")
}

# 配列 `cli_arguments` を引数に CLI を走らせ、標準出力・標準エラー・終了コードをケースのディレクトリの `stdout` / `stderr` / `exit` に残す。
#
# @param $1 環境(`browser` はそのまま、`chrome-less` は node だけの PATH で `CHROME_BIN` を外す、`websocket-less` はそれに加えて
#           node の `WebSocket` を外す)
#           `fake-chrome` は CDP を開かない偽の Chrome を `CHROME_BIN` に渡す
# @param $2 ケースのディレクトリ(作業ディレクトリにする)
run_cli() {
  local environment="$1" case_dir="$2" launcher
  case "$environment" in
    browser) launcher=(node) ;;
    chrome-less) launcher=(env -u CHROME_BIN PATH="$node_only" node) ;;
    websocket-less) launcher=(env -u CHROME_BIN PATH="$node_only" node --no-experimental-websocket) ;;
    fake-chrome) launcher=(env CHROME_BIN="$fake_chrome" node) ;;
    *) launcher=(false) ;;
  esac
  (cd "$case_dir" && "${launcher[@]}" "$script" "${cli_arguments[@]}" >"$case_dir/stdout" 2>"$case_dir/stderr")
  printf '%s' "$?" >"$case_dir/exit"
}

# 使い方の行がどこに出たかを書く。
#
# @param $1 ケースのディレクトリ
# @returns `stdout` / `stderr` / `no`(標準出力に出ていれば標準エラーは見ない)
usage_place() {
  if grep -q -- "$usage_line" "$1/stdout"; then
    printf stdout
    return 0
  fi
  if grep -q -- "$usage_line" "$1/stderr"; then
    printf stderr
    return 0
  fi
  printf no
}

# `report.json` から 1 つのキーの値を書く。
#
# @param $1 キー(`report` / `kept` / `checks` / `shots` / `ids` / 報告の同名の値)
# @param $2 ケースのディレクトリ
# @returns `report` は `written`。`kept` は前もって置いたファイルの中身が変わっていなければ `yes`、変わっていれば `no`。
#          `checks` は `checks[].observed` の JSON の配列、`shots` は撮影したファイル名(拡張子無し)を `,` で並べたもの(0 件は
#          `none`)、`ids` は `,` で並べたもの。それ以外は報告の同名の値(文字列はそのまま、ほかは JSON の綴り。無ければ `null`)
report_value() {
  local key="$1" case_dir="$2" report="$2/out/report.json"
  case "$key" in
    report) printf written ;;
    kept)
      if [ "$(cat "$case_dir/out/$(cat "$case_dir/placed")")" = "$marker" ]; then printf yes; else printf no; fi
      ;;
    checks) jq -r '[.checks[]?.observed] | tojson' "$report" ;;
    shots)
      jq -r '[.screenshots[]?.path | sub(".*/"; "") | sub("[.][^.]*$"; "")] | if length == 0 then "none" else join(",") end' \
        "$report"
      ;;
    ids) jq -r '(.ids // []) | join(",")' "$report" ;;
    *) jq -r --arg key "$key" '.[$key] | if type == "string" then . else tojson end' "$report" ;;
  esac
}

# 直前に走らせた CLI の結果を、見るキーだけ並べた 1 語にして書く。
#
# @param $1 見るキーを空白で並べたもの
# @param $2 ケースのディレクトリ
# @returns `exit` と `usage` はいつも書く。それ以外のキーは、`report.json` が無ければ代わりに `report=none` を 1 つ書いて打ち切る
verdict() {
  local case_dir="$2" key words=()
  for key in $1; do
    case "$key" in
      exit) words+=("exit=$(cat "$case_dir/exit")") ;;
      usage) words+=("usage=$(usage_place "$case_dir")") ;;
      *)
        [ -e "$case_dir/out/report.json" ] || { words+=("report=none"); break; }
        words+=("$key=$(report_value "$key" "$case_dir")")
        ;;
    esac
  done
  printf '%s' "${words[*]}"
}

# 報告の `kind` から、そのケースを走らせられなかった理由を書く。
#
# @param $1 期待
# @param $2 環境(`run_cli` の $1)
# @param $3 ケースのディレクトリ
# @returns 期待に無い `kind` が `websocket-unavailable` なら `WebSocket の無い node`。`browser` の行で `chrome-not-found` なら
#          `Chrome が無い`、`browser-start` で uid が 0 かつ報告の `stderr` が sandbox の文言を含めば `root で sandbox を外さない Chrome`。
#          それ以外は何も書かない
unrunnable_reason() {
  local expected="$1" environment="$2" report="$3/out/report.json" kind sandbox_refused=false
  [ -e "$report" ] || return 0
  kind="$(jq -r '.kind // empty' "$report" 2>/dev/null)"
  [ -n "$kind" ] || return 0
  [[ "$expected" != *"kind=$kind"* ]] || return 0
  [ "$kind" != websocket-unavailable ] || { printf 'WebSocket の無い node'; return 0; }
  [ "$environment" = browser ] || return 0
  [ "$kind" != chrome-not-found ] || { printf 'Chrome が無い'; return 0; }
  jq -r '.stderr // ""' "$report" | grep -qF 'Running as root without --no-sandbox is not supported' && sandbox_refused=true
  local root_without_sandbox=false
  [ "$(id -u)" -eq 0 ] && [ "$sandbox_refused" = true ] && root_without_sandbox=true
  [ "$kind" != browser-start ] || [ "$root_without_sandbox" = false ] || printf 'root で sandbox を外さない Chrome'
}

# `failure-kinds.mjs` の `FailureKinds` の値のうち、SKILL.md の表の行(`` | `<kind>` | ``)に無いものを書く。
#
# @returns 無いものを `,` で並べたもの。すべてあれば `none`、どちらかのファイルを読めなければ `unreadable`
missing_kinds() {
  # shellcheck disable=SC2016
  node -e '
    const { readFileSync } = require("node:fs");
    const { pathToFileURL } = require("node:url");
    const [kindsPath, skillPath] = process.argv.slice(1);
    import(pathToFileURL(kindsPath).href).then(({ FailureKinds }) => {
      const skill = readFileSync(skillPath, "utf8");
      const missing = Object.values(FailureKinds).filter((kind) => !skill.includes("| `" + kind + "` |"));
      console.log(missing.length === 0 ? "none" : missing.join(","));
    }).catch(() => console.log("unreadable"));
  ' "$scripts_dir/failure-kinds.mjs" "$skill_dir/SKILL.md" 2>/dev/null || printf 'unreadable'
}

# 表の列: 期待|ケース名|見るキー|環境|操作ファイルの中身(`-` は無し)|`--out` に前もって置くファイル(`-` は無し)|引数
before=$cases_reported
while IFS='|' read -r expected label keys environment steps placed arguments; do
  [ -n "$arguments" ] || continue
  case_dir="$(mktemp -d "$work/case.XXXXXX")" || exit 1
  prepare_case "$case_dir" "$steps" "$placed"
  set_cli_arguments "$case_dir" "$arguments" "$steps"
  run_cli "$environment" "$case_dir"
  got="$(verdict "$keys" "$case_dir")"
  reason="$(unrunnable_reason "$expected" "$environment" "$case_dir")"
  if [ -n "$reason" ]; then
    report_unrunnable "$expected" "$reason" "$label"
    continue
  fi
  report_case "$expected" "$got" "$label"
done <<'CASES'
exit=0 usage=stdout report=none|`--help` だけを渡すと使い方を出して 0 で終わる|exit usage report|browser|-|-|--help
exit=1 usage=stderr report=none|`--story` と `--title` を両方渡すと使い方の誤りで 1 で終わり、報告を書かない|exit usage report|browser|-|-|--storybook-dir @F --story fixture--alternate --title Fixture --out @O
exit=1 usage=stderr report=none|`--title` だけでは story を選べず使い方の誤りになる|exit usage report|browser|-|-|--storybook-dir @F --title Fixture --out @O
exit=1 usage=stderr report=none|`--storybook-dir` を省くと使い方の誤りになる(スクリプトはビルドしない)|exit usage report|browser|-|-|--story fixture--alternate --out @O
exit=1 usage=stderr report=none|知らないフラグ(`--port 6006`)は使い方の誤りになる|exit usage report|browser|-|-|--storybook-dir @F --story fixture--alternate --port 6006 --out @O
exit=1 kind=invalid-input|操作ファイルが JSON の配列でなければ `invalid-input` で止まる|exit kind|browser|{"kind":"click","selector":"#a"}|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=invalid-input|未対応の `kind` の手順は `invalid-input` で止まる|exit kind|browser|[{"kind":"hover","selector":"#a"}]|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=invalid-input|撮影名が重なると `invalid-input` で止まる|exit kind|browser|[{"kind":"capture","name":"same","description":"1 枚目"},{"kind":"capture","name":"same","description":"2 枚目"}]|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=index-unreadable|`--storybook-dir` に `index.json` が無いと `index-unreadable` で止まる|exit kind|browser|-|-|--storybook-dir @E --story fixture--alternate --out @O
exit=1 kind=index-unreadable|`--storybook-dir` が無いディレクトリでも `index-unreadable` で止まる|exit kind|browser|-|-|--storybook-dir @M --story fixture--alternate --out @O
exit=1 kind=not-found|未知の ID は `not-found` で止まる|exit kind|browser|-|-|--storybook-dir @F --story fixture--missing --out @O
exit=1 kind=not-found|docs の ID を story として選ばない|exit kind|browser|-|-|--storybook-dir @F --story fixture--docs --out @O
exit=1 kind=ambiguous ids=dup--one,dup--two|title と name が重なる story は `ambiguous` で止まり、候補の ID を並べる|exit kind ids|browser|-|-|--storybook-dir @F --title Dup --name Same --out @O
exit=1 kind=chrome-not-found story=fixture--alternate|Chrome が見つからないと `chrome-not-found` で止まり、ID で選んだ story を報告に残す|exit kind story|chrome-less|-|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=chrome-not-found story=fixture--alternate|title と name で一意に選んだ story を報告に残す(index の先頭でない story)|exit kind story|chrome-less|-|-|--storybook-dir @F --title Fixture --name Alternate --out @O
exit=1 kind=websocket-unavailable story=fixture--alternate|node に `WebSocket` が無いと Chrome を探す前に `websocket-unavailable` で止まる|exit kind story|websocket-less|-|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kept=yes|`--out` に `report.json` が既にあれば上書きせず 1 で終わる|exit kept|chrome-less|-|report.json|--storybook-dir @F --story fixture--alternate --out @O
exit=0 status=passed shots=final|手順を渡さなければ最後の画面を `final.png` に撮って 0 で終わる|exit status shots|browser|-|-|--storybook-dir @F --story fixture--alternate --out @O
exit=0 status=passed checks=[true,"partly visible"]|一部が表示される要素の表示と文言は確かめられる|exit status checks|browser|[{"kind":"expect-visible","selector":"#partial","description":"一部が表示される要素"},{"kind":"expect-text","selector":"#partial","expected":"partly visible","description":"一部が表示される要素の文言"}]|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=step-failed step=2 observed=操作前の題名 shots=before|期待と違う文言で止まり、観測値と撮影済みの画像を残し、後の手順を走らせない|exit kind step observed shots|browser|[{"kind":"capture","name":"before","description":"操作前"},{"kind":"expect-text","selector":"#title","expected":"新しい題名","description":"題名"},{"kind":"capture","name":"after","description":"操作後"}]|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=step-failed step=2 observed=入力できません: #disabled (not-editable) shots=before|disabled の fieldset の中の入力欄に入力しない|exit kind step observed shots|browser|[{"kind":"capture","name":"before","description":"操作前"},{"kind":"fill","selector":"#disabled","value":"wrong input"},{"kind":"capture","name":"after","description":"操作後"}]|-|--storybook-dir @F --story fixture--alternate --out @O
exit=0 status=passed shots=held|押下中に撮影し、その後に解放できる(押下中と解放後の文言も確かめる)|exit status shots|browser|[{"kind":"pointer-down","selector":"#press-target"},{"kind":"expect-text","selector":"#state","expected":"pressed","description":"押下中"},{"kind":"capture","name":"held","description":"押下中の画面"},{"kind":"pointer-up"},{"kind":"expect-text","selector":"#state","expected":"released","description":"解放後"}]|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=step-failed step=2 observed=入力できません: #redirected (not-focused) shots=before|別の入力欄へフォーカスが移ったら入力しない|exit kind step observed shots|browser|[{"kind":"capture","name":"before","description":"操作前"},{"kind":"fill","selector":"#redirected","value":"wrong input"},{"kind":"capture","name":"after","description":"操作後"}]|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=step-failed step=2 observed=入力できません: #microtask-redirected (not-focused) shots=before|フォーカス後のマイクロタスクで別の入力欄に移ったら入力しない|exit kind step observed shots|browser|[{"kind":"capture","name":"before","description":"操作前"},{"kind":"fill","selector":"#microtask-redirected","value":"wrong input"},{"kind":"capture","name":"after","description":"操作後"}]|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=step-failed step=2 observed=要素を一意に操作できません: #hover-target (not-hittable) shots=before|hover で覆われた要素をクリックしない|exit kind step observed shots|browser|[{"kind":"capture","name":"before","description":"操作前"},{"kind":"click","selector":"#hover-target"},{"kind":"capture","name":"after","description":"操作後"}]|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=step-failed step=2 observed=要素を一意に操作できません: #hover-target (not-hittable) shots=before|hover で覆われた要素を押下しない|exit kind step observed shots|browser|[{"kind":"capture","name":"before","description":"操作前"},{"kind":"pointer-down","selector":"#hover-target"},{"kind":"capture","name":"after","description":"操作後"}]|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=step-failed step=2 observed=要素を一意に操作できません: #first-target (not-hittable) shots=before|最初のクリック後に覆われた要素を二度目に押下しない|exit kind step observed shots|browser|[{"kind":"capture","name":"before","description":"操作前"},{"kind":"double-click","selector":"#first-target"},{"kind":"capture","name":"after","description":"操作後"}]|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=step-failed step=2 observed=false shots=before|完全にクリップされた要素は表示済みではない|exit kind step observed shots|browser|[{"kind":"capture","name":"before","description":"操作前"},{"kind":"expect-visible","selector":"#clipped","description":"クリップされた要素"},{"kind":"capture","name":"after","description":"操作後"}]|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=step-failed step=2 observed=null shots=before|完全にクリップされた要素の文言は観測できない|exit kind step observed shots|browser|[{"kind":"capture","name":"before","description":"操作前"},{"kind":"expect-text","selector":"#clipped","expected":"fully clipped","description":"クリップされた要素の文言"},{"kind":"capture","name":"after","description":"操作後"}]|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=step-failed step=2 observed=.twin に 2 要素が一致しました shots=before|複数の要素に当たるセレクタは観測の失敗として止まる|exit kind step observed shots|browser|[{"kind":"capture","name":"before","description":"操作前"},{"kind":"expect-text","selector":".twin","expected":"x","description":"2 つある要素"},{"kind":"capture","name":"after","description":"操作後"}]|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=step-failed step=2 observed=押下していないポインターは解放できません shots=before|押していないポインターは解放できず、それまでに撮った画像を残す|exit kind step observed shots|browser|[{"kind":"capture","name":"before","description":"操作前"},{"kind":"pointer-up"},{"kind":"capture","name":"after","description":"操作後"}]|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=step-failed step=2 expected=PNG を保存できる kept=yes shots=before|撮影先に同じ名前の PNG があれば撮影の失敗として止まり、上書きしない|exit kind step expected kept shots|browser|[{"kind":"capture","name":"before","description":"操作前"},{"kind":"capture","name":"dup","description":"同じ名前の撮影"},{"kind":"capture","name":"after","description":"操作後"}]|dup.png|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=render-error story=fixture--broken shots=none|描画エラーを出した story は `render-error` で止まる|exit kind story shots|browser|-|-|--storybook-dir @F --story fixture--broken --out @O
exit=1 kind=render-timeout story=fixture--pending shots=none|描画が終わらない story は `render-timeout` で止まる(約 10 秒)|exit kind story shots|browser|-|-|--storybook-dir @F --story fixture--pending --out @O
exit=1 kind=invalid-input|操作ファイルが JSON の配列でなければ `invalid-input` で止まる(Chrome 無しで走らせる)|exit kind|chrome-less|{"kind":"click","selector":"#a"}|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=invalid-input|未対応の `kind` の手順は `invalid-input` で止まる(Chrome 無しで走らせる)|exit kind|chrome-less|[{"kind":"hover","selector":"#a"}]|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=invalid-input|撮影名が重なると `invalid-input` で止まる(Chrome 無しで走らせる)|exit kind|chrome-less|[{"kind":"capture","name":"same","description":"1 枚目"},{"kind":"capture","name":"same","description":"2 枚目"}]|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=index-unreadable|`--storybook-dir` に `index.json` が無いと `index-unreadable` で止まる(Chrome 無しで走らせる)|exit kind|chrome-less|-|-|--storybook-dir @E --story fixture--alternate --out @O
exit=1 kind=index-unreadable|`--storybook-dir` が無いディレクトリでも `index-unreadable` で止まる(Chrome 無しで走らせる)|exit kind|chrome-less|-|-|--storybook-dir @M --story fixture--alternate --out @O
exit=1 kind=not-found|未知の ID は `not-found` で止まる(Chrome 無しで走らせる)|exit kind|chrome-less|-|-|--storybook-dir @F --story fixture--missing --out @O
exit=1 kind=not-found|docs の ID を story として選ばない(Chrome 無しで走らせる)|exit kind|chrome-less|-|-|--storybook-dir @F --story fixture--docs --out @O
exit=1 kind=index-unreadable|`index.json` が `entries` を持たなければ(v3 の形)`index-unreadable` で止まる|exit kind|chrome-less|-|-|--storybook-dir @V --story fixture--alternate --out @O
exit=1 kind=runtime-error story=fixture--alternate|story を選んだ後の例外は `runtime-error` で止まり、選んだ story を報告に残す|exit kind story|fake-chrome|-|-|--storybook-dir @F --story fixture--alternate --out @O
CASES
report_cases_ran "Storybook の動作検証スクリプトの表" "$before"

report_case "missing=none" "missing=$(missing_kinds)" "SKILL.md「結果の読み方」の表は報告の \`kind\` をすべて並べる"

exit "$cases_failed"

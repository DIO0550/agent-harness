#!/usr/bin/env bash
#
# `verify-storybook.mjs` の判定表。1 つ目の表は偽の静的 Storybook を組み、ケースごとに CLI(2 行は CLI の部品を直に呼ぶ検査)を
# node で走らせ、終了コード・使い方の出先・`report.json` を見る。2 つ目の表は CLI を走らせず、偽の `report.json` と差し替えた
# uid で `unrunnable_reason` が書く理由を見る。表の外の 2 件は、期待が `browser-start` を名指す行を走らせられない行に
# しないことと、SKILL.md「結果の読み方」の表が報告の `kind` をすべて並べることを見る。どれも期待どおりかを 1 コマンドで
# 確かめる。
#
# 使い方: bash plugins/harness-core/skills/verify-storybook/scripts/verify-storybook-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら振る舞いが変わっている。
#
# 1 つ目の表の期待は `verdict` が書く 1 語で、`key=value` を空白で並べる。`exit` と `usage` を先に並べ、`report.json` が
# 無ければ `report=none` で打ち切る。Chrome・`WebSocket` が無い、root で sandbox を外さない Chrome しか無い、で走らせられない
# 行は `report_unrunnable` で報告する(`CI` が空なら skip、空でなければ NG)。報告は `hooks/lib/case-table.sh` の `report_case` /
# `report_cases_ran` / `report_unrunnable` を使う。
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

# 起動した Chrome とは別の接続先を返す偽の Chrome。起動されると loopback の空きポートで待ち受け、そのポートを
# `DevToolsActivePort` に書き、`/json/new` には別のポート(1)の `webSocketDebuggerUrl` を返す。
mismatched_chrome="$work/mismatched-chrome"
cat >"$mismatched_chrome" <<'SH' || exit 1
#!/bin/sh
[ "$1" != --version ] || exit 0
for argument; do
  case "$argument" in
    --user-data-dir=*) exec node "$(dirname "$0")/mismatched-cdp.cjs" "${argument#--user-data-dir=}" ;;
  esac
done
exit 1
SH
chmod +x "$mismatched_chrome" || exit 1
cat >"$work/mismatched-cdp.cjs" <<'JS' || exit 1
const { createServer } = require("node:http");
const { writeFileSync } = require("node:fs");
const { join } = require("node:path");
const server = createServer((request, response) => {
  response.writeHead(200, { "content-type": "application/json" });
  response.end(JSON.stringify({ webSocketDebuggerUrl: "ws://127.0.0.1:1/devtools/page/elsewhere" }));
});
server.listen(0, "127.0.0.1", () => {
  writeFileSync(join(process.argv[2], "DevToolsActivePort"), `${server.address().port}\n/devtools/browser/fake\n`);
});
JS

# 起動されると標準エラーに 1 行書いて 1 で終わる偽の Chrome を書く。書けなければ判定表を 1 で終える。
#
# @param $1 書く先のパス
# @param $2 `--version` に答える終了コード
# @param $3 標準エラーに書く 1 行(`'` と `\` を含まない)
place_failing_chrome() {
  cat >"$1" <<SH || exit 1
#!/bin/sh
[ "\$1" != --version ] || exit $2
echo '$3' >&2
exit 1
SH
  chmod +x "$1" || exit 1
}

# `CHROME_BIN` に渡す偽の Chrome。`--version` には 0 で答える。
start_failing_chrome="$work/start-failing-chrome"
place_failing_chrome "$start_failing_chrome" 0 '偽の Chrome は起動しません'

# 起動するとすぐ 1 で終わり、1 秒後にプロファイルの `DevToolsActivePort` へ接続できないポートを書く偽の Chrome。
# 終了を見て待ちを打ち切れば `browser-start`、打ち切らずに待てばポートを読んで先へ進む。
early_exit_chrome="$work/early-exit-chrome"
cat >"$early_exit_chrome" <<'SH' || exit 1
#!/bin/sh
[ "$1" != --version ] || exit 0
for argument; do
  case "$argument" in
    --user-data-dir=*) (sleep 1; printf '1\n/devtools/browser/fake\n' >"${argument#--user-data-dir=}/DevToolsActivePort") >/dev/null 2>&1 & ;;
  esac
done
exit 1
SH
chmod +x "$early_exit_chrome" || exit 1

# `CHROME_BIN` に渡す、`--version` を通らない偽の Chrome と、node と偽の `google-chrome` を置いた PATH 用のディレクトリ。
# どちらの Chrome も起動されると、自分がどちらかを標準エラーに書く。
version_failing_chrome="$work/version-failing-chrome"
place_failing_chrome "$version_failing_chrome" 1 'CHROME_BIN の Chrome を起動した'
chrome_on_path_dir="$work/chrome-on-path"
mkdir "$chrome_on_path_dir" && ln -s "$(command -v node)" "$chrome_on_path_dir/node" || exit 1
place_failing_chrome "$chrome_on_path_dir/google-chrome" 0 'PATH の Chrome を起動した'

# 環境変数 `FAKE_UID` の値を書くだけの `id` を置いたディレクトリ。PATH の先頭に置き、`unrunnable_reason` が見る uid を差し替える。
fake_id="$work/fake-id"
mkdir "$fake_id" || exit 1
cat >"$fake_id/id" <<'SH' || exit 1
#!/bin/sh
printf '%s\n' "${FAKE_UID:?}"
SH
chmod +x "$fake_id/id" || exit 1

# `withStaticFiles` を node から直に呼ぶ検査。作業ディレクトリに `served/root/inside.txt`・`outside.txt`・`served/root/link.txt`
# (`outside.txt` を指すシンボリックリンク)を置き、`served/root` を配信して、中のファイル・符号化した `..` で外へ出るパス・
# 外へ向くシンボリックリンクの HTTP の状態を `<--out>/report.json` の `inside` / `encoded` / `symlink` に書く。
# 1 つ目の引数は `verify-storybook.mjs` のパス(同じディレクトリの `with-static-files.mjs` を読む)。
static_files_probe="$work/static-files-probe.mjs"
cat >"$static_files_probe" <<'JS' || exit 1
import { mkdir, symlink, writeFile } from "node:fs/promises";
import { request } from "node:http";
import { dirname, join } from "node:path";
import { pathToFileURL } from "node:url";

const [script, , out] = process.argv.slice(2);
const { withStaticFiles } = await import(pathToFileURL(join(dirname(script), "with-static-files.mjs")).href);
const root = join(process.cwd(), "served", "root");
await mkdir(root, { recursive: true });
await writeFile(join(process.cwd(), "outside.txt"), "outside\n");
await writeFile(join(root, "inside.txt"), "inside\n");
await symlink(join(process.cwd(), "outside.txt"), join(root, "link.txt"));
const statusOf = (origin, path) => new Promise((resolve, reject) => {
  request(origin, { path }, (response) => {
    response.resume();
    resolve(response.statusCode);
  }).on("error", reject).end();
});
const statuses = await withStaticFiles(root, async (origin) => ({
  inside: await statusOf(origin, "/inside.txt"),
  encoded: await statusOf(origin, "/..%2F..%2Foutside.txt"),
  symlink: await statusOf(origin, "/link.txt"),
}));
await mkdir(out, { recursive: true });
await writeFile(join(out, "report.json"), `${JSON.stringify(statuses)}\n`);
JS

# `captureFrame` を node から直に呼ぶ検査。`Runtime.evaluate` の式を vm の中で走らせる偽の CDP を渡し、`requestAnimationFrame` の
# 呼び出しを 5 ms ごとに 1 フレームとして進め、撮影(`Page.captureScreenshot`)の前に進んだフレームの数を `<--out>/report.json` の
# `frames` に書く。1 つ目の引数は `verify-storybook.mjs` のパス(同じディレクトリの `capture-frame.mjs` を読む)。
frame_count_probe="$work/frame-count-probe.mjs"
cat >"$frame_count_probe" <<'JS' || exit 1
import { mkdir, writeFile } from "node:fs/promises";
import { dirname, join } from "node:path";
import { pathToFileURL } from "node:url";
import vm from "node:vm";

const [script, , out] = process.argv.slice(2);
const { captureFrame } = await import(pathToFileURL(join(dirname(script), "capture-frame.mjs")).href);
const callbacks = [];
let frames = 0;
let framesBeforeCapture = null;
const context = vm.createContext({ requestAnimationFrame: (callback) => { callbacks.push(callback); } });
const ticker = setInterval(() => {
  const due = callbacks.splice(0);
  if (due.length > 0) {
    frames += 1;
    due.forEach((callback) => callback());
  }
}, 5);
const cdp = {
  send: async (method, params) => {
    if (method === "Runtime.evaluate") {
      return { result: { value: await vm.runInContext(params.expression, context) } };
    }
    framesBeforeCapture ??= frames;
    return { data: "" };
  },
};
await mkdir(out, { recursive: true });
await captureFrame(cdp, join(out, "frame.png"));
clearInterval(ticker);
await writeFile(join(out, "report.json"), `${JSON.stringify({ frames: framesBeforeCapture })}\n`);
JS

# 偽の静的 Storybook。どの story も同じ `iframe.html` を開き、`fixture.js` が URL の `id` で振る舞いを変える。
fixture="$work/storybook"
mkdir "$fixture" || exit 1
cat >"$fixture/index.json" <<'JSON' || exit 1
{
  "entries": {
    "fixture--actions": { "id": "fixture--actions", "title": "Fixture", "name": "Actions", "type": "story" },
    "fixture--stale": { "id": "fixture--stale", "title": "Fixture", "name": "Stale", "type": "story" },
    "fixture--nopreview": { "id": "fixture--nopreview", "title": "Fixture", "name": "Nopreview", "type": "story" },
    "fixture--hidden-root": { "id": "fixture--hidden-root", "title": "Fixture", "name": "Hidden root", "type": "story" },
    "fixture--unprepared": { "id": "fixture--unprepared", "title": "Fixture", "name": "Unprepared", "type": "story" },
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
# `entries` が配列の `index.json` だけを置いた静的 Storybook。
array_fixture="$work/storybook-array"
mkdir "$array_fixture" || exit 1
printf '%s\n' '{"v":5,"entries":[{"id":"fixture--alternate","title":"Fixture","name":"Alternate","type":"story"}]}' \
  >"$array_fixture/index.json" || exit 1

# 読み取り専用の入力欄だけを置いた静的 Storybook。story は `readonly--input` の 1 つ。
readonly_fixture="$work/storybook-readonly"
mkdir "$readonly_fixture" || exit 1
printf '%s\n' '{"v":5,"entries":{"readonly--input":{"id":"readonly--input","title":"Readonly","name":"Input","type":"story"}}}' \
  >"$readonly_fixture/index.json" || exit 1
cat >"$readonly_fixture/iframe.html" <<'HTML' || exit 1
<!doctype html>
<meta charset="utf-8">
<body class="sb-show-main">
<main id="storybook-root"><input id="readonly" readonly value="読み取り専用"></main>
<script>globalThis.__STORYBOOK_PREVIEW__ = { currentRender: { id: "readonly--input", phase: "finished" } };</script>
HTML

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
if (storyId === "fixture--stale") {
  globalThis.__STORYBOOK_PREVIEW__.currentRender.id = "fixture--primary";
}
if (storyId === "fixture--nopreview") {
  document.body.className = "sb-show-nopreview";
}
if (storyId === "fixture--hidden-root") {
  byId("storybook-root").hidden = true;
}
if (storyId === "fixture--unprepared") {
  document.body.className = "sb-show-preparing-story";
}
if (storyId === "fixture--actions") {
  document.body.insertAdjacentHTML("beforeend", `
    <style>
      .action { position: absolute; left: 700px; }
      .action-result { position: absolute; left: 900px; }
    </style>
    <div id="drag-pad" class="action" style="top: 20px; width: 150px; height: 100px; background: #ddd"></div>
    <output id="moves" class="action-result" style="top: 20px"></output>
    <output id="value-length" class="action-result" style="top: 140px"></output>
    <button id="later-start" class="action" style="top: 180px">Later</button>
    <output id="later" class="action-result" style="top: 180px">not yet</output>
    <button id="transparent" class="action" style="top: 220px; opacity: 0">Transparent</button>
    <button id="invisible" class="action" style="top: 260px; visibility: hidden">Invisible</button>
    <button id="disabled-button" class="action" style="top: 300px" disabled>Disabled</button>
    <button id="aria-disabled-button" class="action" style="top: 340px" aria-disabled="true">Aria disabled</button>
    <button id="double" class="action" style="top: 380px">Double</button>
    <output id="double-result" class="action-result" style="top: 380px"></output>
    <input id="key-target" class="action" style="top: 420px">
    <output id="pressed-key" class="action-result" style="top: 420px; left: 1000px"></output>
    <button id="far" class="action" style="top: 1500px">Far</button>
    <output id="far-result" style="position: fixed; left: 1100px; top: 20px"></output>
  `);
  byId("other").addEventListener("input", () => { byId("value-length").textContent = `length ${byId("other").value.length}`; });
  byId("drag-pad").addEventListener("pointermove", (event) => { byId("moves").textContent = `buttons ${event.buttons}`; });
  byId("later-start").addEventListener("click", () => setTimeout(() => { byId("later").textContent = "later done"; }, 1000));
  byId("far").addEventListener("click", () => { byId("far-result").textContent = "far clicked"; });
  byId("double").addEventListener("dblclick", () => { byId("double-result").textContent = "double clicked"; });
  byId("key-target").addEventListener("keydown", (event) => { byId("pressed-key").textContent = event.key; });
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
# `@A` は `entries` が配列の `index.json` の静的 Storybook、`@R` は読み取り専用の入力欄だけを置いた静的 Storybook。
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
      @A) cli_arguments+=("$array_fixture") ;;
      @R) cli_arguments+=("$readonly_fixture") ;;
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
#           `cdp-mismatch` は起動した Chrome とは別の接続先を返す偽の Chrome を `CHROME_BIN` に渡す
#           `start-failing` は起動すると標準エラーに 1 行書いて終わる偽の Chrome を `CHROME_BIN` に渡す
#           `early-exit` は CDP のポートを書く前に終わる偽の Chrome を `CHROME_BIN` に渡す
#           `version-failing` は `--version` を通らない偽の Chrome を `CHROME_BIN` に、node と偽の `google-chrome` を置いた
#           PATH を渡す
#           `frame-count` は CLI の代わりに `captureFrame` を偽の CDP で直に呼ぶ検査を走らせる(引数は CLI のパスに続けて渡す)
#           `static-files` は CLI の代わりに `withStaticFiles` を直に呼ぶ検査を走らせる(引数は CLI のパスに続けて渡す)
# @param $2 ケースのディレクトリ(作業ディレクトリにする)
run_cli() {
  local environment="$1" case_dir="$2" launcher
  case "$environment" in
    browser) launcher=(node) ;;
    chrome-less) launcher=(env -u CHROME_BIN PATH="$node_only" node) ;;
    websocket-less) launcher=(env -u CHROME_BIN PATH="$node_only" node --no-experimental-websocket) ;;
    fake-chrome) launcher=(env CHROME_BIN="$fake_chrome" node) ;;
    cdp-mismatch) launcher=(env CHROME_BIN="$mismatched_chrome" node) ;;
    start-failing) launcher=(env CHROME_BIN="$start_failing_chrome" node) ;;
    early-exit) launcher=(env CHROME_BIN="$early_exit_chrome" node) ;;
    version-failing) launcher=(env CHROME_BIN="$version_failing_chrome" PATH="$chrome_on_path_dir" node) ;;
    frame-count) launcher=(env -u CHROME_BIN PATH="$node_only" node "$frame_count_probe") ;;
    static-files) launcher=(env -u CHROME_BIN PATH="$node_only" node "$static_files_probe") ;;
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
#          `size` は `final.png` の IHDR の幅と高さを `<幅>x<高さ>` にしたもの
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
    size)
      node -e 'const png = require("node:fs").readFileSync(process.argv[1]); console.log(png.readUInt32BE(16) + "x" + png.readUInt32BE(20))' \
        "$case_dir/out/final.png" 2>/dev/null || printf unreadable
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
exit=0 status=passed story=fixture--alternate|手順を走り切った報告にも選んだ story を残す|exit status story|browser|-|-|--storybook-dir @F --story fixture--alternate --out @O
exit=0 status=passed size=1280x720|撮影はビューポートを 1280x720 にした画面を写す|exit status size|browser|-|-|--storybook-dir @F --story fixture--alternate --out @O
exit=0 status=passed checks=["abc"]|`fill` は入力欄へ文字を実際に入れる|exit status checks|browser|[{"kind":"fill","selector":"#other","value":"abc"},{"kind":"expect-text","selector":"#typed","expected":"abc","description":"入力した文字"}]|-|--storybook-dir @F --story fixture--actions --out @O
exit=0 status=passed checks=["length 0"]|空の `value` の `fill` は入力欄の文字を消す|exit status checks|browser|[{"kind":"fill","selector":"#other","value":"abc"},{"kind":"fill","selector":"#other","value":""},{"kind":"expect-text","selector":"#value-length","expected":"length 0","description":"消した後の文字数"}]|-|--storybook-dir @F --story fixture--actions --out @O
exit=0 status=passed checks=["buttons 1"]|座標で押下したまま動かすと、押したボタンを持つ pointermove が届く|exit status checks|browser|[{"kind":"pointer-down","x":750,"y":60},{"kind":"pointer-move","dx":20,"dy":10},{"kind":"expect-text","selector":"#moves","expected":"buttons 1","description":"押下中の移動"},{"kind":"pointer-up"}]|-|--storybook-dir @F --story fixture--actions --out @O
exit=0 status=passed checks=["later done"]|`expect-text` は文言が後から変わるのを待つ|exit status checks|browser|[{"kind":"click","selector":"#later-start"},{"kind":"expect-text","selector":"#later","expected":"later done","description":"遅れて変わる文言"}]|-|--storybook-dir @F --story fixture--actions --out @O
exit=0 status=passed checks=["far clicked"]|ビューポートの外の要素はスクロールしてからクリックする|exit status checks|browser|[{"kind":"click","selector":"#far"},{"kind":"expect-text","selector":"#far-result","expected":"far clicked","description":"スクロールした先のクリック"}]|-|--storybook-dir @F --story fixture--actions --out @O
exit=0 status=passed checks=["double clicked"]|`double-click` は dblclick を起こす|exit status checks|browser|[{"kind":"double-click","selector":"#double"},{"kind":"expect-text","selector":"#double-result","expected":"double clicked","description":"ダブルクリック"}]|-|--storybook-dir @F --story fixture--actions --out @O
exit=0 status=passed checks=["Enter"]|`press` はフォーカスした要素へキーを送る|exit status checks|browser|[{"kind":"click","selector":"#key-target"},{"kind":"press","key":"Enter"},{"kind":"expect-text","selector":"#pressed-key","expected":"Enter","description":"押したキー"}]|-|--storybook-dir @F --story fixture--actions --out @O
exit=1 kind=step-failed step=2 observed=要素を一意に操作できません: #transparent (hidden) shots=before|`opacity: 0` の要素をクリックしない|exit kind step observed shots|browser|[{"kind":"capture","name":"before","description":"操作前"},{"kind":"click","selector":"#transparent"},{"kind":"capture","name":"after","description":"操作後"}]|-|--storybook-dir @F --story fixture--actions --out @O
exit=1 kind=step-failed step=2 observed=要素を一意に操作できません: #invisible (hidden) shots=before|`visibility: hidden` の要素をクリックしない|exit kind step observed shots|browser|[{"kind":"capture","name":"before","description":"操作前"},{"kind":"click","selector":"#invisible"},{"kind":"capture","name":"after","description":"操作後"}]|-|--storybook-dir @F --story fixture--actions --out @O
exit=1 kind=step-failed step=2 observed=要素を一意に操作できません: #disabled-button (disabled) shots=before|disabled のボタンをクリックしない|exit kind step observed shots|browser|[{"kind":"capture","name":"before","description":"操作前"},{"kind":"click","selector":"#disabled-button"},{"kind":"capture","name":"after","description":"操作後"}]|-|--storybook-dir @F --story fixture--actions --out @O
exit=1 kind=step-failed step=2 observed=要素を一意に操作できません: #aria-disabled-button (disabled) shots=before|`aria-disabled="true"` のボタンをクリックしない|exit kind step observed shots|browser|[{"kind":"capture","name":"before","description":"操作前"},{"kind":"click","selector":"#aria-disabled-button"},{"kind":"capture","name":"after","description":"操作後"}]|-|--storybook-dir @F --story fixture--actions --out @O
exit=1 kind=render-timeout story=fixture--stale shots=none|描画済みの story が選んだ story と違えば `render-timeout` で止まる(約 10 秒)|exit kind story shots|browser|-|-|--storybook-dir @F --story fixture--stale --out @O
exit=1 kind=render-timeout story=fixture--hidden-root shots=none|`#storybook-root` が隠れていれば `render-timeout` で止まる(約 10 秒)|exit kind story shots|browser|-|-|--storybook-dir @F --story fixture--hidden-root --out @O
exit=1 kind=render-timeout story=fixture--unprepared shots=none|body が `sb-show-main` でなければ `render-timeout` で止まる(約 10 秒)|exit kind story shots|browser|-|-|--storybook-dir @F --story fixture--unprepared --out @O
exit=1 kind=render-error story=fixture--nopreview shots=none|story が無い表示(`sb-show-nopreview`)は `render-error` で止まる|exit kind story shots|browser|-|-|--storybook-dir @F --story fixture--nopreview --out @O
exit=1 kind=browser-start story=fixture--alternate|起動した Chrome とは別のポートの接続先が返ったら `browser-start` で止まる|exit kind story|cdp-mismatch|-|-|--storybook-dir @F --story fixture--alternate --out @O
exit=0 inside=200 encoded=404 symlink=404|静的ファイルの配信は、符号化した `..` と外へ向くシンボリックリンクで root の外を返さない|exit inside encoded symlink|static-files|-|-|--out @O
exit=1 kind=invalid-input|撮影名にパスの区切りや `..` があれば `invalid-input` で止まる|exit kind|chrome-less|[{"kind":"capture","name":"../x","description":"外へ出る撮影名"}]|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=invalid-input|`fill` の `value` が文字列でなければ `invalid-input` で止まる|exit kind|chrome-less|[{"kind":"fill","selector":"#other","value":123}]|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=invalid-input|`press` に未対応のキーを渡すと `invalid-input` で止まる|exit kind|chrome-less|[{"kind":"press","key":"F13"}]|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=invalid-input|`expect-visible` に `description` が無ければ `invalid-input` で止まる|exit kind|chrome-less|[{"kind":"expect-visible","selector":"#title"}]|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=invalid-input|`expect-text` に `description` が無ければ `invalid-input` で止まる|exit kind|chrome-less|[{"kind":"expect-text","selector":"#title","expected":"操作前の題名"}]|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=invalid-input|`pointer-up` に `x` だけを渡すと `invalid-input` で止まる|exit kind|chrome-less|[{"kind":"pointer-down","x":10,"y":10},{"kind":"pointer-up","x":10}]|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=invalid-input|操作ファイルが JSON として読めなければ `invalid-input` の報告を書く|exit kind|chrome-less|[{|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=invalid-input|操作ファイルが無ければ `invalid-input` の報告を書く|exit kind|chrome-less|-|-|--storybook-dir @F --story fixture--alternate --steps @M --out @O
exit=1 usage=stderr report=none|`--story` と `--name` を両方渡すと使い方の誤りになる|exit usage report|chrome-less|-|-|--storybook-dir @F --story fixture--alternate --name Alternate --out @O
exit=1 usage=stderr report=none|同じフラグを 2 回渡すと使い方の誤りになる|exit usage report|chrome-less|-|-|--storybook-dir @F --story fixture--alternate --story fixture--primary --out @O
exit=1 usage=stderr report=none|フラグの値が `--` で始まると使い方の誤りになる|exit usage report|chrome-less|-|-|--storybook-dir @F --story --alternate --out @O
exit=1 usage=stderr report=none|`--help` を他の引数と一緒に渡すと使い方の誤りになる|exit usage report|chrome-less|-|-|--help --storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=index-unreadable|`index.json` の `entries` が配列なら `index-unreadable` で止まる|exit kind|chrome-less|-|-|--storybook-dir @A --story fixture--alternate --out @O
exit=1 kind=browser-start stderr=偽の Chrome は起動しません|Chrome が起動しなければ、その標準エラーを `browser-start` の報告に残す|exit kind stderr|start-failing|-|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=browser-start|Chrome が CDP のポートを開く前に終われば、待ちを打ち切って `browser-start` で止まる|exit kind|early-exit|-|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=browser-start stderr=PATH の Chrome を起動した|`CHROME_BIN` が `--version` を通らなければ PATH の Chrome を使う|exit kind stderr|version-failing|-|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=step-failed step=2 observed=入力できません: #readonly (not-editable) shots=before|読み取り専用の入力欄に入力しない|exit kind step observed shots|browser|[{"kind":"capture","name":"before","description":"操作前"},{"kind":"fill","selector":"#readonly","value":"wrong input"},{"kind":"capture","name":"after","description":"操作後"}]|-|--storybook-dir @R --story readonly--input --out @O
exit=1 kind=step-failed step=2 observed=ポインターを押したまま別のクリックはできません|ポインターを押したまま別の要素をクリックしない|exit kind step observed|browser|[{"kind":"pointer-down","selector":"#press-target"},{"kind":"click","selector":"#first-target"},{"kind":"pointer-up"}]|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 kind=step-failed step=2 observed=ポインターを押したまま別のクリックはできません|ポインターを押したまま double-click しない|exit kind step observed|browser|[{"kind":"pointer-down","selector":"#press-target"},{"kind":"double-click","selector":"#press-target"},{"kind":"pointer-up"}]|-|--storybook-dir @F --story fixture--alternate --out @O
exit=1 usage=stderr report=none|`--help` を最後に渡しても、他の引数と一緒なら使い方の誤りになる|exit usage report|chrome-less|-|-|--storybook-dir @F --story fixture--alternate --out @O --help
exit=0 frames=2|撮影は描画が 2 フレーム進むのを待ってから写す|exit frames|frame-count|-|-|--out @O
CASES
report_cases_ran "Storybook の動作検証スクリプトの表" "$before"

# `unrunnable_reason` の判定を、偽の `report.json`(`kind`・`stderr`)と `fake_id` で差し替えた uid で確かめる表。CLI は走らせない。
# 表の列: 期待する理由(`-` は無し)|ケース名|環境|uid|報告の kind|報告の stderr
before=$cases_reported
while IFS='|' read -r expected_reason label environment case_uid kind stderr; do
  [ -n "$stderr" ] || continue
  case_dir="$(mktemp -d "$work/reason.XXXXXX")" || exit 1
  mkdir "$case_dir/out" || exit 1
  jq -n --arg kind "$kind" --arg stderr "$stderr" '{status: "failed", kind: $kind, stderr: $stderr}' >"$case_dir/out/report.json" || exit 1
  got="$(FAKE_UID="$case_uid" PATH="$fake_id:$PATH" unrunnable_reason "exit=0 status=passed" "$environment" "$case_dir")"
  report_case "reason=$expected_reason" "reason=${got:--}" "$label"
done <<'CASES'
root で sandbox を外さない Chrome|root で sandbox の文言を出して起動しなかった `browser` の行は走らせられない行にする|browser|0|browser-start|Running as root without --no-sandbox is not supported
-|root でなければ、sandbox の文言を出して起動しなくても走らせられない行にしない|browser|1000|browser-start|Running as root without --no-sandbox is not supported
-|root でも、sandbox と関係ない理由で起動しなかった行は走らせられない行にしない|browser|0|browser-start|偽の Chrome は起動しません
-|root で sandbox の文言があっても、`browser-start` 以外の失敗は走らせられない行にしない|browser|0|runtime-error|Running as root without --no-sandbox is not supported
-|偽の Chrome を渡した行は、root で sandbox の文言を出して起動しなくても走らせられない行にしない|start-failing|0|browser-start|Running as root without --no-sandbox is not supported
CASES
report_cases_ran "走らせられない行の判定の表" "$before"

case_dir="$(mktemp -d "$work/reason.XXXXXX")" || exit 1
mkdir "$case_dir/out" || exit 1
jq -n '{status: "failed", kind: "browser-start", stderr: "Running as root without --no-sandbox is not supported"}' >"$case_dir/out/report.json" || exit 1
got="$(FAKE_UID=0 PATH="$fake_id:$PATH" unrunnable_reason "exit=1 kind=browser-start" browser "$case_dir")"
report_case "reason=-" "reason=${got:--}" "期待が \`browser-start\` を名指す行は、root で sandbox の文言を出して起動しなくても走らせられない行にしない"

report_case "missing=none" "missing=$(missing_kinds)" "SKILL.md「結果の読み方」の表は報告の \`kind\` をすべて並べる"

exit "$cases_failed"

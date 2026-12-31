#!/usr/bin/env bash
#
# 足したコード規約の違反の検査(`library/typescript/githooks/added-code-style-violations.sh`)の判定表。
#
# ケースごとに使い捨ての git リポジトリを組み直し、`start_repo` が置く base の commit の後に中身を commit して、`PRE_PUSH_BASE` に
# base の commit を渡して検査を呼ぶ。判定の綴りは `../../rust/cases/check-verdict.sh` の `check_verdict`、リポジトリの組み立ては
# `repo-fixtures.sh`。base の順・浅い clone・CI のマージコミット・引数の誤りは `added-lint-suppressions-cases.sh` が見る。
# 「数えない」「見ない」を確かめるケースは、同じ commit で足した別のファイル `control.ts` の違反を対照に置き、期待をその 1 行だけの
# deny にする(見ない形まで拾う実装と、何も拾わない実装の両方で落とす)。
#
# 構文解析器の `typescript` は `npm root -g` のものを `NODE_PATH` で検査へ渡す。渡さないケースで走らせる人の `~/.node_modules` の
# typescript を読まないよう、`HOME` は空のディレクトリにする。`CI` はケースごとに渡し、書いていなければ空にする。
# node か typescript が無い環境では、表を走らせず `report_unrunnable` で報告して終わる。
# TypeScript 7.1 系の行だけは、`npm root -g` の別名 `typescript7`(7.1.2)も読み、無ければその行だけを同じく報告する。2 つの版は 1 つのコマンドで
# 入れる: npm install -g --ignore-scripts typescript@6.0.3 typescript7@npm:typescript@7.1.2
#
# 使い方: bash plugins/harness-core/library/typescript/cases/added-code-style-violations-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら検査の判定が変わっている。
# bash -c へ渡す本文の `$1` などは、その先のシェルで展開させる(SC2016)。`repo-fixtures.sh` の関数の省ける引数は、この表では渡さない(SC2119)。
# shellcheck disable=SC2016,SC2119
set -uo pipefail

cases_dir="$(cd "$(dirname "$0")" && pwd)"
source "$cases_dir/../../../hooks/lib/case-table.sh" || exit 1
source "$cases_dir/../../rust/cases/check-verdict.sh" || exit 1
script="$cases_dir/../githooks/added-code-style-violations.sh"

if ! command -v node >/dev/null 2>&1; then
  report_unrunnable 走る "node が無い" "added-code-style-violations-cases.sh の表全体"
  exit "$cases_failed"
fi
global_modules="$(npm root -g 2>/dev/null)"
if [ -z "$global_modules" ] || [ ! -d "$global_modules/typescript" ]; then
  report_unrunnable 走る "typescript が無い" "added-code-style-violations-cases.sh の表全体(npm install -g typescript で入る)"
  exit "$cases_failed"
fi
unset NODE_PATH

work="$(mktemp -d)" || exit 1
trap 'rm -rf -- "${work:?}"' EXIT

source "$cases_dir/repo-fixtures.sh" || exit 1
mkdir "$work/home" "$work/node-farms" || exit 1
export HOME="$work/home"

title='足したコード規約の違反（規範は rules/naming/naming.md・rules/coding/coding.md・rules/testing/testing.md）'
opt_out='生成したコード・取り込んだコードは、.gitattributes で linguist-generated か linguist-vendored を付けると見ません'
heading='^足したコード規約の違反|^生成したコード・取り込んだコードは、'
violating_if=$'if (a && b) {}\n'
# シンボリックリンクの先の名前。リンクの中身(先の名前の綴り)をファイルの内容と読む実装でも落ちるよう、綴りを違反の if にする。
violating_name='if (a && b) {}'
if_message='if (a && b) — 条件を名前の付いた変数へ入れる'
control_violation='[combined-if-condition] control.ts:1: if (c && d) — 条件を名前の付いた変数へ入れる'

# `violating_if` を先頭に置いたファイルの違反の行を書く。
#
# @param $1 根からのパス
# @param $2 行(既定は 1)
if_violation() {
  printf '[combined-if-condition] %s:%s: %s' "$1" "${2:-1}" "$if_message"
}

# 対照の違反を持つ `control.ts` を置く。
put_control() {
  put control.ts $'if (c && d) {}\n'
}

# 作業ツリーをすべて commit し、それを比べる base にする。
commit_as_base() {
  commit_all before && base_commit="$(git -C "$repo" rev-parse HEAD)"
}

# リポジトリの中に、`typescript` という名前のモジュールを置く(commit しない)。
#
# @param $1 `index.js` の中身
place_fake_typescript() {
  put node_modules/typescript/index.js "$1"
}

# 検査をリポジトリの中のディレクトリをカレントにして引数なしで走らせ、判定を書く。`NODE_PATH` は `global_modules`、`CI` は空。
#
# @param $1 期待(deny なら違反の行、unavailable なら標準エラーに当たる式。1 行 1 件)
# @param $2 カレントにするディレクトリ(リポジトリからの相対パス。`.` なら根)
# @param $@ 残りは検査へ渡す環境変数の `名前=値`(上の 2 つも差し替えられる)
verdict_at() {
  local expected="$1" directory="$repo/$2"
  shift 2
  check_verdict "$heading" "$expected" env "NODE_PATH=$global_modules" CI= "$@" \
    bash -c 'cd "$1" && bash "$2"' _ "$directory" "$script"
}

# 検査を根で、base の commit を `PRE_PUSH_BASE` に渡して走らせ、判定を書く。
#
# @param $1 期待(`verdict_at` と同じ)
# @param $@ 残りは検査へ渡す環境変数の `名前=値`
verdict_from_base() {
  local expected="$1"
  shift
  verdict_at "$expected" . "PRE_PUSH_BASE=$base_commit" "$@"
}

# 検査を `verdict_from_base` と同じ条件で走らせ、標準出力をそのまま書いて同じ終了コードで終わる。
raw_output() {
  (cd "$repo" && env "NODE_PATH=$global_modules" CI= "PRE_PUSH_BASE=$base_commit" bash "$script" 2>/dev/null)
}

# 標準入力の行を ` / ` で繋いで書く。
joined_lines() {
  awk 'NR > 1 { printf " / " } { printf "%s", $0 }'
}

cases_before=$cases_reported

# 落とす形

start_repo || exit 1
put a.ts "$violating_if" && commit_all add || exit 1
first_output="$(raw_output)"
first_status=$?
report_case "exit=1 出力=$title / $(if_violation a.ts) / $opt_out" \
  "exit=$first_status 出力=$(printf '%s' "$first_output" | joined_lines)" \
  'A1 新しい .ts に && で組んだ条件の if を置くと、見出し・違反の行・見ないようにする方法の 1 行を出して exit 1'

all_rules_violations="$(cat <<'LINES'
[combined-if-condition] a.ts:1: if (a && b) — 条件を名前の付いた変数へ入れる
[combined-ternary] a.ts:2: b ? 2 : 3 — 三項演算子の中に三項演算子を置かない
[else-if-chain] a.ts:3: if (a) … else if — else if を連ねない
[nesting-depth] a.ts:4: while (a) — ブロックのネストは 3 段まで
[parameter-count] wide.js:1: wide(p, q, r, s) — 引数は 3 つまで
[one-function-per-file] wide.js:2: other — 1 ファイルの関数は 1 つで、関数名 = ファイル名にする
[test-nesting] c.test.ts:2: describe('inner') — グルーピングの中にグルーピングを置かない
LINES
)"
start_repo || exit 1
put a.ts "$violating_if"$'const v = a ? 1 : b ? 2 : 3;\nif (a) {} else if (b) {}\nfor (;;) { for (;;) { for (;;) { while (a) {} } } }\n' &&
  put wide.js $'function wide(p, q, r, s) {}\nfunction other() {}\n' &&
  put c.test.ts $'describe(\'outer\', () => {\n  describe(\'inner\', () => {});\n});\n' && commit_all add || exit 1
report_case deny "$(verdict_from_base "$all_rules_violations")" \
  'A2 7 つの規則の違反を .ts・.js・.test.ts に 1 つずつ足すと、7 つの規則名をすべて出す'

start_repo || exit 1
put a.ts "$violating_if"$'const v = 1;\n' && commit_as_base || exit 1
put a.ts "$violating_if"$'const v = 2;\n' && put_control && commit_all add || exit 1
report_case deny "$(verdict_from_base "$control_violation")" \
  'A3 既存の違反を残して別の行だけを変えても数えない(対照だけ)'

start_repo || exit 1
put a.ts "$violating_if" && commit_as_base || exit 1
put a.ts "$violating_if$violating_if" && commit_all add || exit 1
report_case deny "$(verdict_from_base "$(if_violation a.ts 2)")" \
  'A4 既存の違反と同じ綴りをもう 1 つ後ろに足すと、後ろの 1 件だけを出す'

start_repo || exit 1
put old.ts "$violating_if"$'const v = 1;\n' && commit_as_base || exit 1
git -C "$repo" mv old.ts new.ts && put_control && commit_all add || exit 1
report_case deny "$(verdict_from_base "$control_violation")" \
  'A5 名前を変えただけのファイルの、ファイル名に依らない既存の違反は数えない(対照だけ)'

start_repo || exit 1
put first.ts $'function first() {}\n' && commit_as_base || exit 1
git -C "$repo" mv first.ts second.ts && commit_all rename || exit 1
report_case deny \
  "$(verdict_from_base '[one-function-per-file] second.ts:1: first — 1 ファイルの関数は 1 つで、関数名 = ファイル名にする')" \
  'A6 名前を変えて関数名がファイル名と違うようになると、新しいパスで落とす'

start_repo || exit 1
put a.ts $'const v = 1;\n' && commit_as_base || exit 1
put_control && commit_all add || exit 1
put a.ts "$violating_if" && put untracked.ts "$violating_if" || exit 1
report_case deny "$(verdict_from_base "$control_violation")" \
  'A7 commit していない作業ツリーの違反は見ない(commit した対照だけ)'

start_repo || exit 1
put "$violating_name" "$violating_if" && ln -s "$violating_name" "$repo/link.ts" && put_control && commit_all add || exit 1
report_case deny "$(verdict_from_base "$control_violation")" \
  'A8 違反を持つファイルへのシンボリックリンク link.ts は見ない(対照だけ)'

start_repo || exit 1
put .gitattributes $'gen/** linguist-generated\nmarked.ts linguist-generated=true\n' && put gen/a.ts "$violating_if" &&
  put marked.ts "$violating_if" && put_control && commit_all add || exit 1
report_case deny "$(verdict_from_base "$control_violation")" \
  'A9 .gitattributes で linguist-generated・linguist-generated=true を付けたファイルは見ない(対照だけ)'

start_repo || exit 1
put '日本 語/あ い.ts' "$violating_if" && commit_all add || exit 1
report_case deny "$(verdict_from_base "$(if_violation '日本 語/あ い.ts')")" \
  'A10 空白と日本語を含むパスの違反を、そのままの綴りで出す'

start_repo || exit 1
mkdir -p "$repo/harness/githooks" && cp -R "$cases_dir/../githooks" "$repo/harness/githooks/typescript" && put_control &&
  commit_all add || exit 1
report_case deny "$(verdict_from_base "$control_violation")" \
  'A11 検査自身のファイル(.cjs を含む)を足しても違反にならない(対照だけ)'

# base と構文解析器の探し方

start_repo || exit 1
put a.ts "$violating_if" && commit_all on-origin || exit 1
push_to_origin && set_origin_head || exit 1
put_control && commit_all add || exit 1
report_case deny "$(verdict_at "$control_violation" .)" \
  'A12 PRE_PUSH_BASE が無ければ origin/HEAD と比べ、そこに在った違反は出さない(対照だけ)'

start_repo || exit 1
put a.ts "$violating_if" && commit_all add || exit 1
report_case 'pass(出力あり)' "$(verdict_at '' .)" \
  'A13 origin も PRE_PUSH_BASE も無ければ、違反を足していても「飛ばします」を出して exit 0'

start_repo || exit 1
put a.ts "$violating_if" && commit_all add && place_fake_typescript 'module.exports = {};' || exit 1
report_case deny "$(verdict_from_base "$(if_violation a.ts)")" \
  'A14 リポジトリにコンパイラ API の無い typescript(7 系の形)があっても、NODE_PATH の typescript で調べて落とす'

start_repo || exit 1
put packages/app/src/a.ts "$violating_if" && commit_all add && mkdir -p "$repo/packages/app/node_modules" &&
  ln -s "$global_modules/typescript" "$repo/packages/app/node_modules/typescript" || exit 1
report_case deny "$(verdict_from_base "$(if_violation packages/app/src/a.ts)" NODE_PATH=)" \
  'A15 変わったファイルのパッケージの node_modules にだけある typescript で調べて落とす'

start_repo || exit 1
put a.ts "$violating_if" && commit_all add || exit 1
report_case 'pass(出力あり)' "$(verdict_from_base '' NODE_PATH=)" \
  'A16 構文解析器が無く CI が空なら、違反を足していても「飛ばします」を出して exit 0'

report_case unavailable "$(verdict_from_base '^added-code-style-violations: .*typescript が無い' NODE_PATH= CI=1)" \
  'A17 構文解析器が無く CI が空でなければ、理由を出して exit 2'

report_case unavailable \
  "$(verdict_from_base '^added-code-style-violations: .*node が無い' "PATH=$(path_without node "$work/node-farms")" CI=1)" \
  'A18 node が無く CI が空でなければ、理由を出して exit 2'

printf -v many_terms '"x" + %.0s' {1..20000}
start_repo || exit 1
put huge.ts "const s = $many_terms"$'"x";\n' && commit_all add || exit 1
report_case unavailable \
  "$(verdict_from_base $'^added-code-style-violations: .*huge\\.ts.*調べられません\nlinguist-generated\nlinguist-vendored')" \
  'A19 検出器が落ちるファイル("x" を + で 20,000 個繋いだ式)があれば、CI が空でも exit 2 で、理由にそのパスと見ないようにする方法を出す'

start_repo || exit 1
put README.md $'# changed\n' && commit_all docs || exit 1
report_case pass "$(verdict_from_base '' NODE_PATH= CI=1)" \
  'A20 TS / JS が変わっていなければ、構文解析器が無く CI が空でなくても何も出さずに exit 0'

# 差分と内容の読み方

printf -v padding '%1200000s' ''
start_repo || exit 1
put a.ts "const v = 1; // $padding"$'\n' && commit_as_base || exit 1
put a.ts "const v = 2; // $padding"$'\n' && put z.ts "$violating_if" && commit_all add || exit 1
report_case deny "$(verdict_from_base "$(if_violation z.ts)")" \
  'A21 新旧の内容がどちらも 1MB を超えるファイルの後ろに並ぶ、最後のファイルの違反を出す'

# 字数で切った位置が b.ts の内容の後ろまでずれるだけの、バイト数との差を持たせる。
printf -v japanese 'あ%.0s' {1..200}
start_repo || exit 1
put a.ts "const greeting = \"$japanese\";"$'\n' && put b.ts $'const v = 1;\n\n'"$violating_if" && commit_all add || exit 1
report_case deny "$(verdict_from_base "$(if_violation b.ts 3)")" \
  'A22 日本語を含む内容のファイルの後ろに並ぶファイルの違反を、正しい行で出す'

start_repo || exit 1
put_control && git -C "$repo" add -A && git -C "$repo" update-index --add --cacheinfo "160000,$base_commit,a.ts" &&
  git -C "$repo" commit -q -m add || exit 1
report_case deny "$(verdict_from_base "$control_violation")" \
  'A23 .ts の名前のサブモジュールを足しても、落ちずに見ない(対照だけ)'

start_repo || exit 1
ln -s "$violating_name" "$repo/link.ts" && commit_as_base || exit 1
rm -f "$repo/link.ts" && put link.ts "$violating_if" && commit_all add || exit 1
report_case deny "$(verdict_from_base "$(if_violation link.ts)")" \
  'A24 シンボリックリンクが通常のファイルに変わったら、中の違反を足したものとして出す'

start_repo || exit 1
put a.ts "$violating_if" && chmod 755 "$repo/a.ts" && commit_all add || exit 1
report_case deny "$(verdict_from_base "$(if_violation a.ts)")" \
  'A25 実行できる mode(100755)のファイルの違反を出す'

start_repo || exit 1
git -C "$repo" config diff.renames false || exit 1
put old.ts "$violating_if"$'const v = 1;\n' && commit_as_base || exit 1
git -C "$repo" mv old.ts new.ts && put_control && commit_all add || exit 1
report_case deny "$(verdict_from_base "$control_violation")" \
  'A26 リポジトリの設定が diff.renames=false でも、名前を変えただけのファイルの既存の違反は数えない(対照だけ)'

start_repo || exit 1
put a.ts "$violating_if" && put src/README.md $'# src\n' && commit_all add || exit 1
report_case deny "$(verdict_at "$(if_violation a.ts)" src "PRE_PUSH_BASE=$base_commit")" \
  'A27 サブディレクトリから呼んでも、根の側の違反を根からのパスで出す'

# 出す順。check_verdict は違反の行を整列してから比べるので、出した順はここで直に見る。

ordered_violations="$(cat <<'LINES'
[combined-if-condition] Z.ts:1: if (a && b) — 条件を名前の付いた変数へ入れる
[combined-ternary] a.ts:2: b ? 2 : 3 — 三項演算子の中に三項演算子を置かない
[combined-if-condition] a.ts:10: if (a && b) — 条件を名前の付いた変数へ入れる
[combined-if-condition] あ.ts:1: if (a && b) — 条件を名前の付いた変数へ入れる
LINES
)"
start_repo || exit 1
printf 'あ.ts\na.ts\nZ.ts\n' >"$work/order" && git -C "$repo" config diff.orderFile "$work/order" || exit 1
put Z.ts "$violating_if" && put あ.ts "$violating_if" &&
  put a.ts $'const a = 1;\nconst v = a ? 1 : b ? 2 : 3;\n\n\n\n\n\n\n\n'"$violating_if" && commit_all add || exit 1
report_case "$(joined_lines <<<"$ordered_violations")" "$(raw_output | grep -vE "$heading" | joined_lines)" \
  'A28 リポジトリの設定 diff.orderFile が差分の順を変えても、パスのバイト順、同じファイルの中は行の順に出す'

# 生成したコード・取り込んだコードの印

start_repo || exit 1
put .gitattributes $'a.ts linguist-generated=false\nb.ts -linguist-generated\n' && put a.ts "$violating_if" &&
  put b.ts "$violating_if" && commit_all add || exit 1
report_case deny "$(verdict_from_base "$(if_violation a.ts)"$'\n'"$(if_violation b.ts)")" \
  'A29 linguist-generated=false と -linguist-generated のファイルの違反は出す(A9 の対)'

start_repo || exit 1
put .gitattributes $'vendor/** linguist-vendored\n' && put vendor/a.ts "$violating_if" && put_control && commit_all add || exit 1
report_case deny "$(verdict_from_base "$control_violation")" \
  'A30 .gitattributes で linguist-vendored を付けたファイルは見ない(対照だけ)'

start_repo || exit 1
put a.ts "$violating_if" && commit_all add && place_fake_typescript 'throw new Error("broken parser");' || exit 1
report_case unavailable "$(verdict_from_base '^added-code-style-violations: .' NODE_PATH=)" \
  'A31 構文解析器の読み込みで例外が出れば、CI が空でも理由を出して exit 2(違反なし・構文解析器が無いと読まない)'

# 版の違う構文解析器

typescript7_label='A32 リポジトリに TypeScript 7.1.2 だけがあり NODE_PATH が空でも、違反を出して exit 1'
if [ -f "$global_modules/typescript7/package.json" ]; then
  start_repo || exit 1
  put a.ts "$violating_if" && commit_all add && mkdir "$repo/node_modules" &&
    ln -s "$global_modules/typescript7" "$repo/node_modules/typescript" || exit 1
  report_case deny "$(verdict_from_base "$(if_violation a.ts)" NODE_PATH= CI=1)" "$typescript7_label"
else
  report_unrunnable 走る "typescript7 が無い" "$typescript7_label"
fi

# 4.4 未満の形。static ブロックの判定と節の種類を外す。
without_static_block="const { isClassStaticBlockDeclaration, ...api } = require('$global_modules/typescript');
const { ClassStaticBlockDeclaration, ...SyntaxKind } = api.SyntaxKind;
module.exports = { ...api, SyntaxKind };"
start_repo || exit 1
put a.ts "$violating_if" && commit_all add && place_fake_typescript "$without_static_block" || exit 1
report_case deny "$(verdict_from_base "$(if_violation a.ts)" NODE_PATH= CI=1)" \
  'A33 class の static ブロックを知らない版(4.4 未満の形)の typescript でも、if を持つファイルを調べて違反を出す'

start_repo || exit 1
put a.ts "$violating_if" && commit_all add && mkdir "$repo/tools" &&
  ln -s "$global_modules/typescript" "$repo/tools/typescript" || exit 1
report_case deny "$(verdict_from_base "$(if_violation a.ts)" NODE_PATH=tools CI=1)" \
  'A34 NODE_PATH が根からの相対パスでも、その先の typescript で調べて違反を出して exit 1'

start_repo || exit 1
put src/a.ts "$violating_if" && commit_all add || exit 1
tree="$(git -C "$repo" rev-parse HEAD:src)" && rm -f "$repo/.git/objects/${tree:0:2}/${tree:2}" || exit 1
report_case unavailable "$(verdict_from_base '^added-code-style-violations: git diff が失敗')" \
  'A35 差分を読めない(tree の object が欠けた)リポジトリでは、違反なしと読まずに理由を出して exit 2'

start_repo || exit 1
put a.ts "$violating_if" && commit_all add || exit 1
blob="$(git -C "$repo" rev-parse HEAD:a.ts)" && rm -f "$repo/.git/objects/${blob:0:2}/${blob:2}" || exit 1
report_case unavailable "$(verdict_from_base '^added-code-style-violations: .*中身を読めません')" \
  'A36 中身の object が欠けたファイルがあれば、違反なしと読まずに理由を出して exit 2'

start_repo || exit 1
other_extension_violations=""
for extension in mts cts tsx mjs cjs jsx; do
  put "a.$extension" "$violating_if" || exit 1
  other_extension_violations+="${other_extension_violations:+$'\n'}$(if_violation "a.$extension")"
done
commit_all add || exit 1
report_case deny "$(verdict_from_base "$other_extension_violations")" \
  'A37 .mts・.cts・.tsx・.mjs・.cjs・.jsx のファイルの違反を、6 件すべて出す'

report_cases_ran added-code-style-violations "$cases_before"

exit "$cases_failed"

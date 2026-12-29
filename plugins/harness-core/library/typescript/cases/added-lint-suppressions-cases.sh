#!/usr/bin/env bash
#
# 足した lint の抑制の検査(`library/typescript/githooks/added-lint-suppressions.sh`)の判定表。
#
# ケースごとに使い捨ての git リポジトリ(`$work/repo`)を組み直す。多くのケースは、`start_repo` が置く base の commit
# (`README.md` だけ)の後に中身を書いて commit し、`PRE_PUSH_BASE` に base の commit を渡して検査を呼ぶ。origin が要るケースは、
# `git init --bare -b <名前>` で作ったローカルのリポジトリへ push して作る。判定の綴りは `../../rust/cases/check-verdict.sh` の
# `check_verdict`。
# 「拾わない」「見ない」を確かめるケースは、同じ commit で別のファイル `b.ts` に足した対照の抑制を 1 件置き、期待をその 1 行だけの
# deny にする(見ない形まで拾う実装と、何も拾わない実装の両方で落とす)。
#
# 使い方: bash plugins/harness-core/library/typescript/cases/added-lint-suppressions-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら検査の判定が変わっている。
# bash -c へ渡す本文の `$1` などは、その先のシェルで展開させる。
# shellcheck disable=SC2016
set -uo pipefail

cases_dir="$(cd "$(dirname "$0")" && pwd)"
source "$cases_dir/../../../hooks/lib/case-table.sh" || exit 1
source "$cases_dir/../../rust/cases/check-verdict.sh" || exit 1
script="$cases_dir/../githooks/added-lint-suppressions.sh"

# 走らせる人の global / system の設定(commit の署名・既定のブランチ名など)で一時リポジトリの組み方が変わらないようにする。
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=cases GIT_AUTHOR_EMAIL=cases@example.invalid
export GIT_COMMITTER_NAME=cases GIT_COMMITTER_EMAIL=cases@example.invalid
# 走らせる人の環境に base が残っていると、渡さないケースの経路が変わる。
unset PRE_PUSH_BASE

work="$(mktemp -d)" || exit 1
trap 'rm -rf -- "${work:?}"' EXIT

repo="$work/repo"
origin="$work/origin.git"
heading='^足した lint の抑制'
console_suppression='// eslint-disable-next-line no-console'
control_violation="b.ts:1: $console_suppression"

# 前のケースのリポジトリと origin を消し、`README.md` だけを持つ base の commit を 1 つ置いたリポジトリを作る。
# base の commit は `base_commit` に入れる。
#
# @param $1 ブランチ名(既定は main)
start_repo() {
  rm -rf "${repo:?}" "${origin:?}" || return 1
  git init -q -b "${1:-main}" "$repo" || return 1
  printf '# fixture\n' >"$repo/README.md" || return 1
  commit_all base || return 1
  base_commit="$(git -C "$repo" rev-parse HEAD)"
}

# リポジトリの中にファイルを書く(親のディレクトリも作る)。
#
# @param $1 リポジトリからの相対パス
# @param $2 中身
put() {
  mkdir -p "$(dirname "$repo/$1")" || return 1
  printf '%s' "$2" >"$repo/$1"
}

# 作業ツリーをすべて追跡に入れて commit する。
#
# @param $1 commit のメッセージ
commit_all() {
  git -C "$repo" add -A && git -C "$repo" commit -q -m "$1"
}

# 対照の抑制を持つ `b.ts` を置く。
put_control() {
  put b.ts "$console_suppression"$'\nconsole.log(1);\n'
}

# 検査をリポジトリの中のディレクトリをカレントにして引数なしで走らせ、判定を書く。
#
# @param $1 期待(deny なら違反の行、unavailable なら標準エラーに当たる式。1 行 1 件)
# @param $2 カレントにするディレクトリ(リポジトリからの相対パス。`.` なら根)
# @param $@ 残りは検査へ渡す環境変数の `名前=値`
verdict_at() {
  local expected="$1" directory="$repo/$2"
  shift 2
  check_verdict "$heading" "$expected" env "$@" bash -c 'cd "$1" && bash "$2"' _ "$directory" "$script"
}

# 検査を根で、base の commit を `PRE_PUSH_BASE` に渡して走らせ、判定を書く。
#
# @param $1 期待する違反の行(1 行 1 件)
verdict_from_base() {
  verdict_at "$1" . "PRE_PUSH_BASE=$base_commit"
}

# ローカルの bare リポジトリを origin にして、今のブランチを push する。
#
# @param $1 origin の既定のブランチ名(既定は main)
push_to_origin() {
  local branch="${1:-main}"
  git init -q --bare -b "$branch" "$origin" || return 1
  git -C "$repo" remote add origin "$origin" || return 1
  git -C "$repo" push -q origin "$branch" 2>/dev/null
}

# `refs/remotes/origin/HEAD` を origin の main の追跡ブランチへ向ける。
set_origin_head() {
  git -C "$repo" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
}

cases_before=$cases_reported

# 検査できない形・飛ばす形

start_repo || exit 1
put a.ts "$console_suppression"$'\n' && commit_all add || exit 1
report_case unavailable "$(check_verdict "$heading" '^added-lint-suppressions: .*引数' \
  env "PRE_PUSH_BASE=$base_commit" bash -c 'cd "$1" && bash "$2" extra' _ "$repo" "$script")" \
  'E1 引数を渡すと検査せず exit 2 で理由を出す'

mkdir -p "$work/outside" || exit 1
report_case unavailable "$(check_verdict "$heading" '作業ツリー' \
  env "GIT_CEILING_DIRECTORIES=$work" bash -c 'cd "$1" && bash "$2"' _ "$work/outside" "$script")" \
  'E2 git の作業ツリーの外では exit 2'

start_repo || exit 1
put a.ts "$console_suppression"$'\n' && commit_all add || exit 1
report_case unavailable "$(verdict_at 'PRE_PUSH_BASE' . PRE_PUSH_BASE=no-such-commit)" \
  'B1 PRE_PUSH_BASE が commit として引けなければ exit 2'

start_repo || exit 1
put a.ts "$console_suppression"$'\n' && commit_all add || exit 1
report_case 'pass(出力あり)' "$(verdict_at '' .)" \
  'B2 origin が無く PRE_PUSH_BASE も無ければ、抑制を足していても「飛ばします」を出して exit 0'

start_repo || exit 1
push_to_origin || exit 1
git -C "$repo" update-ref -d refs/remotes/origin/main || exit 1
put a.ts "$console_suppression"$'\n' && commit_all add || exit 1
report_case 'pass(出力あり)' "$(verdict_at '' .)" \
  'B3 origin の既定のブランチの追跡ブランチが無ければ飛ばす'

rm -rf "${repo:?}" "${origin:?}" || exit 1
git init -q -b main "$repo" || exit 1
put a.ts "$console_suppression"$'\n' && git -C "$repo" add -A || exit 1
report_case 'pass(出力あり)' "$(verdict_at '' .)" \
  'B4 HEAD に commit が無ければ飛ばす（init の直後に pre-push を走らせる形）'

start_repo || exit 1
put a.ts "$console_suppression"$'\n' && commit_all on-origin || exit 1
push_to_origin && set_origin_head || exit 1
git -C "$repo" checkout -q --orphan fresh || exit 1
report_case 'pass(出力あり)' "$(verdict_at '' .)" \
  'origin/HEAD があっても HEAD に commit が無ければ飛ばす（共通の祖先が無いと読まない）'

# 落とす形

start_repo || exit 1
put a.ts "$console_suppression"$'\nconsole.log(1);\n' && commit_all add || exit 1
report_case deny "$(verdict_from_base "a.ts:1: $console_suppression")" \
  'D1 PRE_PUSH_BASE からの差分で足した .ts の // eslint-disable-next-line no-console を落とし、a.ts:1: … を出す'

start_repo || exit 1
put a.tsx $'const v = (\n  <div>\n    {/* eslint-disable-line */}\n  </div>\n);\n' && commit_all add || exit 1
report_case deny "$(verdict_from_base 'a.tsx:3: {/* eslint-disable-line */}')" \
  'D2 .tsx の JSX のコメント {/* eslint-disable-line */} を落とす'

start_repo || exit 1
put a.mts "$console_suppression"$'\nconsole.log(1);\n' && commit_all add || exit 1
report_case deny "$(verdict_from_base "a.mts:1: $console_suppression")" 'D3 .mts の抑制も落とす'

start_repo || exit 1
put a.cts "$console_suppression"$'\nconsole.log(1);\n' && commit_all add || exit 1
report_case deny "$(verdict_from_base "a.cts:1: $console_suppression")" 'D4 .cts の抑制も落とす'

start_repo || exit 1
put a.jsx "$console_suppression"$'\nconsole.log(1);\n' && commit_all add || exit 1
report_case deny "$(verdict_from_base "a.jsx:1: $console_suppression")" 'D5 .jsx の抑制も落とす'

start_repo || exit 1
put a.ts "$console_suppression"$'\n' && chmod 755 "$repo/a.ts" && commit_all add || exit 1
report_case deny "$(verdict_from_base "a.ts:1: $console_suppression")" \
  '実行できる mode（100755）の .ts の抑制も落とす'

start_repo || exit 1
put a.ts $'// biome-ignore lint/style/noVar: 理由\nvar a = 1;\n' && commit_all add || exit 1
report_case deny "$(verdict_from_base 'a.ts:1: // biome-ignore lint/style/noVar: 理由')" \
  'D6 // biome-ignore lint/style/noVar: 理由 を落とす'

start_repo || exit 1
put a.ts $'// biome-ignore-all lint: 理由\nconst a = 1;\n' && commit_all add || exit 1
report_case deny "$(verdict_from_base 'a.ts:1: // biome-ignore-all lint: 理由')" 'D7 // biome-ignore-all を落とす'

start_repo || exit 1
put a.ts $'// biome-ignore-start lint: 理由\nconst a = 1;\n' && commit_all add || exit 1
report_case deny "$(verdict_from_base 'a.ts:1: // biome-ignore-start lint: 理由')" 'D8 // biome-ignore-start を落とす'

start_repo || exit 1
put a.ts $'debugger; // oxlint-disable-line no-debugger\n' && commit_all add || exit 1
report_case deny "$(verdict_from_base 'a.ts:1: debugger; // oxlint-disable-line no-debugger')" \
  'D9 debugger; // oxlint-disable-line no-debugger を落とす'

start_repo || exit 1
put a.ts $'/* eslint-disable */\nconst a = 1;\n' && commit_all add || exit 1
report_case deny "$(verdict_from_base 'a.ts:1: /* eslint-disable */')" 'D10 ファイル全体の /* eslint-disable */ を落とす'

start_repo || exit 1
put a.ts $'function f() {\n}\n' && commit_all before || exit 1
base_commit="$(git -C "$repo" rev-parse HEAD)"
put a.ts $'function f() {\n  // eslint-disable-line\n}\n' && commit_all add || exit 1
report_case deny "$(verdict_from_base 'a.ts:2: // eslint-disable-line')" \
  'D11 字下げした抑制は、行の中身の前後の空白を落として出す'

start_repo || exit 1
put a.ts $'// eslint-disable-line x\n' && commit_all before || exit 1
base_commit="$(git -C "$repo" rev-parse HEAD)"
put a.ts $'// eslint-disable-line x\343\200\200\n' && put_control && commit_all add || exit 1
report_case deny "$(verdict_from_base "$control_violation")" \
  'N13 既存の抑制の行末に U+3000 を足しただけの書き換えは数えない（層 3 と同じく key の前後から落とす。対照だけ）'

ws_chars=($'\t' $'\v' $'\f' $'\034' $'\035' $'\036' $'\037' ' ' $'\302\205' $'\302\240' $'\341\232\200' \
  $'\342\200\200' $'\342\200\201' $'\342\200\202' $'\342\200\203' $'\342\200\204' $'\342\200\205' $'\342\200\206' \
  $'\342\200\207' $'\342\200\210' $'\342\200\211' $'\342\200\212' $'\342\200\250' $'\342\200\251' $'\342\200\257' \
  $'\342\201\237' $'\343\200\200')
start_repo || exit 1
ws_before="" ws_after=""
for ws_index in "${!ws_chars[@]}"; do
  ws_before+="// eslint-disable-line r$ws_index"$'\n'
  ws_after+="// eslint-disable-line r$ws_index${ws_chars[$ws_index]}"$'\n'
done
put a.ts "$ws_before" && commit_all before || exit 1
base_commit="$(git -C "$repo" rev-parse HEAD)"
put a.ts "$ws_after" && put_control && commit_all add || exit 1
report_case deny "$(verdict_from_base "$control_violation")" \
  '既存の抑制の行末に str.strip() が落とす 27 字のどれを足しただけの書き換えも数えない（対照だけ）'

start_repo || exit 1
put a.ts "$console_suppression"$'\nconsole.log(1);\n// oxlint-disable-next-line no-debugger\ndebugger;\n' && commit_all add || exit 1
report_case deny "$(verdict_from_base "a.ts:1: $console_suppression"$'\na.ts:3: // oxlint-disable-next-line no-debugger')" \
  'D12 新しいファイルの抑制は全部足したものとして出す（2 件）'

two_suppressions='foo(); /* eslint-disable-line no-console */ /* oxlint-disable-line no-debugger */'
start_repo || exit 1
put a.ts "$two_suppressions"$'\n' && commit_all add || exit 1
report_case deny "$(verdict_from_base "a.ts:1: $two_suppressions"$'\n'"a.ts:1: $two_suppressions")" \
  'D13 1 行に抑制が 2 つあれば 2 件出す'

start_repo || exit 1
put a.ts "$console_suppression"$'\nconsole.log(1);\n' && commit_all before || exit 1
base_commit="$(git -C "$repo" rev-parse HEAD)"
put a.ts "$console_suppression"$'\nconsole.log(1);\n'"$console_suppression"$'\nconsole.log(2);\n' && commit_all add || exit 1
report_case deny "$(verdict_from_base "a.ts:3: $console_suppression")" \
  'D14 既存の抑制と同じ綴りをもう 1 つ後ろに足すと、後ろの 1 件だけを出す'

start_repo || exit 1
put a.ts "$console_suppression"$'\nconsole.log(1);\n' && commit_all before || exit 1
base_commit="$(git -C "$repo" rev-parse HEAD)"
put a.ts $'// eslint-disable-next-line no-alert\nconsole.log(1);\n' && commit_all add || exit 1
report_case deny "$(verdict_from_base 'a.ts:1: // eslint-disable-next-line no-alert')" \
  'D15 既存の抑制の規則を変える（no-console → no-alert）と落とす'

start_repo || exit 1
put a.ts "$console_suppression"$' -- 理由 a\nconsole.log(1);\n' && commit_all before || exit 1
base_commit="$(git -C "$repo" rev-parse HEAD)"
put a.ts "$console_suppression"$' -- 理由 b\nconsole.log(1);\n' && commit_all add || exit 1
report_case deny "$(verdict_from_base "a.ts:1: $console_suppression -- 理由 b")" \
  'D16 既存の抑制の理由（-- 以降）だけを書き換えても落とす（止めすぎる形。層 3 と同じ）'

start_repo || exit 1
put a.ts "$console_suppression"$'\nconsole.log(1);\n' && commit_all first || exit 1
put_control && commit_all second || exit 1
report_case deny "$(verdict_from_base "a.ts:1: $console_suppression"$'\n'"$control_violation")" \
  'D17 2 つの commit に分けて足した抑制を、base との分岐からまとめて出す（最後の commit だけを見ない）'

# 拾わない形・見ない形

start_repo || exit 1
put a.ts $'const a = 1;\n// biome-ignore-end\n' && put_control && commit_all add || exit 1
report_case deny "$(verdict_from_base "$control_violation")" \
  'N1 // biome-ignore-end は拾わない（同じ commit で別のファイルに足した対照の 1 件だけを出す）'

start_repo || exit 1
put a.ts $'/* eslint-enable */\n// oxlint-enable\n' && put_control && commit_all add || exit 1
report_case deny "$(verdict_from_base "$control_violation")" 'N2 /* eslint-enable */・// oxlint-enable は拾わない（対照だけ）'

start_repo || exit 1
put a.ts $'// @ts-ignore\n// @ts-expect-error\n// @ts-nocheck\n' && put_control && commit_all add || exit 1
report_case deny "$(verdict_from_base "$control_violation")" \
  'N3 @ts-ignore / @ts-expect-error / @ts-nocheck は見ない（対照だけ）'

start_repo || exit 1
for script_name in a.js a.mjs a.cjs; do
  put "$script_name" "$console_suppression"$'\nconsole.log(1);\n' || exit 1
done
put_control && commit_all add || exit 1
report_case deny "$(verdict_from_base "$control_violation")" 'N4 .js / .mjs / .cjs の抑制は見ない（対照だけ）'

start_repo || exit 1
put a.ts $'foo(); // eslint-disable-line no-console\n' && commit_all before || exit 1
base_commit="$(git -C "$repo" rev-parse HEAD)"
put a.ts $'bar(); // eslint-disable-line no-console\n' && put_control && commit_all add || exit 1
report_case deny "$(verdict_from_base "$control_violation")" \
  'N5 既存の抑制と同じ行のコードだけを書き換えても数えない（対照だけ）'

moved_body="$console_suppression"$'\nconsole.log(1);\nconst a = 1;\nconst b = 2;\nconst c = 3;\n'
start_repo || exit 1
put old.ts "$moved_body" && commit_all before || exit 1
base_commit="$(git -C "$repo" rev-parse HEAD)"
git -C "$repo" mv old.ts new.ts && put_control && commit_all add || exit 1
report_case deny "$(verdict_from_base "$control_violation")" \
  'N6 git mv で名前を変えたファイルの既存の抑制は数えない（対照だけ）'

start_repo || exit 1
put a.js "$moved_body" && commit_all before || exit 1
base_commit="$(git -C "$repo" rev-parse HEAD)"
git -C "$repo" mv a.js a.ts && put_control && commit_all add || exit 1
report_case deny "$(verdict_from_base "$control_violation")" \
  'N7 .js から .ts へ名前を変えたファイルの既存の抑制は数えない（対照だけ）'

start_repo || exit 1
put a.js "$moved_body" && commit_all before || exit 1
base_commit="$(git -C "$repo" rev-parse HEAD)"
git -C "$repo" mv a.js a.ts && printf '%s\n' '// eslint-disable-line added' >>"$repo/a.ts" && commit_all add || exit 1
report_case deny "$(verdict_from_base 'a.ts:6: // eslint-disable-line added')" \
  '.js から .ts へ名前を変えたうえで足した抑制は、新しいパスで足した分だけ出す'

start_repo || exit 1
git -C "$repo" config diff.renames false || exit 1
put old.ts "$moved_body" && commit_all before || exit 1
base_commit="$(git -C "$repo" rev-parse HEAD)"
git -C "$repo" mv old.ts new.ts && put_control && commit_all add || exit 1
report_case deny "$(verdict_from_base "$control_violation")" \
  'リポジトリの設定が diff.renames=false でも、git mv で名前を変えたファイルの既存の抑制は数えない（対照だけ）'

start_repo || exit 1
put a.ts "$console_suppression"$'\nconsole.log(1);\n' && commit_all before || exit 1
fork_point="$(git -C "$repo" rev-parse HEAD)"
put a.ts $'console.log(1);\n' && commit_all removed-on-base || exit 1
git -C "$repo" checkout -q -b feature "$fork_point" || exit 1
put_control && commit_all add || exit 1
report_case deny "$(verdict_at "$control_violation" . PRE_PUSH_BASE=main)" \
  'N8 分岐の後に base 側で消した抑制を、こちらの追加と読まない（三点の差分。対照だけ）'

start_repo || exit 1
# gone.ts は対照の b.ts と行を共有しない中身にする(共有すると、消した gone.ts から b.ts への名前の変更と見なされる)。
put a.ts "$console_suppression"$'\nconsole.log(1);\n' && put gone.ts $'/* eslint-disable */\nconst gone = 1;\nconst more = 2;\n' &&
  commit_all before || exit 1
base_commit="$(git -C "$repo" rev-parse HEAD)"
put a.ts $'console.log(1);\n' && rm -f "$repo/gone.ts" && put_control && commit_all add || exit 1
report_case deny "$(verdict_from_base "$control_violation")" 'N9 消した抑制・消したファイルは数えない（対照だけ）'

start_repo || exit 1
put a.ts $'const a = 1;\n' && commit_all before || exit 1
base_commit="$(git -C "$repo" rev-parse HEAD)"
put_control && commit_all add || exit 1
put a.ts "$console_suppression"$'\nconst a = 1;\n' && put c.ts "$console_suppression"$'\n' || exit 1
report_case deny "$(verdict_from_base "$control_violation")" \
  'N10 commit していない作業ツリーの抑制は見ない（commit した対照だけ）'

start_repo || exit 1
put target.txt "$console_suppression"$'\n' && ln -s target.txt "$repo/link.ts" && put_control && commit_all add || exit 1
report_case deny "$(verdict_from_base "$control_violation")" \
  'N11 抑制を持つファイルへのシンボリックリンク link.ts は見ない（対照だけ）'

start_repo || exit 1
put_control && git -C "$repo" add -A && git -C "$repo" update-index --add --cacheinfo "160000,$base_commit,dep.ts" &&
  git -C "$repo" commit -q -m add || exit 1
report_case deny "$(verdict_from_base "$control_violation")" \
  '名前が .ts のサブモジュール（gitlink）は読まない（対照だけ）'

start_repo || exit 1
put target.txt $'x\n' && ln -s target.txt "$repo/link.ts" && commit_all before || exit 1
base_commit="$(git -C "$repo" rev-parse HEAD)"
rm -f "$repo/link.ts" && put link.ts "$console_suppression"$'\n' && commit_all add || exit 1
report_case deny "$(verdict_from_base "link.ts:1: $console_suppression")" \
  'シンボリックリンクを通常のファイルに変えて足した抑制を落とす（種類が変わったファイル）'

start_repo || exit 1
git -C "$repo" config color.ui always && git -C "$repo" config color.diff always || exit 1
put a.ts "$console_suppression"$'\nconsole.log(1);\n' && commit_all add || exit 1
report_case deny "$(verdict_from_base "a.ts:1: $console_suppression")" \
  'N12 リポジトリの設定が color.ui=always でも足した抑制を拾う'

# base の決め方

start_repo || exit 1
put a.ts "$console_suppression"$'\nconsole.log(1);\n' && commit_all on-origin || exit 1
push_to_origin && set_origin_head || exit 1
put_control && commit_all add || exit 1
report_case deny "$(verdict_at "$control_violation" . PRE_PUSH_BASE=)" \
  'B12 PRE_PUSH_BASE が空文字なら無いとみなし、origin/HEAD と比べる（origin/HEAD に在った抑制は出さず、足した方だけ）'

start_repo || exit 1
put a.ts "$console_suppression"$'\nconsole.log(1);\n' && commit_all add || exit 1
push_to_origin && set_origin_head || exit 1
report_case deny "$(verdict_from_base "a.ts:1: $console_suppression")" \
  'B5 PRE_PUSH_BASE を origin/HEAD より先に使う（origin/HEAD は抑制を足した後の commit を指し、そちらと比べると何も出ない組）'

start_repo || exit 1
put a.ts "$console_suppression"$'\nconsole.log(1);\n' && commit_all on-origin || exit 1
push_to_origin && set_origin_head || exit 1
put_control && commit_all add || exit 1
report_case deny "$(verdict_at "$control_violation" .)" \
  'B6 PRE_PUSH_BASE が無ければ origin/HEAD と比べ、そこに在った抑制は出さない'

start_repo || exit 1
put a.ts "$console_suppression"$'\nconsole.log(1);\n' && commit_all on-origin || exit 1
push_to_origin && set_origin_head || exit 1
git -C "$repo" remote set-url origin "$work/no-such-origin.git" || exit 1
put_control && commit_all add || exit 1
report_case deny "$(verdict_at "$control_violation" .)" \
  'origin/HEAD があれば origin へ繋がずに比べる（origin に届かなくても、そこに在った抑制は出さず足した方だけ）'

start_repo trunk || exit 1
put a.ts "$console_suppression"$'\nconsole.log(1);\n' && commit_all on-origin || exit 1
push_to_origin trunk || exit 1
git -C "$repo" checkout -q -b feature || exit 1
put_control && commit_all add || exit 1
report_case deny "$(verdict_at "$control_violation" .)" \
  'B7 origin/HEAD が無ければ、origin の既定のブランチ（trunk。main / master を当て推量する実装で落ちる名前）の追跡ブランチと比べる'

start_repo || exit 1
put_control && commit_all add || exit 1
empty_tree="$(git -C "$repo" mktree </dev/null)" || exit 1
orphan_commit="$(git -C "$repo" commit-tree -m orphan "$empty_tree")" || exit 1
report_case unavailable "$(verdict_at '共通の祖先' . "PRE_PUSH_BASE=$orphan_commit")" \
  'B8 base と HEAD に共通の祖先が無ければ exit 2'

start_repo || exit 1
put a.ts $'const a = 1;\n' && commit_all moved-on-base || exit 1
git -C "$repo" checkout -q -b feature "$base_commit" || exit 1
put_control && commit_all add || exit 1
rm -rf "${work:?}/shallow" || exit 1
git clone -q --depth 1 --no-single-branch "file://$repo" "$work/shallow" 2>/dev/null || exit 1
git -C "$work/shallow" checkout -q feature || exit 1
report_case unavailable "$(check_verdict "$heading" '浅い' \
  env PRE_PUSH_BASE=origin/main bash -c 'cd "$1" && bash "$2"' _ "$work/shallow" "$script")" \
  'B9 浅い clone で共通の祖先が見えなければ、浅い clone だと出して exit 2'

start_repo || exit 1
git -C "$repo" checkout -q -b feature || exit 1
put_control && commit_all add || exit 1
git -C "$repo" checkout -q main || exit 1
put a.ts "$console_suppression"$'\nconsole.log(1);\n' && commit_all base-moved || exit 1
git -C "$repo" merge -q --no-ff --no-edit -m merge feature || exit 1
git -C "$repo" update-ref refs/pull/1/merge HEAD || exit 1
rm -rf "${work:?}/ci" || exit 1
git init -q "$work/ci" || exit 1
git -C "$work/ci" fetch -q --depth 2 "file://$repo" refs/pull/1/merge 2>/dev/null || exit 1
git -C "$work/ci" checkout -q --detach FETCH_HEAD || exit 1
report_case deny "$(check_verdict "$heading" "$control_violation" \
  env 'PRE_PUSH_BASE=HEAD^1' bash -c 'cd "$1" && bash "$2"' _ "$work/ci" "$script")" \
  'B10 CI の形（base を第 1 親に持つマージコミットを depth 2 で取り、PRE_PUSH_BASE=HEAD^1）では、分岐の後に base 側で足した抑制を出さず、PR が足した分だけを出す'

start_repo || exit 1
put src/a.ts "$console_suppression"$'\nconsole.log(1);\n' && commit_all add || exit 1
report_case deny "$(verdict_at "src/a.ts:1: $console_suppression" src "PRE_PUSH_BASE=$base_commit")" \
  'B11 サブディレクトリから呼んでも根からのパスで出す'

# 出す順。check_verdict は違反の行を整列してから比べるので、出した順はここで直に見る。

start_repo || exit 1
put b.ts $'const a = 1;\nconst b = 2;\n// eslint-disable-line r3\n' || exit 1
put a.ts $'const a = 1;\n// eslint-disable-line r2\n\n\n\n\n\n\n\n// eslint-disable-line r10\n' || exit 1
commit_all add || exit 1
report_case 'a.ts:2: // eslint-disable-line r2 / a.ts:10: // eslint-disable-line r10 / b.ts:3: // eslint-disable-line r3' \
  "$(cd "$repo" && PRE_PUSH_BASE="$base_commit" bash "$script" | grep -v "$heading" | awk 'NR > 1 { printf " / " } { printf "%s", $0 }')" \
  'O1 複数のファイルはパスのバイト順、同じファイルは行の順に出す（b.ts:3 の前に a.ts:10、a.ts:2 の後に a.ts:10）'

start_repo || exit 1
printf 'b.ts\na.ts\n' >"$work/order" && git -C "$repo" config diff.orderFile "$work/order" || exit 1
put b.ts $'// eslint-disable-line r1\n' && put a.ts $'// eslint-disable-line r2\n' && commit_all add || exit 1
report_case 'a.ts:1: // eslint-disable-line r2 / b.ts:1: // eslint-disable-line r1' \
  "$(cd "$repo" && PRE_PUSH_BASE="$base_commit" bash "$script" | grep -v "$heading" | awk 'NR > 1 { printf " / " } { printf "%s", $0 }')" \
  'リポジトリの設定 diff.orderFile が差分の順を変えても、パスのバイト順に出す'

report_cases_ran added-lint-suppressions "$cases_before"

exit "$cases_failed"

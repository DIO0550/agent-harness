#!/usr/bin/env bash
#
# `flow:feature`・`flow:bugfix` の PR で、第 1 工程のテストが後から消された・無効にされたことを見つける。
#
# base..head でテストの置き場(`test_paths` と `harness/flow/test-paths.txt`)のファイルを最初に足した・変えたコミットを
# 第 1 工程とみなし、そのコミットが触ったテストのファイルを head と比べる。その後に取り込んだ main の変更は PR の変更に数えない。
# 見るのは git の履歴と下の環境変数だけで、GitHub へは問い合わせず、構文も解析しない。
#
# 使い方:
#   FLOW_LABELS='flow:feature' PR_BODY="$body" bash .github/scripts/check-first-stage-tests.sh <base> <head>
#
#   FLOW_LABELS  PR が閉じる Issue の `flow:` のラベル(空白区切り。無ければ `none`)。`check-pr-closing-issue.sh` が書く
#   PR_BODY      PR 本文。行頭(`- ` を付けてよい)が `第 1 工程: 省略（<理由>）` の行があれば照合しない
#
# 終了コード:
#   0  弱められていない。または対象外(`flow:feature` も `flow:bugfix` も無い)・省略の行がある
#   1  弱められている。または第 1 工程のテストも省略の行も無い
#   2  確かめられない(ラベルが渡っていない・履歴が浅い・コミットを引けない など)
#
# 落とすもの:
#   - テストのファイルが無くなった
#   - feature: 既存の行を消した・書き換えた。足した行が無効化の形(`exit 0`・`.skip`・`#[ignore]` など。`added_disabling_lines`)
#   - bugfix(両方のラベルがあるときも): 1 行でも変えた。main と両方が同じ箇所を変えたファイルだけは feature の決まりで見る
#   - `harness/githooks`・`.github/workflows` で、テストを呼ぶ行(呼ぶスクリプトを呼ぶ行も辿る)が消えた・呼ぶ側に無効化の形が足された
#
# 弱めていないのに落ちる形:
#   - import の行を広げるなど、既存の行の書き換え。足すときは別の行か別のファイルに足す
#   - 同じ行を main と PR の両方が書き換えて統合した
#   - テストのファイルの移動・改名(main が移したときは、移した先を見ずに通る)
#
# 弱めても通る形:
#   - `[ … ] && exit 0`・`failed=0`・`|| true` など、一覧に無い無効化
#   - `pnpm test` のような一括の呼び出しの設定で外す
#   - `$(dirname …)/x.sh` のように、パス全体で書かずに呼ぶ配線の 2 段目から先と、`echo`・`printf` で始まる行での呼び出し
#
# 見ないもの:
#   - 第 1 工程で触っていない共有物(判定表の走行部など)
#   - ソースの中に書いたテスト(Rust の `mod tests` など)。それだけの PR は、省略の行に理由を書く
#   - 第 1 工程で落ちていたか、第 1 工程のコミットごと書き換えた force push
#   - 選んだコミットが本当に第 1 工程か。先に別の用事でテストを触るとそちらを選ぶので、選んだコミットを毎回出す
#
# 手続きのスクリプトで、関数はその段階か補助。ファイル名は手続きの名前にする(前例 `check-pr-closing-issue.sh`)。
set -uo pipefail

# 確かめられない理由を出して 2 で終わる。
#
# @param $1 理由
cannot_check() {
  printf '確かめられない: %s\n' "$1" >&2
  exit 2
}

failed=0

# 弱められた箇所を 1 件出し、失敗として覚える。
#
# @param $1 指摘の文
report() {
  printf 'NG %s\n' "$1"
  failed=1
}

# 標準入力の各行を、指摘の下に並べる字下げで出す。
indented() {
  sed 's/^/    /'
}

# --- PR 本文の省略の行 ---

# 標準入力から `<!-- … -->` を除く。複数行に跨るものも除く。
without_html_comments() {
  awk '
    {
      rest = $0
      kept = ""
      while (rest != "") {
        if (inside) {
          at = index(rest, "-->")
          if (!at) break
          rest = substr(rest, at + 3)
          inside = 0
          continue
        }
        at = index(rest, "<!--")
        if (!at) {
          kept = kept rest
          break
        }
        kept = kept substr(rest, 1, at - 1)
        rest = substr(rest, at + 4)
        inside = 1
      }
      print kept
    }'
}

# PR 本文の `第 1 工程: 省略（<理由>）` の行を出す。無いとき・理由が `<` で始まるひな形のままのときは何も出さない。
omission_line() {
  printf '%s\n' "${PR_BODY:-}" | tr -d '\r' | without_html_comments |
    grep -E '^([-*] +)?第 1 工程: *省略（.+）' | grep -vF '省略（<' | head -n 1
}

# --- テストの置き場と第 1 工程のコミット ---

test_paths=(
  ':(glob)**/__tests__/**' ':(glob)**/test/**' ':(glob)**/tests/**' ':(glob)**/Tests/**'
  ':(glob)**/*.test.*' ':(glob)**/*.spec.*' ':(glob)**/*_test.*' ':(glob)**/*_spec.*' ':(glob)**/test_*.*'
  ':(glob)**/*Test.*' ':(glob)**/*Tests.*' ':(glob)**/tests.rs' ':(glob)**/*-cases.*' ':(glob)**/*.feature'
)
extra_test_paths_file=harness/flow/test-paths.txt

# `test-paths.txt` の置き場(1 行に 1 つの glob。`#` の行と空行は除く)を出す。
# base・head のほか、この PR で変えた各コミットの版も合わせる。head の版だけだと、行を後から消して守る範囲を狭められる。
extra_test_paths() {
  { printf '%s\n' "$base" "$head" && git log --format=%H "$base..$head" -- "$extra_test_paths_file"; } |
    while IFS= read -r commit; do
      git show "$commit:$extra_test_paths_file" 2>/dev/null
    done |
    tr -d '\r' | grep -vE '^[[:space:]]*(#|$)' | LC_ALL=C sort -u
}

# テストの置き場のファイルを足した・変えた、この PR のコミットを古い順に出す。取り込んだ main のコミットは含めない。
commits_touching_tests() {
  git log --first-parent --no-merges --reverse --no-renames --diff-filter=AM --format=%H "$base..$head" -- "${test_paths[@]}"
}

# --- ファイルの照合 ---

# 比べる相手(第 1 工程の版に、その後に取り込んだ main の変更を足したもの)を `$work/expected` へ書く。
# main と PR が同じ箇所を変えていて足し合わせられなければ、その箇所は第 1 工程の版のままにし、`conflicted` を true にする。
#
# @param $1 ファイルのパス
write_expected() {
  conflicted=false
  git show "$first_stage:$1" >"$work/expected" || cannot_check "第 1 工程の $1 を引けない"
  git show "$first_stage_fork:$1" >"$work/first-stage-fork" 2>/dev/null || return 0
  git show "$head_fork:$1" >"$work/head-fork" 2>/dev/null || return 0

  # `--ours` は衝突しても 0 を返すので、衝突の有無は付けずに合わせて見る。
  git merge-file -q -p "$work/expected" "$work/first-stage-fork" "$work/head-fork" >"$work/merged" || conflicted=true
  git merge-file -q --ours "$work/expected" "$work/first-stage-fork" "$work/head-fork"
}

# `$work/expected` から `$work/head` への差分の塊を、ファイルの見出しを除いて出す。
hunks() {
  git diff --no-index --no-color --no-ext-diff -U0 "$work/expected" "$work/head" | sed -n '/^@@/,$p'
}

# シェルスクリプトか。拡張子か、`$work/head` の 1 行目の shebang で決める。
#
# @param $1 ファイルのパス
is_shell_script() {
  case "$1" in
    *.sh | *.bash) return 0 ;;
  esac
  head -n 1 "$work/head" | grep -qE '^#!.*sh'
}

# 足した行のうち、テストを無効にする形の行を出す。無ければ何も出さない。
#
# 途中で抜ける形(`ends_early`)は、足した塊の最小の字下げにある行だけを見る。足した関数の中の `return 0` は弱めていない。
# 0 以外の定数で抜ける行は CI が赤くなって気づけるので、含めない。
#
# @param $1 ファイルのパス
added_disabling_lines() {
  local shell=0
  is_shell_script "$1" && shell=1
  hunks | awk -v shell="$shell" '
    function indent(line) {
      match(line, /^[ \t]*/)
      return RLENGTH
    }

    function ends_early(text) {
      sub(/[ \t]+(#|\/\/).*$/, "", text)
      if (text ~ /^(exit|return)( 0)?;?$/) return 1
      if (text ~ /^exit "?[$][{]?[A-Za-z_][A-Za-z_0-9]*[}]?"?;?$/) return 1
      return !shell && text ~ /^(t\.Skip(Now|f)?|pytest\.skip|self\.skipTest)\(/
    }

    function disables(text) {
      if (shell) return text ~ /^(if false|: *<<)/
      if (text ~ /^(if *\(?(false|False|0)[): ]|#if (0|false)|(- )?if: *([$][{][{] *)?false)/) return 1
      if (text ~ /^(it|test|describe|context|suite)(\.[a-z]+)*\.(skip|only|todo)[.(]/) return 1
      if (text ~ /^([xf](it|describe)|xtest)\(/) return 1
      if (text ~ /^#\[(ignore|cfg\((any\(\)|false)\))/) return 1
      return text ~ /^@(Disabled|Ignore|(pytest\.mark|unittest)\.(skip|xfail))([^A-Za-z]|$)/
    }

    # lines[i] がヒアドキュメントを開いていれば、閉じる行の番号を返す。開いていない・塊の中で閉じないなら 0。
    function heredoc_end(i,  j, word, text) {
      if (!match(lines[i], /<<-?[ \t]*["\047\\]?[A-Za-z_][A-Za-z_0-9]*/)) return 0
      if (substr(lines[i], RSTART - 1, 1) == "<") return 0
      word = substr(lines[i], RSTART, RLENGTH)
      gsub(/[^A-Za-z_0-9]/, "", word)
      for (j = i + 1; j <= count; j++) {
        text = lines[j]
        sub(/^\t+/, "", text)
        if (text == word) return j
      }
      return 0
    }

    # ヒアドキュメントの中身は走らないので、見ない行の印を付ける。
    function mark_heredocs(  i, end) {
      for (i = 1; i <= count; i++) {
        end = heredoc_end(i)
        while (i < end) inert[++i] = 1
      }
    }

    function least_indent(  i, least) {
      least = -1
      for (i = 1; i <= count; i++) {
        if (inert[i] || lines[i] !~ /[^ \t]/) continue
        if (least < 0 || indent(lines[i]) < least) least = indent(lines[i])
      }
      return least
    }

    # 1 つの塊を見て、次の塊のために空にする。
    function flush(  i, least, text, unclosed) {
      if (shell) mark_heredocs()
      least = least_indent()
      unclosed = ""
      for (i = 1; i <= count; i++) {
        if (inert[i]) continue
        text = substr(lines[i], indent(lines[i]) + 1)
        sub(/[ \t\r]+$/, "", text)
        if (disables(text) || (indent(lines[i]) == least && ends_early(text))) print text
        if (!shell && text ~ /^\/\*/) unclosed = text
        if (text ~ /\*\//) unclosed = ""
      }
      if (unclosed != "") print unclosed
      for (i in inert) delete inert[i]
      count = 0
    }

    /^@@/ { flush(); next }
    /^\+/ { lines[++count] = substr($0, 2) }
    END { flush() }'
}

# 無効化の形が足されていれば報告する。
#
# @param $1 ファイルのパス
report_disabling_lines() {
  local disabling
  disabling="$(added_disabling_lines "$1")"
  [ -n "$disabling" ] || return 0
  report "テストを無効にする行が足された。外す: $1"
  printf '%s\n' "$disabling" | indented
}

# 第 1 工程の後に取り込んだ main が消したファイルか。
#
# @param $1 ファイルのパス
is_removed_by_main() {
  git cat-file -e "$first_stage_fork:$1" 2>/dev/null && ! git cat-file -e "$head_fork:$1" 2>/dev/null
}

# 第 1 工程のテストのファイル 1 つを head と比べ、弱められていれば報告する。
#
# @param $1 ファイルのパス
check_test_file() {
  local deleted
  [ "$(git rev-parse -q --verify "$first_stage:$1")" != "$(git rev-parse -q --verify "$head:$1")" ] || return 0
  write_expected "$1"
  if ! git show "$head:$1" >"$work/head" 2>/dev/null; then
    is_removed_by_main "$1" || report "第 1 工程のテストのファイルが無くなった。戻す: $1"
    return
  fi

  # バイナリの変更では `-` になり、0 でないので既存の行の変更として落ちる。
  deleted="$(git diff --no-index --numstat "$work/expected" "$work/head" | cut -f 2)"
  [ -n "$deleted" ] || return 0
  if [ "$forbids_additions" = true ] && [ "$conflicted" = false ]; then
    report "再現テストのファイルが変わった。第 1 工程の版に戻し、テストを足すなら別のファイルに足す: $1"
    hunks | grep '^[-+]' | head -n 5 | indented
    return
  fi
  if [ "$deleted" != 0 ]; then
    report "第 1 工程のテストの行が消えたか書き換わった。元の行に戻し、足すなら別の行か別のファイルに足す: $1"
    hunks | grep '^-' | head -n 5 | indented
    return
  fi
  report_disabling_lines "$1"
}

# --- テストを呼ぶ配線の照合 ---

wiring_paths=(':(glob)harness/githooks/**' ':(glob).github/workflows/**' ':(exclude,glob)**/*.md' ':(exclude,glob)**/*-cases.*')

# `$work/names` の名前のどれかを含む配線の行を、`<パス>:<字下げを除いた行>` で出す。
# コメントと `echo`・`printf` で始まる行は、書き換えても呼び出しが変わらないので除く。
#
# @param $1 コミット
wiring_lines() {
  git grep -F -f "$work/names" "$1" -- "${wiring_paths[@]}" |
    sed -e 's/^[^:]*://' -e 's/^\([^:]*:\)[[:space:]]*/\1/' |
    grep -vE '^[^:]*:(#|(echo|printf)[[:space:]])'
}

# 配線の行の集合を、パスを除いて出す。行がほかの配線のファイルへ移っただけなら、集合は変わらない。
#
# @param $1 コミット
wiring_line_set() {
  wiring_lines "$1" | sed 's/^[^:]*://' | LC_ALL=C sort -u
}

# テストを呼ぶファイル、それを呼ぶファイル、… と増えなくなるまで辿り、配線のファイルを `$work/wiring` へ、
# 辿るのに使った名前を `$work/names` へ書く。
collect_wiring() {
  tr '\0' '\n' <"$work/protected" | sed 's|.*/||' >"$work/test-names"
  : >"$work/wiring"
  while :; do
    cat "$work/test-names" "$work/wiring" >"$work/names"
    wiring_lines "$first_stage" | sed 's/:.*//' | LC_ALL=C sort -u >"$work/reached"
    cmp -s "$work/wiring" "$work/reached" && return
    cat "$work/reached" >"$work/wiring"
  done
}

# 第 1 工程にあって head に無い配線の行を出す。取り込んだ main が消した行は除く。
unwired_lines() {
  wiring_line_set "$first_stage" >"$work/lines-first-stage"
  wiring_line_set "$head" >"$work/lines-head"
  wiring_line_set "$first_stage_fork" >"$work/lines-first-stage-fork"
  wiring_line_set "$head_fork" >"$work/lines-head-fork"
  LC_ALL=C comm -23 "$work/lines-first-stage-fork" "$work/lines-head-fork" >"$work/lines-removed-by-main"
  LC_ALL=C comm -23 "$work/lines-first-stage" "$work/lines-head" | LC_ALL=C comm -23 - "$work/lines-removed-by-main"
}

# 第 1 工程のテストを呼ぶ配線が消えたか、無効にされていれば報告する。
check_wiring() {
  local unwired path
  collect_wiring
  unwired="$(unwired_lines)"
  if [ -n "$unwired" ]; then
    report '第 1 工程のテストを呼ぶ行が harness/githooks・.github/workflows から消えたか書き換わった。戻す:'
    printf '%s\n' "$unwired" | indented
  fi
  while IFS= read -r path; do
    git show "$head:$path" >"$work/head" 2>/dev/null || continue
    write_expected "$path"
    report_disabling_lines "$path"
  done <"$work/wiring"
}

# --- 照合するかを決める ---

[ -n "${FLOW_LABELS:-}" ] ||
  cannot_check 'FLOW_LABELS が空。閉じる Issue の flow: のラベル(無ければ none)を渡す'
case " $FLOW_LABELS " in
  *' flow:bugfix '*) forbids_additions=true ;;
  *' flow:feature '*) forbids_additions=false ;;
  *)
    echo 'flow:feature・flow:bugfix の Issue を閉じる PR ではないため対象外'
    exit 0
    ;;
esac
[ "$#" -eq 2 ] || cannot_check '使い方: check-first-stage-tests.sh <base> <head>'

omission="$(omission_line)"
if [ -n "$omission" ]; then
  printf 'PR 本文に省略の行があるため照合しない: %s\n' "$omission"
  exit 0
fi

# --- 比べるコミットを決める ---

root="$(git rev-parse --show-toplevel)" || cannot_check 'git のリポジトリの中ではない'
cd "$root" || cannot_check "$root へ移れない"
[ "$(git rev-parse --is-shallow-repository)" = false ] ||
  cannot_check '履歴が浅い。git fetch --unshallow(CI なら checkout の fetch-depth: 0)で全部取ってから走らせ直す'
base="$(git rev-parse -q --verify "$1^{commit}")" || cannot_check "コミット $1 を引けない"
head="$(git rev-parse -q --verify "$2^{commit}")" || cannot_check "コミット $2 を引けない"
head_fork="$(git merge-base "$base" "$head")" || cannot_check "$1 と $2 に共通の祖先が無い"
work="$(mktemp -d)" || cannot_check '一時フォルダを作れない'
trap 'rm -rf -- "${work:?}"' EXIT

while IFS= read -r glob; do
  test_paths+=(":(glob)$glob")
done < <(extra_test_paths)
test_paths+=(':(exclude,glob)**/*.md')

commits_touching_tests >"$work/commits" || cannot_check 'git log が失敗した(test-paths.txt の書き方を確かめる)'
first_stage="$(head -n 1 "$work/commits")"
if [ -z "$first_stage" ]; then
  cat <<'MESSAGE'
NG 第 1 工程のテストが見つからない。次のどれかで直す:
    - テストを足し忘れているなら、落ちるテストを足す
    - 第 1 工程を省いた・テストをソースの中に書いたなら、PR 本文に `第 1 工程: 省略（<理由>）` の行を書く
    - テストの置き場が既定に無いなら、harness/flow/test-paths.txt に glob を足す
MESSAGE
  exit 1
fi
first_stage_fork="$(git merge-base "$base" "$first_stage")" || cannot_check "$1 と第 1 工程のコミットに共通の祖先が無い"

git show --format= --name-only -z --no-renames --diff-filter=AM "$first_stage" -- "${test_paths[@]}" >"$work/protected" ||
  cannot_check '第 1 工程のコミットのファイルを引けない'
printf '第 1 工程のコミット: %s\n' "$(git log -1 --format='%h %s' "$first_stage")"
tr '\0' '\n' <"$work/protected" | sed 's/^/  守るテスト: /'

# --- 照合する ---

while IFS= read -r -d '' path; do
  check_test_file "$path"
done <"$work/protected"
check_wiring

if [ "$failed" = 1 ]; then
  echo 'テストを変える必要があるなら、計画へ戻って第 1 工程のコミットから作り直す。'
  exit 1
fi
echo '第 1 工程のテストは弱められていない'

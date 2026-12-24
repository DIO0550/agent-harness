#!/usr/bin/env bash
#
# 実装の検証で呼ぶエージェントを、コミット済みの差分に当てて選ぶ。`implementation-flow` のフェーズ 6 が呼ぶ。
# 呼ぶ条件は隣の `reviewer-conditions.txt` が持ち、対象リポジトリの `harness/flow/reviewer-conditions.txt` があれば後ろに続けて読む。
# 条件の書式は `reviewer-conditions.txt` の冒頭。
#
# 使い方: bash select-reviewers.sh <比較の基準>   # 対象リポジトリの中で。基準は PR のマージ先(origin/main など)
#
# 比べるのは、基準と HEAD の共通の祖先から HEAD まで。移動したファイルは移す前と後の両方のパスを見る。
# サブモジュールの更新は、`.gitmodules` や利用者の設定が無視させていても数える。
#
# 標準出力(1 行に 1 つ。4 体は必ずどれかの行に出る):
#   第 1 段: <名前>      並べて起動する(comment-reviewer は必ず出る)
#   第 2 段: <名前>      第 1 段の後に単独で起動する(test-reviewer だけ)
#   呼ばない: <名前>
#   上書き: <パス>       対象リポジトリの条件を読んだとき
#
# @returns 選べたら 0。選べなければ標準出力に何も出さず、理由を標準エラーへ書いて 2
set -uo pipefail

scripts_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
override=harness/flow/reviewer-conditions.txt

# 理由を標準エラーへ書いて終わる。`$( )` の中から呼ぶと外側が終わらないので、本文からだけ呼ぶ。
#
# @param $1 理由
stop() {
  printf 'select-reviewers: %s\n' "$1" >&2
  exit 2
}

# 条件ファイルを読み、`rule_agents` と `rule_globs` の後ろに 1 行ずつ足す。読めない・壊れた行があれば止まる。
#
# @param $1 条件ファイルのパス
load_conditions() {
  local file="$1" line_number=0 line agent glob extra
  [ -f "$file" ] || stop "$file が通常のファイルではない"
  [ -r "$file" ] || stop "$file を読めない"
  while IFS= read -r line || [ -n "$line" ]; do
    line_number=$((line_number + 1))
    read -r agent glob extra <<<"${line%$'\r'}"
    case "$agent" in
      '' | '#'*) continue ;;
      code-reviewer | ui-reviewer | test-reviewer) ;;
      *) stop "$file:$line_number: 条件を書けないエージェント($agent)" ;;
    esac
    case "${glob#!}" in
      '') stop "$file:$line_number: glob が無い" ;;
      /* | ./* | */ | *'{'*) stop "$file:$line_number: 使えない形の glob($glob)。先頭の / と ./・末尾の /・{ は書けない" ;;
    esac
    [ -z "$extra" ] || stop "$file:$line_number: 列が多い(空白を含むパスは空白を ? で書く)"
    rule_agents+=("$agent")
    rule_globs+=("$glob")
  done <"$file"
}

# 1 つのパスを変えたときにエージェントを呼ぶか。最後に当たった条件で決まり、どれにも当たらなければ呼ばない。
#
# @param $1 エージェント
# @param $2 変更したパス
# @returns 呼ぶなら 0
is_called_for() {
  local called=1 index glob
  for index in "${!rule_agents[@]}"; do
    [ "${rule_agents[$index]}" = "$1" ] || continue
    glob="${rule_globs[$index]}"
    # 右辺は glob として当てるので引用符で囲まない。
    # shellcheck disable=SC2053
    case "$glob" in
      '!'*) [[ "$2" == ${glob#!} ]] && called=1 ;;
      *) [[ "$2" == $glob ]] && called=0 ;;
    esac
  done
  return "$called"
}

# 変更したパスのどれか 1 つでもエージェントを呼ぶか。
#
# @param $1 エージェント
# @returns 呼ぶなら 0
is_selected() {
  local path
  for path in "${changed_paths[@]}"; do
    is_called_for "$1" "$path" && return 0
  done
  return 1
}

[ "$#" -eq 1 ] || stop "使い方: bash select-reviewers.sh <比較の基準>"
base="$1"

root="$(git rev-parse --show-toplevel 2>/dev/null)" || stop "git リポジトリの中で走らせる(基準 $base)"
cd "$root" || stop "リポジトリのルートへ移れない($root)"

uncommitted="$(git status --porcelain --untracked-files=normal)" || stop "git status が失敗した"
[ -z "$uncommitted" ] || stop "コミットしていない変更か未追跡ファイルがある。先に commit する"

merge_base="$(git merge-base "$base" HEAD 2>/dev/null)" ||
  stop "$base との共通の祖先が取れない(基準の綴り・浅い clone を確かめる)"

changed_list="$(mktemp)" || stop "一時ファイルを作れない"
trap 'rm -f -- "$changed_list"' EXIT
git diff --ignore-submodules=none --no-renames --name-only -z "$merge_base" HEAD -- >"$changed_list" || stop "git diff が失敗した"
changed_paths=()
while IFS= read -r -d '' path; do
  changed_paths+=("$path")
done <"$changed_list"
[ "${#changed_paths[@]}" -gt 0 ] || stop "$base から HEAD までに差分が無い"

rule_agents=()
rule_globs=()
load_conditions "$scripts_dir/reviewer-conditions.txt"
override_line=
if [ -e "$override" ] || [ -L "$override" ]; then
  load_conditions "$override"
  override_line="上書き: $override"
fi

called_lines="第 1 段: comment-reviewer"
skipped_lines=
while read -r stage agent; do
  if is_selected "$agent"; then
    called_lines+=$'\n'"第 $stage 段: $agent"
  else
    skipped_lines+=$'\n'"呼ばない: $agent"
  fi
done <<'AGENTS'
1 code-reviewer
1 ui-reviewer
2 test-reviewer
AGENTS

printf '%s\n' "$called_lines$skipped_lines${override_line:+$'\n'$override_line}"

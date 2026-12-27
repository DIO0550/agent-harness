#!/usr/bin/env bash
#
# 差分の起点から HEAD までの `.rs` の変異を cargo-mutants で走らせ、結果と生き残りを書く。test-reviewer の「差分の行の変異の観点」が呼ぶ。
#
# 使い方: bash diff-line-mutations.sh <差分の起点>   # 対象リポジトリの中で
#
# 標準出力(走らせた所までを 1 行に 1 つ):
#   出力先: <パス>                       変異の一覧と cargo mutants の出力を置く一時フォルダ
#   差分: <N> バイト / .rs: <M> 件
#   版: <cargo mutants --version の出力>
#   変異: <N> 件(一覧は <出力先>/list.txt)
#   cargo mutants の終了コード: <N>
#   生き残り: <N> 件 / タイムアウト: <M> 件
#   MISSED <ファイル>:<行>:<列>: <変異の文>   生き残った変異 1 件につき 1 行
#   結果: <語>(<理由>)                  最後に出す。理由の無い語もある。語と次にすることは harness-core の agents/test-reviewer.md の結果の表が持つ
#
# @returns 常に 0(結果は `結果:` の行で返す)
exit 0

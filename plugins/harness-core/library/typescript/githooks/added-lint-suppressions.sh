#!/usr/bin/env bash
#
# TS / JSX で、base との差分で足した lint の抑制のコメントが無いかの検査(`rules/typescript.md`「書き方」と、
# react を選んでいれば `rules/react.md`「effect」も)。
#
# 使い方: bash harness/githooks/typescript/added-lint-suppressions.sh   (引数は取らない)
# base は次の順で決める。差分は base と HEAD の共通の祖先(merge-base)から HEAD まで。
# 1. 環境変数 `PRE_PUSH_BASE` が空でなければそれ(commit として引けなければ検査できない。空文字は無いとみなす)
# 2. `refs/remotes/origin/HEAD`
# 3. `GIT_TERMINAL_PROMPT=0 git ls-remote --symref origin HEAD` が返す origin の既定のブランチの追跡ブランチ
#    (`origin/HEAD` があれば ls-remote は呼ばない)
# 4. どれも無い(origin が無い・HEAD に commit が無いを含む)なら、標準出力に
#    `added-lint-suppressions: …飛ばします` の 1 行を出して exit 0
# 足した抑制が無ければ何も出さずに exit 0。
# あれば、見出し `足した lint の抑制` の下に `<根からのパス>:<行>: <行の中身>` を、パスのバイト順、同じファイルの中は行の順に
# 並べて出し、exit 1。行の中身は前後から下の `key` と同じ字を落とす。パスにタブ・改行を含むファイルの順は保証しない。
# 検査できないとき(引数を渡した / git の作業ツリーの外 / `PRE_PUSH_BASE` が commit として引けない / base と HEAD の
# 共通の祖先が見えない(浅い clone ならそう出す)/ 差分か blob を読めない)は、理由を `added-lint-suppressions: <理由>` で
# 標準エラーへ出して exit 2。
#
# 手続きのスクリプトで、関数は検査できなかったときに終える補助と抑制の `key` を数える awk の補助。ファイル名は手続きの名前にする。
#
# 拾う綴り
# - `biome-ignore`(`-all` / `-start` を含み、直後が `-end` のものは除く)・`eslint-disable`・`oxlint-disable`
#   (`-line` / `-next-line` を含む)
# - 大文字と小文字を区別し、行のどこに出ても拾う(文字列・コメントの中も)。1 行に 2 つあれば 2 件
#
# 足したとみなすもの
# - ファイルごとに、merge-base と HEAD の 2 つの blob から抑制の `key` を数え、HEAD で数が増えた分を足したとみなす。
#   HEAD の側で、同じ `key` のうち前から merge-base の側の数だけを在ったものとみなし、残りを出す
# - `key` は、綴りに当たった位置から同じ行の最初の `*/` の手前(無ければ行末)まで。前後から Python の `str.strip()` と
#   同じ字(ASCII の `\t\n\v\f\r` と 0x1C〜0x1F と空白、U+0085・U+00A0・U+1680・U+2000〜U+200A・U+2028・U+2029・U+202F・
#   U+205F・U+3000)を落とす。0x80 以上の字は UTF-8 のバイト列として照らす
# - 見る差分は `git diff --raw -z -M --diff-filter=AMRT <merge-base> HEAD`(パスで絞らない)。新しいパスの拡張子が
#   `.ts` `.tsx` `.mts` `.cts` `.jsx` で、新しい mode が通常ファイル(100644 / 100755)のものだけを読む。
#   名前を変えたファイルは、古い側の blob と比べる
# - `.jsx` は typescript の規範の `paths:` に無いが落とす。Claude Code のフックは選んだスタックに依らず `.jsx` の抑制を
#   止めるので、ここだけが通すと、フックが止めた編集を push 前に通してしまう。`.jsx` の規範は、react を選んでいれば
#   `rules/react.md`「effect」にある
#
# 止めすぎる形
# - ファイルをまたいだ抑制の移動(分割・統合)と、名前の変更と見なされない移動(類似度が足りない・名前の変更の検出の上限を
#   超えた差分)
# - 理由(`--` 以降)だけの書き換え
# - 種類が変わったファイル(シンボリックリンク → 通常ファイル)
# - 積み重ねた PR の pre-push(既定のブランチと比べるので、親の PR の分も数える)
# - 追跡ブランチが古い形(`origin/<既定のブランチ>` を fetch せずに、新しい base を別の経路で取り込んだ。共通の祖先が
#   古い commit になり、取り込んだ base 側の抑制も足したものとして数える)
# - react を選んでいない TS のリポジトリの `.jsx`(規範が書き出されていないが落とす)
#
# 見ない形
# - `.js` `.mjs` `.cjs` と、上に無い綴り(`@ts-ignore` / `@ts-expect-error` / `@ts-nocheck`・`tslint:disable`・
#   `deno-lint-ignore`・インラインの設定 `/* eslint x: "off" */`)
# - commit していない変更と、HEAD 以外の ref の push(push する ref は受け取らない)
# - origin 以外の remote
# - シンボリックリンク・サブモジュール
# - 同じファイルで既存の抑制を消して、同じ綴りを別の箇所へ足す変更
# - 複数行のブロックコメントの 2 行目以降
# - 範囲の終わりの印(`eslint-enable` など)を消す・動かす変更
# - `GIT_DIR` を渡してサブディレクトリから呼ぶ形(`git rev-parse --show-toplevel` がサブディレクトリを返す)
#
# macOS の /bin/bash(3.2)でも走るよう、連想配列・`mapfile` など bash 4 以降の機能は使わない。awk は POSIX の範囲で書く。

set -uo pipefail

exit 0

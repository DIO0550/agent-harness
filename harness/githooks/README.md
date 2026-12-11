# harness/githooks — 実行環境に依存しない push 前検査

git ネイティブのフック置き場。`core.hooksPath` をここへ向けると、CLI・IDE・素の git の
どれから push しても同じ検査が走る。

## 配線

```bash
bash harness/githooks/set-hooks-path.sh

# 配線されているかの確認
git config --get core.hooksPath   # → harness/githooks
```

インストールの後処理（npm / pnpm の `prepare` など）があれば、そこから `set-hooks-path.sh` を呼んで
自動で配線する。無ければクローンのあと手で 1 度実行する（このリポジトリはパッケージマネージャを
持たないので、いまは手で実行する）。

**手で実行する形は穴になる。** クローンのたびに実行が要るが、リモート実行環境
（Claude Code on the web など）は毎回クローンからやり直す。そこは Claude Code のフックが
読まれないことがある環境と同じなので、**層 2 と層 3 が同時に抜けて CI だけが残る**
（design-composer で実際に起きた形）。

## 何が走るか

| フック | 検査 | 呼んでいるもの |
| --- | --- | --- |
| `pre-push` | シェルスクリプトの構文 / shellcheck / 常時ロードの行数の上限 / 記録の集計・検出器・フックの配線・harness-init・harness-sync の判定表（Issue コメントの書式の判定表は、空白を含む `TMPDIR` でもう 1 回） / プラグインの版の上げ忘れ（と判定表） / マニフェスト | `bash -n`・`shellcheck`・`harness/records/count.sh --ratchet`・`harness/records/count-cases.sh`・`plugins/harness-core/hooks/lib/canary-cases.sh`・`plugins/harness-core/hooks/lib/run-without-install-cases.sh`・`plugins/harness-core/hooks/lib/verification-agent-cases.sh`・`plugins/harness-core/hooks/lib/parent-session-edit-cases.sh`・`plugins/harness-core/hooks/lib/issue-flow-kind-cases.sh`・`plugins/harness-core/hooks/lib/issue-assign-cases.sh`・`plugins/harness-core/hooks/lib/issue-comment-format-cases.sh`（素の `TMPDIR` と、`mktemp -d` の下の `with space` を `TMPDIR` にした 2 回）・`plugins/harness-core/hooks/lib/git-add-all-cases.sh`・`plugins/harness-core/hooks/lib/commit-md-heading-cases.sh`・`plugins/harness-core/hooks/lib/protected-branch-edit-cases.sh`・`plugins/harness-core/hooks/lib/hooks-wiring-cases.sh`・`.github/scripts/check-pr-closing-issue-cases.sh`・`.github/scripts/check-plugin-version-bump-cases.sh`・`.github/scripts/check-plugin-version-bump.sh origin/main`・`plugins/harness-core/scaffold/lib/detect-cases.sh`・`plugins/harness-core/scaffold/lib/scaffold-cases.sh`・`plugins/harness-core/scaffold/lib/drift-cases.sh`・`claude plugin validate --strict`(`.` と `plugins/harness-core`) |

| スクリプト | 呼ばれ方 | 内容 |
| --- | --- | --- |
| `set-hooks-path.sh` | 手で 1 度 | `core.hooksPath` をここへ向ける。git の無い環境・git リポジトリでない場所では黙って飛ばす |

**構文・lint を見ているのは、いまはハーネス自身のシェルスクリプトとプラグインのマニフェストだけ。** Python
（`plugins/harness-core/scaffold/` の `detect.py`・`scaffold.py` と `plugins/harness-core/hooks/lib/` の `issue-flow-kind-violations.py`・`issue-assign-violations.py`・`issue-comment-format-violations.py`）は
判定表を通して振る舞いを見るだけで、構文・lint は見ていない。アプリケーションのソースが
入ったら、その言語の型チェック・lint・テストを `pre-push` へ足す
（`rules/coding.md`「規約の適用範囲」により、ハーネス自身のツールのコードも規約の対象）。

`shellcheck` / `python3` / `jq` / `claude` が無い環境では、それを使う検査だけを飛ばして通す。
検査できないことを理由に push を止めても検査の質は上がらないため。

版の上げ忘れの検査は `jq` だけを見て飛ばす（判定表とは別の文言で出る）。比べる相手の `origin/main` がこの環境に無いときも飛ばす。
`origin/main` はあるが浅い clone で共通の祖先が見えないときは止める（相手はあり、履歴が足りないだけで `git fetch --unshallow` の 1 コマンドで直るため）。

## なぜ git 側にも置くのか

**Claude Code のフックは発火しない実行環境がある。** リモート実行環境（Claude Code on the
web など）ではプラグインの配線が読み込まれないことがあり、しかも
**フェイルオープンかつサイレント**なので、通ったのか検査されなかったのかが区別できない。

強制力の序列は次のとおり。詳細と、CI でも git でも代替できない制約の一覧は
[`plugins/harness-core/hooks/README.md`](../../plugins/harness-core/hooks/README.md)。

| # | 層 | 効く範囲 | タイミング |
| --- | --- | --- | --- |
| 1 | CI | 無条件 | push の後 |
| 2 | git hooks（ここ） | クライアント非依存 | push の前 |
| 3 | Claude Code hooks | CLI 起動セッションのみ | 編集・コマンドの直前 |
| 4 | skill / rules | お願いベース | 読まれたとき |

## 動作確認

```bash
bash harness/githooks/pre-push
```

`core.hooksPath` を設定したうえで push すると、失敗した検査の出力がそのまま出て
push が中止される。

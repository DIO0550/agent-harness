# harness/githooks — 実行環境に依存しない push 前検査

git ネイティブのフック置き場。`core.hooksPath` をここへ向けると、CLI・IDE・素の git の
どれから push しても同じ検査が走る。

## 配線

```bash
bash harness/githooks/set-hooks-path.sh

# 配線されているかの確認
git config --get core.hooksPath   # → harness/githooks
```

Claude Code のセッションでは、harness-core プラグインのフック（`wire-githooks.sh`）が開始時に `set-hooks-path.sh` を
呼んで自動で配線する。別のフックの置き場か、フックを切る指定（空の値）が効いていれば上書きせずに知らせる。
リポジトリを並べた親ディレクトリで起動したセッションは例外で、直下のリポジトリを配線せずに知らせるだけなので、手で実行する。
フックが効かない環境（プラグインが無い・
Claude Code の外）では、インストールの後処理（npm / pnpm の `prepare` など）から呼ぶか、クローンのあと手で 1 度実行する
（このリポジトリはパッケージマネージャを持たないので、後処理は無い）。手で実行すると、`core.hooksPath` に別の値（空の値を含む）があっても上書きする。

**フックが読まれない環境では、手で実行する形が穴になる。** リモート実行環境（Claude Code on the web など）は
毎回クローンからやり直すので、実行し忘れると **層 2 と層 3 が同時に抜けて CI だけが残る**
（design-composer で実際に起きた形）。

## 何が走るか

| フック | 検査 | 呼んでいるもの |
| --- | --- | --- |
| `pre-push` | シェルスクリプトの構文 / shellcheck / 常時ロードの行数の上限 / 記録の集計の判定表 / 検出器・フックの配線・Rust の編集の後に走らせるフック・harness-init・harness-sync・第 1 工程のテストの照合・閉じる Issue の検査・同じ Issue を閉じる PR の知らせ・プラグインの版の上げ忘れの検査・実装の検証で呼ぶエージェントを選ぶスクリプト・差分の行の変異を走らせるスクリプト・実装方式の試作を検査するスクリプト・発火ログを記録の行へ変換するスクリプト・Storybook の動作検証スクリプト・呼び出し元の git の環境変数が渡ったときの判定表・一時フォルダを作れないときの判定表・道具の欠けで検査を飛ばした `pre-push` の終わり方の判定表・落ちた検査をまとめて出す終わり方の判定表・library のスタックの検査スクリプト / プラグインの版の上げ忘れ / マニフェスト | `harness/githooks/lint-shell-scripts.sh`(`bash -n`・`shellcheck`)・`harness/records/count.sh --ratchet`・`harness/records/count-cases.sh`・`harness/githooks/run-case-tables.sh`・`.github/scripts/check-plugin-version-bump.sh origin/main`・`claude plugin validate --strict`(`.` と `plugins/harness-core`) |

| スクリプト | 呼ばれ方 | 内容 |
| --- | --- | --- |
| `set-hooks-path.sh` | セッションの開始時に harness-core の `wire-githooks.sh` か、手で 1 度 | `core.hooksPath` をここへ向ける（別の値があっても上書きする）。git の無い環境・git リポジトリでない場所では黙って飛ばす |
| `run-case-tables.sh` | `pre-push`（python3 と jq があるとき。`PRE_PUSH_REQUIRE_ALL=1` なら `CI=true` を渡す）と CI の `.github/workflows/case-tables.yml` | プラグイン・`.github/scripts/`・`harness/githooks/` の判定表を走らせる（`issue-flow-kind-real-gh-cases.sh` と `scaffold/templates` の写しを除く。並びとまとまりの一覧はスクリプトが持つ）。まとまりの名前を 1 つ渡すと、最初の 2 本とそのまとまりの表だけを走らせる（CI はこの形で呼ぶ）。Issue コメントの書式と Issue の作業の種類の判定表は、`mktemp -d` の下の `with space` を `TMPDIR` にしてもう 1 回走らせる。コード規約の判定表は、その下の空白・`"`・`$` を含むディレクトリに python3 の symlink を置き、PATH の先頭にしてもう 1 回走らせる。これらの置き場を最初に作れなければ、判定表を走らせずに落ちる |
| `failed-checks.sh` | `pre-push` と `run-case-tables.sh` が source する | 検査を 1 つずつ走らせ、落ちた検査の名前を最後に並べる関数。落ちたときの進み方は下の「検査が落ちたとき」 |
| `lint-shell-scripts.sh` | `pre-push`（`--skip-missing-shellcheck`）と CI の `.github/workflows/lint.yml`（引数無し） | git が追跡する `*.sh` と `pre-push` の構文と shellcheck。辿る source は `.shellcheckrc`、外す指摘は各ファイルの先頭の指示が持つ |
| `inherited-git-env-cases.sh` | `run-case-tables.sh`（最初に走らせる。落ちたときは下の「検査が落ちたとき」） | 判定表が、呼び出し元から渡った git の環境変数（linked worktree からの push の `GIT_DIR` など）の指すリポジトリに触らないことと、走らせる人の git の設定が `case-table.sh` の `fixture_git` に効かないことの判定表。`case-table.sh` を source しない（失敗しても止まらない形で source するものを含む）判定表と、source する前に git を打つ判定表が増えていないかも見る |
| `missing-temp-dir-cases.sh` | `run-case-tables.sh`（2 番目に走らせる。落ちたときは下の「検査が落ちたとき」） | 一時フォルダを作れないとき、判定表が何も消さず・書き換えずに 0 以外で終わることの判定表。走らせるのは選んだ 7 本だけで、消す・書くコマンドは偽物に差し替える。どの判定表・`case-table.sh`・`run-case-tables.sh` にも、`mktemp` が失敗しても止まりも報告もしない行が無いかも、行の形で見る |
| `lint-shell-scripts-cases.sh` | `run-case-tables.sh` | `lint-shell-scripts.sh` の終了コードの判定表。shellcheck の有るケースは、無い環境では `report_unrunnable` で報告する |
| `pre-push-cases.sh` | `run-case-tables.sh` | 道具や `origin/main` が欠けて検査を飛ばしたときの、`pre-push` の終了コードと出力に出る名前と、`CDPATH` を export した環境でも通ることの判定表。本物の `pre-push` と `failed-checks.sh` を一時リポジトリに写し、呼ばれるスクリプトと bash・git 以外の道具は偽物に差し替える |
| `failed-checks-cases.sh` | `run-case-tables.sh` | 検査が落ちたときに `pre-push` と `run-case-tables.sh` がどこまで走り、最後に何を並べて終わるかの判定表。`run-case-tables.sh` へまとまりの名前を渡したときに走る表と、`.github/workflows/case-tables.yml` のジョブが渡す名前との過不足も見る。本物の `pre-push`・`run-case-tables.sh`・`failed-checks.sh` を一時リポジトリに写し、呼ばれるスクリプトと道具は偽物に差し替える |

**構文・lint を見ているのは、いまはハーネス自身のシェルスクリプトとプラグインのマニフェストだけ。** Python
（`plugins/harness-core/scaffold/` の `detect.py`・`scaffold.py` と `plugins/harness-core/hooks/lib/` の `issue-flow-kind-violations.py`・`issue-assign-violations.py`・`issue-comment-format-violations.py`、
`plugins/harness-core/skills/arena/scripts/check-candidates.py`）と Node（`plugins/harness-core/skills/verify-storybook/scripts/*.mjs`・`plugins/harness-core/hooks/lib/code-style-violations.cjs`・`plugins/harness-core/library/typescript/githooks/*.cjs`）は
判定表を通して振る舞いを見るだけで、構文・lint は見ていない。アプリケーションのソースが
入ったら、その言語の型チェック・lint・テストを `pre-push` へ足す
（`rules/coding/coding.md`「規約の適用範囲」により、ハーネス自身のツールのコードも規約の対象）。

### 検査が落ちたとき

`pre-push` と `run-case-tables.sh` は、検査が落ちても残りを走らせ、最後に `pre-push: 落ちた検査` の見出しで落ちた検査の名前を標準エラーへ並べ、exit 1 で終わる。
`pre-push` の一覧には、`run-case-tables.sh` の中で落ちた判定表も `判定表: <判定表の名前>` で並ぶ。

- 最初に走らせる 2 本（`inherited-git-env-cases.sh`・`missing-temp-dir-cases.sh`）が落ちたときだけは、残りの判定表を走らせない（理由は `run-case-tables.sh` のコメント）。一覧の名前に「（ここで止めたので、残りは走らせていない）」が付き、`pre-push` は判定表の後の検査へ進む。この 2 本はどのまとまりでも最初に走るので、壊れると CI では判定表のジョブがすべて赤くなる
- `run-case-tables.sh` が自分の一覧を出す前に落ちたときは、`pre-push` の一覧に「判定表（落ちた検査の一覧を出す前に終わった）」と出る
- `lint-shell-scripts.sh` は 1 つの検査として数える。どのファイルで落ちたかは、その検査の出力を見る

### 道具が無いとき

`shellcheck` / `python3` / `jq` / `claude` が無い環境では、それを使う検査だけを飛ばして通す。
検査できないことを理由に push を止めても検査の質は上がらないため。

`PRE_PUSH_REQUIRE_ALL=1` を付けると、飛ばした検査を残したまま exit 0 で終わらない（未設定・空・`0` は付けないときと同じで、ほかの値は exit 2）。

- `pre-push` が道具や `origin/main` の欠けで検査を飛ばしたときは、残りの検査も走らせ、飛ばした検査と理由の一覧を標準エラーに出して exit 1 で終わる
- 判定表には `CI=true` を渡すので、道具やロケールの欠けで飛ばす行は NG になる。その判定表は飛ばした検査の一覧ではなく、落ちた検査の一覧に出る（欠けたものは NG の行に出る）。python3 と jq があって shellcheck が無いときは、両方の一覧に出る

CI（`.github/workflows/lint.yml` の `shellcheck` ジョブ）は shellcheck を飛ばさない。shellcheck が無ければ「道具の版」のステップで落ちる（`lint-shell-scripts.sh` も引数無しでは 127 で落ちる）。
手元の POSIX ロケール（`LC_ALL=C` など）では、日本語を含む行に指摘があると shellcheck が `commitBuffer` の誤りで exit 2 になり、指摘の中身が出ない。中身は `LC_ALL=C.UTF-8` を付けて走らせ直すと出る（`shellcheck` ジョブはこのロケールで走らせる）。スクリプト側でロケールを固定しないのは、`C.UTF-8` が無い環境があるため。

同じ lint.yml の `manifest` ジョブは、版を固定した `claude` でマニフェストの検査を飛ばさずに走らせる。手元の `pre-push` は入っている版の `claude` を使うので、結果が食い違うことがある。
`marketplace.json` の `source` が無いパスを指していても、`.` の検査は通る。

CI（`.github/workflows/case-tables.yml`）は判定表（`run-case-tables.sh` が走らせるものと `issue-flow-kind-real-gh-cases.sh`）を飛ばさない。
`run-case-tables.sh` のまとまりごとにジョブを分け、道具はそのジョブの表が使うものだけを入れて確かめる。
道具が無ければ「道具の版」のステップで落ち、判定表が道具やロケールの欠けで飛ばす行（作れなかったロケールの行・code-style の表・`code-style-typescript7-cases.sh` の表（python3・node・`typescript`・`typescript7` が無いとき）・`added-code-style-violations-cases.sh` の表（node か typescript が無いとき）・`scaffold-cases.sh` のコード規約の行（同じ）・`added-code-style-violations-cases.sh` の 7.1.2 の行（`typescript7` が無いとき）・`post-edit-rust-cases.sh` の表（cargo・clippy・rustfmt・jq が無いとき）・`lints-inheritance-cases.sh` の表（cargo・jq が無いとき）・`diff-line-mutations-cases.sh` の cargo を使う行（cargo・cargo-mutants が無いとき）・`lint-level-attributes-cases.sh` の UTF-8 のロケールの行・`lint-shell-scripts-cases.sh` の shellcheck の有るケース・`verify-storybook-cases.sh` の Chrome・`WebSocket` を要る行と root で Chrome が起動しない行と表全体（node が無いとき））は `CI` が空でなければ skip ではなく NG になる（`case-table.sh` の `report_unrunnable`。`PRE_PUSH_REQUIRE_ALL=1` の `pre-push` もこれを使う）。
`code-style` のジョブは、`typescript` を 7.1.2 にして `code-style-cases.sh` をもう一度走らせる。

版の上げ忘れの検査は、`jq` か、比べる相手の `origin/main` がこの環境に無いときに飛ばす（python3 の有無は見ない）。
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
PRE_PUSH_REQUIRE_ALL=1 bash harness/githooks/pre-push   # 道具の欠けなどで飛ばした検査があれば落とす
```

`core.hooksPath` を設定したうえで push すると、失敗した検査の出力がそのまま出て
push が中止される。落ちた検査の名前は、最後の一覧で見る（「検査が落ちたとき」）。

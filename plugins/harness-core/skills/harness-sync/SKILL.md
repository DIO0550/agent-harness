---
name: harness-sync
description: "harness-init で書き出したリポジトリへ、その後に変わったプラグインのライブラリ(規範・判例)とテンプレートを取り込む。harness/scaffold.json の記録と今の生成物・今の対象を突き合わせ、対象側の変更の有無ごとに差分を見せて、人が選んだものだけを書く。上書きはしない。「ハーネスを更新して」「harness-sync」「ライブラリの更新を取り込んで」といった依頼で、人が /harness-sync で起動する。まだハーネスが入っていないリポジトリには使わない(harness-init を使う)。"
disable-model-invocation: true
---

# ハーネスの更新を取り込む

対象リポジトリに `harness/flow/harness-sync.md` があれば先に読み、そこが足す・置き換える手順に従う。食い違えば `harness/flow/` が勝つ(決まりと理由は `${CLAUDE_PLUGIN_ROOT}/README.md`)。

決まった部分(区分・差分・書き出し・記録の更新)は `${CLAUDE_PLUGIN_ROOT}/scaffold/scaffold.py` の
`sync-plan` / `sync-diff` / `sync-apply` が持つ。**このスキルが持つのは、差分を見せて人に選んでもらうこと・
一度走らせて確かめることだけ。** スクリプトの出力と `harness/scaffold.json` を手で書き換えない。

**対象のファイルを上書きしない。** 書くのは、ライブラリだけが変わったパスと足されたパスのうち人が `take` を選んだものだけ。

各手順のコマンドは、対象リポジトリのルートで**それぞれ単独の Bash 呼び出しとして**走らせる。手順の間で受け渡す
ファイル(`plan.json` / `choices.json` / 取り出した古い版)は固定の作業ディレクトリ `.git/harness-sync/` に置く
(作業ツリーの外なので `git status` に出ない)。

---

## Step 0: 前提を確かめる

```bash
test -f "${CLAUDE_PLUGIN_ROOT}/scaffold/scaffold.py" && echo ok
```

`ok` が出なければ止まる(`${CLAUDE_PLUGIN_ROOT}` が置き換わっていない・プラグインが古い)。

## Step 1: 作業ツリーが clean か

```bash
test "$(git rev-parse --show-toplevel)" = "$(pwd -P)" && test -d .git && echo root-ok
git status --porcelain
```

`root-ok` が出なければ止まる。`git status` の出力があれば止まり、commit か stash を人に頼む。
取り込んだものと元からあった変更が混ざると、人が差分を確かめられない。

## Step 2: 区分する

```bash
mkdir -p .git/harness-sync
python3 "${CLAUDE_PLUGIN_ROOT}/scaffold/scaffold.py" sync-plan . >.git/harness-sync/plan.json; echo "exit=$?"
cat .git/harness-sync/plan.json
```

- exit 2: 標準エラーの理由を人に伝えて止まる。`harness/scaffold.json` が無いならハーネスが入っていない(`harness-init` を使う)。
  キーが無いと出たら、記録が harness-sync より前の `harness-init` のもので、取り込みの元にできない
- `actions` が空: 「取り込むものは無い」と渡して止まる(`recorded_commit` と `current_commit` が違っても、
  ライブラリとテンプレートが生成物を変えていなければ空になる)
- `actions` が `converged` だけ: 下の雛形を書き出した後、人に聞かずに Step 6 へ進む(記録だけを進める)

選択の雛形を書き出す。`generated` は人が見る差分の生成物の sha256 で、**書き写さない・書き換えない**。

```bash
python3 -I -c 'import json, sys; plan = json.load(open(sys.argv[1], encoding="utf-8")); open(sys.argv[2], "w", encoding="utf-8").write(json.dumps(plan["choices_template"], ensure_ascii=False, indent=2) + "\n")' .git/harness-sync/plan.json .git/harness-sync/choices.json
```

| action | 意味 | 選べるもの |
| --- | --- | --- |
| `upstream-changed` | ライブラリ・テンプレートだけが変わった(対象は前に書き出したまま) | `take`(新しい生成物で置き換える)/ `keep` |
| `added` | ライブラリ・テンプレートに足され、対象に無い | `take`(書く)/ `keep`(書かない) |
| `removed` | ライブラリ・テンプレートから消えた。reason `local-changed` は対象が変わっている | `take`(消す)/ `keep`(残す)。`local-changed` は `keep` だけ |
| `both-changed` | 両方が違う中身に変えた。reason は `deleted-locally`(対象で消した)/ `not-regular`(対象が通常ファイル・symlink でない、または親が symlink)/ `unrecorded`(前の記録に無いパスに対象のファイルがある) | `keep` だけ |
| `converged` | 両方が同じ中身に変えた・両方で消えた | 選ばない(記録だけ進む) |

## Step 3: 古い版を取り出す(`both-changed` か、`removed` の `local-changed` があるときだけ)

`both-changed` か、`removed` の `local-changed` があり、`recorded_commit` が `null` でなければ、前に書き出した版のプラグインを取り出す。
`both-changed` はライブラリの変更だけを、置き場が変わった規約の `local-changed`(Step 7 の末尾)は対象の変更だけを、もう一方の変更と混ぜずに見せるため。`<source_url>` と `<recorded_commit>` は `plan.json` の値をそのまま使う。

```bash
rm -rf .git/harness-sync/base && git init -q .git/harness-sync/base
```

```bash
git -C .git/harness-sync/base fetch -q --depth 1 "<source_url>" "<recorded_commit>"
```

```bash
git -C .git/harness-sync/base checkout -q FETCH_HEAD
```

どれかが失敗したら(ネットワークが無い・ローカルにしか無い commit から書き出した)、古い版なしで Step 4 へ進み、
`both-changed` は対象と新しい生成物の 2 者の差分になることを人に伝える(`local-changed` の見せ方は Step 7 の末尾)。

## Step 4: 差分を見せる

```bash
python3 "${CLAUDE_PLUGIN_ROOT}/scaffold/scaffold.py" sync-diff . --choices .git/harness-sync/choices.json --base-plugin .git/harness-sync/base/plugins/harness-core
```

Step 3 を行わなかった・失敗したときは `--base-plugin` を外す。各パスは `# <パス>: <action>` の見出しの後に差分が続く。

- `upstream-changed` / `added` / `removed`: `a/`(対象)→ `b/`(新しい生成物)
- `both-changed`: 古い版から作り直した生成物が記録と合えば `base/`(前に書き出した生成物)→ `new/`(新しい生成物)で、
  ライブラリの変更だけが出る。出せないときは理由の行(`base-unavailable: <理由>` / `base-unverified: <理由>`)と `a/` → `b/`
- exit 2 で「plan の後に生成物が変わった」: プラグインかライブラリが Step 2 の後に変わった。Step 2 からやり直す

`base-unverified` は、記録した commit の版から作り直しても記録の sha256 にならなかった(書き出した時点のプラグインの
作業ツリーが commit されていない変更を持っていた、など)ことを示す。

## Step 5: 選んでもらう(1 回にまとめる)

差分を貼り、`choices.json` のパスごとに選べるもの(Step 2 の表)から 1 つを 1 つのメッセージで聞く。
差分がワークフローの `permissions:` を広げるなら、メッセージの先頭に、どのジョブに何の権限が増え、何に使うかを 1 行で書く。

`keep` しか選べないパス(`both-changed` と `removed` の `local-changed`)は、次の 2 つを並べて聞く。

- **手で合わせてから `keep`**: 取り込みたいなら、人の指示でエージェントが対象を手で直し、その後 `keep` を選ぶ。
  新しい生成物と同じ中身にすれば、`sync-apply` の区分し直しで `converged` になる
- **今回は取り込みを走らせない**: 決めずに止める。記録は変わらず、次の `/harness-sync` にもう一度出る

どちらの場合も、**`keep` を選ぶとその版の変更は次の sync に出ない(ライブラリがまた変わるまで出ない)** ことを 1 文で伝える。

規約の置き場が変わった版では、古いパスの `removed` と新しいパスの `added` が対で出る(`rules/<スタック>.md` と `rules/<スタック>/<スタック>.md` など)。
片方だけを `take` にすると規約が消えるか二重に読み込まれるので、対と、新しいパスと同じフォルダの `case-law.md` をまとめ、上の 2 つの代わりに次の 3 つを並べて聞く。

- **取り込む**: `added` はすべて `take`。`removed` は reason が無ければ `take`、`local-changed` なら `keep` にし、Step 7 の末尾の手順で手で移す
- **今回は取り込みを走らせない**: 後で移すならこれを選ぶ。記録は変わらず、次の `/harness-sync` に同じ対がもう一度出る
- **古い置き場のまま残す**: すべて `keep`。以後この規約の更新は `take` で入らない(古いパスは二度と出ず、新しいパスはライブラリが変わっても
  `both-changed` の `deleted-locally` になる)。これを人に伝えてから選んでもらう

答えを受けたら、`choices.json` の各 `"choice": null` を `"take"` / `"keep"` に置き換える(Edit で値だけを変える。
キーと `generated` は触らない)。

## Step 6: ブランチを切る

保護ブランチ(`main` など)の上なら `harness-sync` 用のブランチを切る。

## Step 7: 取り込む

```bash
python3 "${CLAUDE_PLUGIN_ROOT}/scaffold/scaffold.py" sync-apply . --choices .git/harness-sync/choices.json
```

`sync-apply` は書く直前に区分し直し、選択をすべて確かめてから書く。確かめで外れたら何も書かずに exit 2。

- 「選択が無い」「選べない」「区分の付いていないパスへの選択」: 区分が Step 2 の後に変わった(対象やライブラリが変わった)かもしれない。
  `choices.json` をエージェントが直さず、Step 2 からやり直して人に見せ直す
- 「plan の後に生成物が変わった」: Step 2 からやり直す
- 「書き出しの途中で失敗」: 人に渡す。`scaffold.json` は前のままで、書き終えたパスは次の `sync-plan` で `converged` になる。
  原因を直してから Step 2 からやり直す

置き場が変わった規約で、古いパスの `local-changed` を `keep`、新しいパスを `take` にしたら、Step 8 の前に古いパスごとに次を行う。

1. 対象だけの変更を見せる。共通の規約は `<スタック>` を `common` にする

   ```bash
   git diff --no-index ".git/harness-sync/base/plugins/harness-core/library/<スタック>/<古いパス>" "<古いパス>"
   ```

   - `rules/` の外の `case-law/` フォルダにあった古い判例 `<名前>.md` は、`library/common/` の下の `case-law/<名前>.md` と比べる
   - Step 3 で古い版を取り出せなかったら、古いパスと新しいパスを比べ、ライブラリの変更(名指しのパスなど)も混ざることを伝える
2. 人の指示で、その変更を新しいパスへ写す。育てた判例は新しいパスと同じフォルダの `case-law.md` へ写す
3. 古いパスを `git rm` で消す

## Step 8: 一度走らせる

次をすべて走らせ、終了コードと出力の末尾を控える。

```bash
grep -rhoE '[A-Za-z0-9_./$}-]+\.sh' .github/workflows harness/githooks/pre-push | sed 's|^\./||' | grep -E '^(\.github|harness)/' | sort -u | xargs ls
bash harness/githooks/pre-push
bash harness/records/count.sh
bash harness/records/count.sh --ratchet
bash harness/records/count-cases.sh
if [ -f .github/scripts/check-first-stage-tests-cases.sh ]; then bash .github/scripts/check-first-stage-tests-cases.sh; fi
if command -v jq >/dev/null && [ -f .github/scripts/check-pr-closing-issue-cases.sh ]; then bash .github/scripts/check-pr-closing-issue-cases.sh; fi
if command -v jq >/dev/null && [ -f .github/scripts/comment-duplicate-issue-pr-cases.sh ]; then bash .github/scripts/comment-duplicate-issue-pr-cases.sh; fi
```

1 行目は、ワークフローと `pre-push` が呼ぶスクリプトが対象にあるかを見る(手で合わせた分も含む)。無いと出たスクリプトは、
`${CLAUDE_PLUGIN_ROOT}/scaffold/templates/` の同じパスから写すか、呼び出しを外すかを人に選んでもらう。
スクリプトが 1 件も出なければ(代わりにカレントの一覧が出る)、確かめられていない。

`--ratchet` が exit 1 で落ちたら、出力の `<行数> / <上限> 行` の大小で分ける。どちらでも `always-loaded-cap` は sync が書き換えない。
exit 2 (上限が無い・整数でない、`paths:` を持つ規約が `.claude/rules` から読めない、など行数と上限が出ない)なら、標準エラーの理由をそのまま人に渡す。

- 行数が上限より大きい(取り込んだ規約で常時ロードの行が増えた): `always-loaded-cap` を上げない(上げない決まり)。
  同じ行数を削るか、その取り込みをやめるか(`git checkout` で戻して Step 2 からやり直し、`keep` を選ぶ)を人に渡す
- 行数が上限より小さい(取り込んだ規約で常時ロードの行が減った): 下げる値(出力の行数)を控え、Step 9 の 5 で渡す

`rules/process/dependencies.md` が Step 2 で `added` に出た回は、`take`・`keep` のどちらを選んでも、
[依存の公開からの期間](../harness-init/release-age.md)の手順で道具ごとの判定を控える。

次のどちらかに当たる回は、どれを選んでも、
[GitHub Actions の許可の設定](../harness-init/actions-policy.md)の「公開か非公開かを見る」から始めて「止まりうるものを調べる」までを走らせ、結果を控える。設定は変えない。

- `rules/process/github-actions.md` が Step 2 で `added` に出た
- `.github/workflows/stack-checks.yml` が Step 2 の `actions` に出て、新しい生成物に公式以外の `uses:` がある

`.github/workflows/stack-checks.yml` が Step 2 の `actions` に出て、新しい生成物に npm・pnpm・yarn・bun の検査が入る回は、
[`harness-init` の Step 3](../harness-init/SKILL.md) の「npm・pnpm・yarn・bun の検査は」の項に照らし、ルートの lockfile、パッケージマネージャの版、
ルートの lockfile で依存が入らない package の検査を見て、CI で落ちるものを控える。

`rules/typescript/typescript.md` が Step 2 の `actions` に出た回は(`added` だけでなく `upstream-changed` や `both-changed` でも。既に入っているリポジトリには、この節が変更として届くため)、どれを選んでも、
[worktree のテストを拾わない設定](../harness-init/worktree-tests.md)の「判定する」で、ランナーごとの判定を控える。

`harness/githooks/typescript/*.cjs` が Step 2 で `added` に出た回は、`harness-init` スキルの「検査を走らせる」にある、
`.cjs` を ESLint・Prettier・Biome・`checkJs` の対象から外すかと、生成したコード・取り込んだコードの印の 2 つを見て、結果を控える。設定は変えない。

## Step 9: 渡す

次を 1 つのメッセージで渡す。commit と PR は `commit` / `pull-request` スキルで行う(人が頼んだとき)。

1. `sync-apply` の `applied` を action と選択ごとにまとめた一覧
2. `keep` を選んだパス(その版の変更は、ライブラリがまた変わるまで出ない)
3. `both-changed` と、置き場が変わった規約の `local-changed` を古い版との差分で見せられたか。見せられなかったならその理由(取り出しの失敗・`base-unverified`)
4. Step 8 の各コマンドの終了コード
5. `--ratchet` が上限を下回って落ちたなら、今の上限と下げる値(出力の行数)と、人が `harness/records/always-loaded-cap` を下げてから `bash harness/githooks/pre-push` を走らせ直すこと
6. Step 8 で道具ごとの判定を控えたなら、[依存の公開からの期間](../harness-init/release-age.md)の「渡す」に書いたもの
7. Step 8 で止まりうるものを調べたなら、[GitHub Actions の許可の設定](../harness-init/actions-policy.md)の「渡す」に書いたもの(結果と、人が流すコマンド)。`stack-checks.yml` に公式以外の `uses:` があるなら、設定は push の前に人が済ませる
8. Step 8 でランナーごとの判定を控えたなら、[worktree のテストを拾わない設定](../harness-init/worktree-tests.md)の「渡す」に書いたもの
9. Step 8 で npm・pnpm・yarn・bun の検査を見たなら、CI で落ちるものと、`harness-init` の Step 3 にある直し方。検査コマンドを替えるか外すなら、`harness/scaffold.json` は書き換えず、`stack-checks.yml` と `harness/githooks/pre-push` を手で直す
10. Step 8 で `.cjs` を lint・整形の対象から外すかを見たなら、外すかの選択と、生成したコード・取り込んだコードの印の付け方

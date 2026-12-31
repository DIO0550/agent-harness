# どちらのリポジトリへ置くか

`SKILL.md` の Step 2 で層を選んだら、置く前に読む。Step 3 で縮める・消すときも同じ。

## 選び方

`rules` の層なら、先に `rules/process/rule-upkeep.md`「規範と判例を分ける」で分ける。判例は対象リポジトリの `rules/<観点>/case-law.md` に置く。
それ以外は、次の問いで決める。

**対象リポジトリに固有の構成・固有名・段取りを外しても、同じ失敗を防げるか。**

| 答え | 置く先 |
| --- | --- |
| 防げる | agent-harness(固有の部分を外して書く) |
| 防げない | 対象リポジトリ |
| 決めきれない | 対象リポジトリ。別のリポジトリでも再発したら agent-harness へ移し、届いた後に対象の側を消す |

- 同じ内容を両方に置かない。一般の部分と固有の部分があるなら分ける
- linter の設定は agent-harness が配っていないので、一般のものでも対象リポジトリに置く。全リポジトリに要るなら、`library/<スタック>/rules/` に「〜で設定する」と書く分を agent-harness へ出す(設定と指示は別のもので、両方に置くことに当たらない)。この分は待ち Issue を立てず、`対策済` は対象リポジトリに設定を入れる PR でだけ書く
- 分類などの語彙表(`${CLAUDE_PLUGIN_ROOT}/skills/harness-record/templates/record.md`)は agent-harness にだけある。固有名に依る亜種は新しい語彙に割らず、旧タグに残して `形の名前` で分ける

## 層ごとの置き場所

| 層 | agent-harness(`plugins/harness-core/` の下) | 対象リポジトリ |
| --- | --- | --- |
| `hook` | スタックの push 前検査は `library/<スタック>/githooks/`、書き出す CI と pre-push は `scaffold/templates/`、セッション中のフックは `hooks/` | linter の設定・`harness/githooks/`・`.github/workflows/`・`.claude/settings.json` の `hooks` |
| `skill` | `skills/` | `.claude/skills/` |
| `観点` | スキルの手順・`agents/`・`skills/implementation-flow/scripts/reviewer-conditions.txt` | スキルの手順は `harness/flow/<スキル名>.md`、エージェントを呼ぶ条件は `harness/flow/reviewer-conditions.txt`。エージェントの観点は、`harness/flow/implementation-flow.md` に、どのエージェントへ渡すプロンプトに何を足すかを書く |
| `rules` | 全スタック共通は `library/common/rules/`(agent-harness の `rules/` も同じ PR で同じ中身にする)、スタックのものは `library/<スタック>/rules/` | `rules/` の別のファイル。`paths:` を付け、合うファイルを触ったときだけ読ませる。付けられないなら `AGENTS.md` に `@` の行を足し、同量を削る |

`harness-init` が書き出したファイル(`rules/`・`AGENTS.md`・`harness/githooks/pre-push` など)を直すと、`harness-sync` がその後の更新を取り込めず、手で合わせることになる。別のファイルに置けるものは分ける。

記録に書く `層=` は、どちらに置いても表の左端の語。2b の「同じ層」も、置いたリポジトリが違っても同じと数える。

## agent-harness へ置くとき

対象リポジトリのセッションから見える `${CLAUDE_PLUGIN_ROOT}` は入れた写しなので、書き換えない。

1. 対象リポジトリに、分類ごとに 1 件の待ち Issue を立てる(`SKILL.md` Step 4 の Issue とは別)。数えた結果・分岐・層を選んだ理由と、`implementation-flow` に通さない行と、次の 1 行を書く。
   URL は、まだ無ければ `未提出` と書き、出したら書き換える

   ```text
   agent-harness 待ち: `<分類>` <agent-harness の Issue か PR の URL>
   ```

2. agent-harness に出す Issue の下書きを、待ち Issue とは別に作って人に見せる。何が何回起きたか・層・入れる文か検査・上の層にしなかった理由を書く。
   **agent-harness は公開なので、対象リポジトリの名前・コード・固有名・リンクを書かない**
3. 了承を得たら agent-harness に Issue と PR を出す。Issue には `implementation-flow` に通さない行、PR には `Closes` を書き、`plugin.json` の版を上げる(agent-harness の `README.md`「プラグインを変えたら版を上げる」)。
   `rules/` へ足した分の同量を削るのも、agent-harness にある下の層の記述を縮めるのも、この PR
   人がいない・agent-harness に書き込めないなら、下書きを待ち Issue の本文に足して止まる
4. 届くまで待ち Issue は open のままにする。次の回からは、Step 2 の頭で引いた待ち Issue ごとに、次で決める

   | 状態 | すること |
   | --- | --- |
   | 届いた | 5 で締める |
   | `未提出` | 2 から続ける |
   | agent-harness の Issue・PR が採られずに閉じた | 待ち Issue に理由を書いて閉じ、対象リポジトリへの介入を選び直す |
   | マージ済みだが届いていない | プラグインの更新(`library/`・`scaffold/templates/` なら `/harness-sync` も)を人に頼み、その分類は飛ばす |
   | まだ open | その分類を飛ばす(重ねて介入しない) |

5. 届いたら、待ち Issue を閉じる PR を対象リポジトリに出し、`対策済` の行を足す。番号はこの PR の番号(agent-harness の PR の番号ではない)。
   2c で旧タグを締める行だけは、この時点で最後に出た記録の番号。対象リポジトリにある下の層の記述を縮めるのもこの PR

**「届いた」は、対象リポジトリに中身が入ったのを見て確かめた状態。** 確かめる前に `対策済` を書くと、まだ防げない間の指摘が介入後の再発に数えられる。

- スキル・エージェント・フック: プラグインを更新した後のセッションで、`${CLAUDE_PLUGIN_ROOT}` の下に入っている
- `library/`・`scaffold/templates/`: さらに `/harness-sync` で取り込み、対象のファイルに入っている。`both-changed` は自動で入らないので手で合わせる
- 取り込まないと決めたら、待ち Issue に理由を書いて閉じ、対象リポジトリへの介入を選び直す

## 対象リポジトリが agent-harness のとき

ルートに `plugins/harness-core/` があれば agent-harness 自身。選び方は同じで、左の列は作業ツリーを直す。
待ち Issue は立てず、1 本の PR で `対策済` まで書く。agent-harness だけの事情は `harness/flow/`・`harness/githooks/` に置く。

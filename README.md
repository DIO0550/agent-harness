# agent-harness

AI エージェントに実装させるための**ハーネス**（規約・進め方・検証の観点・強制する仕組み）。

[design-composer](https://github.com/DIO0550/design-composer) で育てたハーネスから、
**言語・スタックに依らない仕組みだけ**を取り出したもの。

**このリポジトリ自身は `AGENTS.md` / `CLAUDE.md` を持たない。** 他のリポジトリと合わせて
使う前提で、常時ロードの入口は**取り込む側**が持つ。ここが配るのは `rules/` 以下の規範と、
進め方（スキル・エージェント・フック）を入れた `harness-core` プラグインだけ。

## 使い方

### 進め方（プラグイン）

このリポジトリはそのまま Claude Code のマーケットプレイスになっている。取り込む側のセッションで
追加して、`harness-core` を有効にする。

```text
/plugin marketplace add DIO0550/agent-harness
/plugin install harness-core@agent-harness
```

チームで共有するなら、取り込む側の `.claude/settings.json` に書いておく。

```json
{
  "extraKnownMarketplaces": {
    "agent-harness": {
      "source": { "source": "github", "repo": "DIO0550/agent-harness" }
    }
  },
  "enabledPlugins": {
    "harness-core@agent-harness": true
  }
}
```

スキルは素の名前（`implementation-flow`）でも `harness-core:implementation-flow` でも起動でき、
エージェントは `harness-core:<名前>`（`harness-core:planner` など）で起動する。中身と、取り込む側に
要るものは [`plugins/harness-core/README.md`](plugins/harness-core/README.md)。

### 規範（`rules/`）

このリポジトリをクローンし、取り込む側の `AGENTS.md` / `CLAUDE.md` から `rules/` を
`@` import する。

```markdown
## 規約一覧(常時ロード)

- @agent-harness/rules/process.md — 規範と判例の分け方・実装の進め方・タスクの分割・Issue の閉じ方・規約の更新
- @agent-harness/rules/coding.md — イミュータブル・関数のシグネチャ・コメント(doc と Why / Why not)・規約の適用範囲
- @agent-harness/rules/naming.md — 命名(名前と実体の一致・汎用語の禁止・ファイル名)
- @agent-harness/rules/testing.md — テスト配置・テストの書き方(ネスト禁止)
```

`@` import のパスは、クローンした場所に合わせて読み替える（上の例は取り込む側の
リポジトリ直下へ `agent-harness/` として置いた場合）。

`harness/` `.github/` の中身は**このリポジトリのルート基準の相対パス**で互いを
参照している。クローンした位置をルートとして扱うこと。

agent-harness 自身の開発セッションでは、`.claude/settings.json` がこのリポジトリ（`./`）を
マーケットプレイスとして登録し、`harness-core` を有効にする。取り込む側と同じくプラグインから効く。

```bash
bash harness/githooks/set-hooks-path.sh   # push 前検査を配線する（クローン後に 1 度）
bash harness/githooks/pre-push            # 検査をその場で走らせる
echo hook-canary                          # フックが発火する環境かを確かめる（deny されれば発火）
```

## 何が入っているか

| 置き場所 | 中身 |
| --- | --- |
| [`rules/`](rules/) | 規範。取り込む側が常時ロードする（合計 900 行が上限） |
| [`harness/case-law/`](harness/case-law/) | 判例。常時ロードしない。迷ったとき・指摘を受けたときだけ読む |
| [`harness/records/`](harness/records/) | マージ後の評価記録。`count.sh` が分類ごとの再発数を数える |
| [`harness/githooks/`](harness/githooks/) | 実行環境に依存しない push 前検査（層 2） |
| [`.claude-plugin/marketplace.json`](.claude-plugin/marketplace.json) | マーケットプレイスの定義（`harness-core` を載せる） |
| [`plugins/harness-core/skills/`](plugins/harness-core/skills/) | 進め方（`implementation-flow` / `harness-record` / `harness-growth` / `claim-verification` / `commit` / `pull-request`）。`commit` / `pull-request` が読むテンプレートは `.claude/.commit-template.yml` / `.claude/.pr-template.yml` |
| [`plugins/harness-core/agents/`](plugins/harness-core/agents/) | 計画・実装・調査の担い手（`planner` / `implementer` / `investigator`）と検証の観点（`plan-reviewer` / `implementation-reviewer` / `investigation-reviewer` / `harness-counter`） |
| [`plugins/harness-core/hooks/`](plugins/harness-core/hooks/) | セッション中に効くフック（層 3）。配線は `hooks/hooks.json` |
| [`.github/`](.github/) | 無条件に効く検査（層 1）と、Epic・実装・バグ・調査の Issue テンプレート |

## 仕組み

**指摘を数えて、効く層へ上げる。**

1. 実装は `implementation-flow` の 8 フェーズで進む（`planner` の計画 → `plan-reviewer` →
   `implementer` の実装 → `implementation-reviewer` → PR）。親セッションは振り分けと採否と記録を
   行う指示役で、自分ではファイルを編集しない。作業の種類は Issue の `flow:*` ラベルで決まり
   (`flow:feature` / `flow:bugfix` / `flow:refactor` / `flow:investigation`)、種類ごとの手順が
   フェーズに足される
2. マージのたびに `harness-record` が指摘・CI 失敗・手戻りを分類タグ付きで
   `harness/records/` に 1 ファイル残す
3. `harness-growth` が `count.sh` で「**最後の介入以降の再発数**」を数え、再発していれば
   強制力の強い層（CI → git hooks → スキル → 観点 → `rules/`）へ介入する。
   同じ層で再発したら層を 1 つ上げる

強制力の序列と、CI でも git でも代替できないものの一覧は
[`plugins/harness-core/hooks/README.md`](plugins/harness-core/hooks/README.md)「強制力の序列」。

## よく使うコマンド

```bash
bash harness/records/count.sh             # 分類ごとの再発数を数える
bash harness/records/count.sh --shrink    # 縮める候補を出す（harness-growth の Step 3）
wc -l rules/*.md                          # 常時ロードの行数（上限 900）
bash plugins/harness-core/hooks/lib/canary-cases.sh    # カナリアの判定表
bash plugins/harness-core/hooks/lib/run-without-install-cases.sh   # 取ってきて即実行するコマンドの判定表
bash plugins/harness-core/hooks/lib/verification-agent-cases.sh    # 実行中フラグの判定表
bash plugins/harness-core/hooks/lib/parent-session-edit-cases.sh   # 親セッションの編集の拒否の判定表
bash plugins/harness-core/hooks/lib/issue-flow-kind-cases.sh       # Issue の作業の種類の判定表
bash plugins/harness-core/hooks/lib/git-add-all-cases.sh           # git add -A の拒否の判定表
bash plugins/harness-core/hooks/lib/commit-md-heading-cases.sh     # コミット本文の行頭 # の拒否の判定表
bash plugins/harness-core/hooks/lib/protected-branch-edit-cases.sh # 保護ブランチの編集の拒否の判定表
bash plugins/harness-core/hooks/lib/hooks-wiring-cases.sh # プラグインのフックの配線の判定表
claude plugin validate --strict . && claude plugin validate --strict plugins/harness-core  # マニフェストの検査
bash .github/scripts/check-pr-closing-issue-cases.sh  # 閉じる Issue の検査の判定表
```

## 移植元から持ってこなかったもの

このリポジトリにはまだ対象が無いため、次は入っていない。使う側のスタックが決まったら足す。

- `rules/architecture.md`（フォルダ構成・依存方向）/ `rules/hooks.md`・`rules/components.md`（React）/
  `rules/ui-verification.md`（Storybook・Playwright）
- TypeScript / pnpm 前提の検査フック（lint・typecheck・doc コメント・テスト規約・import 規約）と、
  それを走らせる CI
- design-composer の評価記録 117 本（判例だけを持ってきている。再発数はこのリポジトリの
  最初のマージから数え直す）
- `harness/evals/`（常時ロードの記述を削ったときの回答を比べる実験）。課題と採点が TypeScript の
  テスト配置・命名と、移植元のテスト規約スキャン・固定コミットに結びついている。手法を使うなら、
  取り込む側の規約に合わせて課題と採点器から作り直す

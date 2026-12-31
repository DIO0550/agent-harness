# agent-harness

AI エージェントに実装させるための**ハーネス**（規約・進め方・検証の観点・強制する仕組み）。

[design-composer](https://github.com/DIO0550/design-composer) で育てたハーネスから、
**言語・スタックに依らない仕組みだけ**を取り出したもの。

ここが配るのは、進め方（スキル・エージェント・フック）と、新しいリポジトリへ規範・判例・検査の
骨組みを書き出す `harness-init` を入れた `harness-core` プラグイン。このリポジトリ自身の
`AGENTS.md`（`CLAUDE.md` はその symlink）も、`harness-init` の書き出しを自分自身に当てて作った。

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

中身・スキルとエージェントの起動のしかた・取り込む側に要るものは
[`plugins/harness-core/README.md`](plugins/harness-core/README.md)。

### 新しいリポジトリへ入れる（`harness-init`）

プラグインを有効にしたセッションで `/harness-init` を実行する。スタック・パッケージマネージャ・検査
コマンドを調べ（`plugins/harness-core/scaffold/detect.py`）、コードから分からないこと（何を作るかの 1 行・
曖昧な点）だけを聞いて、次を書き出す（`plugins/harness-core/scaffold/scaffold.py`）。既存のファイルは
上書きせず、食い違うものは差分を見せて人に選んでもらう。

- `AGENTS.md`（`CLAUDE.md` はその symlink）— 規約一覧の `@rules/` の import と、検査コマンド
- `rules/`（共通は `rules/<観点>/`、スタックの規約は `rules/<スタック>/` に、規範と判例の空の枠 `case-law.md` を並べる）・`harness/records/`（`count.sh` と `always-loaded-cap`）
- `harness/githooks/pre-push`・`.github/`（CI・Issue テンプレート）・`.claude/settings.json`（プラグインの有効化）・`.claude/rules`（`rules/` への symlink。`paths:` 付きの規約を読み込ませる）

書き出したあと、配線・push 前検査・常時ロードの上限を一度走らせて確かめてから渡す。手順は
[`plugins/harness-core/skills/harness-init/SKILL.md`](plugins/harness-core/skills/harness-init/SKILL.md)。

### 入れたリポジトリへ更新を取り込む（`harness-sync`）

プラグインを更新した後、`/harness-init` で入れたリポジトリで `/harness-sync` を実行する。`harness/scaffold.json` の記録から
生成をやり直し、ライブラリ・テンプレートが変えたファイルを対象側の変更の有無で分けて差分を見せ、人が選んだものだけを書く。
対象のファイルは上書きしない。手順は
[`plugins/harness-core/skills/harness-sync/SKILL.md`](plugins/harness-core/skills/harness-sync/SKILL.md)。

agent-harness 自身の開発セッションでは、`.claude/settings.json` がこのリポジトリ（`./`）を
マーケットプレイスとして登録し、`harness-core` を有効にする。取り込む側と同じくプラグインから効く。

```bash
bash harness/githooks/set-hooks-path.sh   # push 前検査を配線する（harness-core のフックが効かない環境で、クローン後に 1 度。別の core.hooksPath や .git/hooks のフックは使われなくなる）
bash harness/githooks/pre-push            # 検査をその場で走らせる
echo hook-canary                          # フックが発火する環境かを確かめる（deny されれば発火）
```

### プラグインを変えたら版を上げる

**`plugins/harness-core/` を変える PR は、`plugins/harness-core/.claude-plugin/plugin.json` の `version` を上げる。**
版は plugin.json にだけ書き、`.claude-plugin/marketplace.json` には書かない。

GitHub ソースで入れた利用者の `claude plugin update` は版だけを比べ、同じ版なら新しい commit を入れない。
上げ忘れた変更は、その版を入れ済みの利用者へ届かない。agent-harness 自身の開発セッションはディレクトリソースなので、版に依らず効く。

版は数字 3 つを `.` でつないだ形（`X.Y.Z`）だけで書く（`v`・プレリリース・ビルド・先頭 0 は不可）。0.x の間は major を 0 のまま置き、次で分ける。

- **minor**: 利用者のリポジトリ側で何かが要る・変わる変更 — スキル・エージェント・フックの追加・削除・改名、`scaffold/templates/`・`library/` の書き出し物や `harness/scaffold.json` の形の変更（`/harness-sync` で取り込むものが出る）、[`plugins/harness-core/README.md`](plugins/harness-core/README.md)「対象リポジトリに要るもの」が増える・変わる
- **patch**: それ以外 — スキル・エージェントの文の手直し、フックの判定の修正、判定表・README だけ
- minor を上げたら patch は 0 に戻す。数字を飛ばしてもよい

上げ忘れは [`.github/scripts/check-plugin-version-bump.sh`](.github/scripts/check-plugin-version-bump.sh) が落とす。検査が見るのは
版が大きくなったかだけで、minor と patch のどちらを上げたかは見ない。走る場所は 3 つ。

| 場所 | 比べる相手 |
| --- | --- |
| `harness/githooks/pre-push` | `origin/main` |
| PR の CI（[`plugin-version-bump.yml`](.github/workflows/plugin-version-bump.yml)） | PR の base の先端 |
| main への push の CI（同じワークフロー） | push の前の main の先端 |

変えたかは base との分岐から、版は base の先端と比べる。同じ版へ上げた PR が 2 本とも緑のまま入ると、
main への push の CI が赤くなる。**赤くなったら版を上げる PR を出す。**

## 何が入っているか

| 置き場所 | 中身 |
| --- | --- |
| [`rules/`](rules/) | 規範と判例を観点フォルダ `rules/<観点>/` に並べる。`paths:` の無い規範は `AGENTS.md` から常時、あるものは合うファイルを触ったときに読み込む（上限は `harness/records/always-loaded-cap`。`count.sh --ratchet` が突き合わせる）。判例の `case-law.md` は常時ロードしない |
| [`harness/records/`](harness/records/) | マージ後の評価記録。`count.sh` が分類ごとの再発数を数える |
| [`harness/flow/`](harness/flow/) | スキルの手順に足す・置き換える、agent-harness だけの段取り |
| [`harness/githooks/`](harness/githooks/) | 実行環境に依存しない push 前検査（層 2） |
| [`.claude-plugin/marketplace.json`](.claude-plugin/marketplace.json) | マーケットプレイスの定義（`harness-core` を載せる） |
| [`plugins/harness-core/skills/`](plugins/harness-core/skills/) | 進め方（`implementation-flow` / `harness-record` / `harness-growth` / `harness-init` / `harness-sync` / `claim-verification` / `grill` / `why` / `arena` / `verify-storybook` / `verify-completion` / `commit` / `pull-request`）。`commit` / `pull-request` が読むテンプレートは `.claude/.commit-template.yml` / `.claude/.pr-template.yml` |
| [`plugins/harness-core/agents/`](plugins/harness-core/agents/) | 計画・実装・調査の担い手（`planner` / `implementer` / `investigator`）・方式の試作（`arena-candidate`）・検証の観点（`plan-reviewer` / `comment-reviewer` / `code-reviewer` / `ui-reviewer` / `test-reviewer` / `investigation-reviewer` / `harness-counter`） |
| [`plugins/harness-core/hooks/`](plugins/harness-core/hooks/) | セッション中に効くフック（層 3）。配線は `hooks/hooks.json` |
| [`plugins/harness-core/scaffold/`](plugins/harness-core/scaffold/) / [`library/`](plugins/harness-core/library/) | `harness-init` の検出・書き出しと `harness-sync` の取り込み、テンプレート / スタック別の規範（共通は `library/common/`） |
| [`.github/`](.github/) | 無条件に効く検査（層 1）と、Epic・実装・バグ・調査の Issue テンプレート |

## 仕組み

**指摘を数えて、効く層へ上げる。**

1. 実装は `implementation-flow` の 8 フェーズで進む（`planner` の計画 → `plan-reviewer` →
   `implementer` の実装 → 差分に合う観点別の `*-reviewer` → PR）。親セッションは振り分けと採否と記録を
   行う指示役で、自分ではファイルを編集しない。作業の種類は Issue の `flow:*` ラベルで決まり
   (`flow:feature` / `flow:bugfix` / `flow:perf` / `flow:refactor` / `flow:investigation`)、種類ごとの手順が
   フェーズに足される
2. マージのたびに `harness-record` が指摘・CI 失敗・手戻りを分類タグ付きで
   `harness/records/` に 1 ファイル残す
3. `harness-growth` が `count.sh` で「**最後の介入以降の再発数**」を数え、再発していれば
   強制力の強い層（CI → git hooks → スキル → 観点 → `rules/`）へ介入する。
   別のリポジトリでも効く介入は agent-harness に、そうでないものはそのリポジトリに入れる。
   同じ層で再発したら層を 1 つ上げる

強制力の序列と、CI でも git でも代替できないものの一覧は
[`plugins/harness-core/hooks/README.md`](plugins/harness-core/hooks/README.md)「強制力の序列」。

## よく使うコマンド

```bash
bash harness/records/count.sh             # 分類ごとの再発数を数える
bash harness/records/count.sh --ratchet   # 常時ロード（AGENTS.md と paths の無い rules/）の行数と上限を突き合わせる
HARNESS_CORE_ROOT=plugins/harness-core bash harness/records/count.sh --shrink   # 縮める候補を出す（harness-growth の Step 3）
bash harness/records/count-cases.sh       # 記録の集計の判定表
bash harness/githooks/run-case-tables.sh   # プラグイン・.github/scripts/・harness/githooks/ の判定表（除くものは harness/githooks/README.md「何が走るか」）。引数でまとまりを 1 つだけ走らせられる
claude plugin validate --strict . && claude plugin validate --strict plugins/harness-core  # マニフェストの検査
```

## 移植元から持ってこなかったもの

このリポジトリにはまだ対象が無いため、次は入っていない。使う側のスタックが決まったら足す。

- `rules/architecture.md`（フォルダ構成・依存方向）/ `rules/hooks.md`・`rules/components.md`（React）/
  `rules/ui-verification.md`（Storybook・Playwright）
- TypeScript / pnpm 前提の検査フック（lint・typecheck・doc コメント・テスト規約・import 規約）と、
  それを走らせる CI
- design-composer の評価記録 117 本と判例（再発数・判例はこのリポジトリの
  最初のマージから数え直す）
- `harness/evals/`（常時ロードの記述を削ったときの回答を比べる実験）。課題と採点が TypeScript の
  テスト配置・命名と、移植元のテスト規約スキャン・固定コミットに結びついている。手法を使うなら、
  取り込む側の規約に合わせて課題と採点器から作り直す。試作を比べる `arena.py` だけは `arena` スキルのスクリプトに作り直した

## 写し元

写し元のファイルを個別に追うものを挙げる（写し元が直ったときに追うため）。すべての写しの一覧ではなく、ほかのフック・スキル・エージェントにも design-composer から取り込んだものがある。写し先は `plugins/harness-core/` からの相対パス。

| 写し先 | 写し元 | commit |
| --- | --- | --- |
| `hooks/lib/rust-code-style-violations.py` の字句の分け方 | tightrope の `harness/githooks/lib/rust-tokens.sh` | `c4f157b` |
| 同上 | tightrope の `harness/githooks/lib/rust-lexical.sh` | `5c0efc1` |
| 同じファイルの `SYMBOLS_BEFORE_UNARY` / `KEYWORDS_BEFORE_UNARY` | tightrope の `harness/githooks/lib/chained-conditions.sh` の `symbol_before_unary` / `keyword_before_unary` | `d3a0259` |
| 同じファイルの `SEPARATORS` | tightrope の `harness/githooks/lib/nested-value-if.sh` の `statement_separator` | `5c0efc1` |
| `hooks/lib/lint-suppression-violations.py` の TS / JSX の綴り | design-composer の `.claude/hooks/lib/lint-suppressions.py` の `SUPPRESSION`（`biome-ignore-end`・許可する例外・`@lint-suppress-ok` は写していない） | `4e4680a` |
| `hooks/block-git-add-all.sh` | [d-market-git](https://github.com/DIO0550/d-market-git) の git-workflow-plugin の `no-git-add-all.sh`（design-composer を経て取り込み、止めすぎる形を直した。下の 2 行も同じ） | `1135a0d` |
| `hooks/block-commit-md-heading.sh` | 同じプラグインの `no-commit-md-heading.sh` | `1135a0d` |
| `hooks/block-protected-branch-edit.sh` | 同じプラグインの `branch-protection.sh` | `1135a0d` |
| `hooks/post-edit-rust.sh` | tightrope の `.claude/hooks/post-edit-rust.sh`（判断の形だけ） | 記録が無い |
| `hooks/block-run-without-install.sh` | design-composer の `block-npx.sh`（止める対象を広げた） | 記録が無い |

コードのほかに、次の記述の出どころ。

- `hooks/README.md`「カバー範囲と残る穴」のスラッシュコマンドの実測: [design-composer #1277 のコメント](https://github.com/DIO0550/design-composer/issues/1277#issuecomment-6708032746)
- `hooks/block-git-during-verification-agent.sh` を置いた理由の実例: design-composer の pr-391
- `hooks/post-edit-rust.sh` の timeout の 300 秒: tightrope の `.claude/settings.json` の `post-edit-rust.sh` の timeout に揃えた

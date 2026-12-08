# library

`harness-init` が対象リポジトリの `rules/` へ書き出す規範の集まり。1 つのフォルダが 1 つのスタックを持つ。

## 形式

```
library/<スタック>/
  stack.json            # {"name":"<スタック>","rules":["<スタック>.md"]}
  rules/<スタック>.md
```

- `name` はフォルダ名と同じにする
- `rules` は `rules/` にある `.md` の名前と過不足なく揃える（`scaffold.py check-library` が `rules-list-mismatch` を出す）
- `rules/` のファイル名はスタックをまたいで重ねない（同じく `duplicate-rule-file`）
- `ci_setup` は任意で、`{"<ツール>":[{"name":"…","run":"…"}]}` の形で持つ。ツールは検査コマンドの先頭の語（半角空白の前で切る。`FOO=1 cargo test` は `FOO=1`、`./gradlew check` は `./gradlew` になり、環境変数の前置きや `cd … &&` を付けたコマンドは準備手順を引けない）。1 歩は `name` と `run` だけを持ち、`uses:` は書かない。空のリストは「runner にあり、準備が要らない」を表す。形が合わなければ `scaffold.py check-library` が `invalid-ci-setup` を出す
- `run` は空にせず、1 文字目を空白にしない（`run: |` の字下げとして読まれ、ワークフローが YAML として読めなくなる）。1 文字目の改行も同じく弾く（YAML は壊さないが、条件を「1 文字目が空白文字でない」の 1 つに保つため）。`name`・`run` には `${{` を書かない（Actions が式として展開する）。どれも `invalid-ci-setup` になる
- `run` は Actions の既定のシェル（`bash -e`）で走り、途中の行が失敗すればそこで止まる（pre-push の検査コマンドは `-e` 無しの `bash -c` で走る）
- `common` だけは `rules/` に 6 本を持ち、`case-law/` も持つ
- スタックの `rules/<スタック>.md` は先頭に frontmatter の `paths:` を持ち、合うファイルを触ったときだけ読み込まれる。`common` のうち `testing.md`（テストらしい名前）・`rule-upkeep.md`（規約・判例・記録）・`structure.md`（ソース・層・機能のフォルダらしい名前。モジュールの境界と置き場所の規範は、そこに置くコードを書くときだけ要る）は言語に依らない glob で絞り、`coding.md`・`naming.md` は付けない（言語に依らずにコードだけに合う glob が無い）。`common` の `rules/` は agent-harness の `rules/` と frontmatter も含めて同一

## 選ばれ方

`scaffold.py` は `common` と、detect の `stacks`（answers に `stacks` があればそちら）のうちこのフォルダがあるスタックを選ぶ。
選んだスタックの `rules/**/*.md` を対象リポジトリの `rules/` へ書き出す。`AGENTS.md` の `@rules/` に `common`、`stacks` の順で並ぶのは `paths:` の無いものだけで、
`paths:` のあるものは `.claude/rules`（`rules/` への symlink）から読み込まれる。
フォルダが無いスタックは `unsupported-stack` になり、そのスタックについては共通の規範だけが置かれる。

検査コマンドのうち、選んだスタックのどれかの `ci_setup` にツールがあるものは、そのツールの準備手順（スタックの順に並べ、同じ中身の歩は 1 回だけ）の後に
`.github/workflows/stack-checks.yml` で走る。準備手順の無いツールの検査コマンドは CI に入れず、ツールごとに `ci_setup/<ツール>` の `ci-unprepared` として
plan に出る（pre-push では今まで通り走る）。CI に入る検査コマンドが 1 つも無ければ `stack-checks.yml` は書き出さない。

## 判断の軸

スタックの rules を書く・足すときに従う。

1. **言語に依らない核は書かず、そのスタックでの表し方だけを書く。** 核（その規則は誰の性質か・不正な状態を作れなくする・
   既定値で埋めない・生成時に検証する・語彙を閉じる・`rules/structure.md` の構造の規範）を各スタックに書くと、複数のスタックを選んだ生成先で二重に載る
2. **`common` と食い違う表し方は、ファイル冒頭の「共通の規範の読み替え」で `common` の節を名指して書く**
   （`rules/<x>.md「見出し」` の形。名指す見出しが `common` に実在することを確かめる）。一般の優先則は置かない。
   スタック同士で答えが分かれるときも、相手のファイルの節を同じ形で名指す
3. **強制する道具を名指すのは、library がその設定を配るときだけ。** 配らないものは「〜で設定する」の指示か、
   道具の名を外した形にする。「◯◯が落とす」とは書かない（生成先では事実と食い違う）
4. **判例とリポジトリの名前を書かない。** スタックの rules は判例を持たず、特定のリポジトリの外でも意味が通る形にする
5. **1 スタック 1 本、`<スタック>.md`**
6. **javascript はフォルダを置かない。** 元にできる JavaScript の規範が無い（detect が返しても `unsupported-stack` になる）
7. **スタックの規約は `paths:` でそのスタックのファイル（設定ファイルを含む）に絞る。** 設定ファイルは本文が名指すものだけを入れる
8. **CI の準備手順はツールごとに `run:` だけで書く。** `uses:` を許すと、公式以外のアクションの hash 固定と更新を library のスタックごとに持つことになる

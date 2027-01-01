# library

`harness-init` が対象リポジトリの `rules/` へ書き出す規範（と、スタックによっては `harness/githooks/<スタック>/` へ書き出す push 前の検査）の集まり。1 つのフォルダが 1 つのスタックを持つ。
書き出した後のライブラリの変更は、`harness-sync` が差分として対象リポジトリへ出す（取り込むかは人が選ぶ）。

## 形式

```
library/<スタック>/
  stack.json            # {"name":"<スタック>","rules":["<スタック>/<スタック>.md","<スタック>/case-law.md"]}。任意で ci_setup・githooks_setup（下）
  rules/<スタック>/<スタック>.md   # 規範
  rules/<スタック>/case-law.md     # 判例の空の枠
  githooks/             # 任意。対象リポジトリの harness/githooks/<スタック>/ へそのまま書き出す層 2 の検査
    pre-push-checks.sh  # githooks/ を持つなら必須の入口。生成する pre-push と .github/workflows/stack-githooks.yml がこれを 1 回ずつ呼ぶ
    <検査>.sh         # 検査と、検査が読む部品（`.sh` のほか、処理系が要る検査は `.cjs` など）
  cases/                # 任意。githooks/ の判定表。書き出さず、agent-harness の run-case-tables.sh から走らせる
```

- `name` はフォルダ名と同じにする
- `rules` は `rules/` の下の `.md` の `rules/` からの相対パスと過不足なく揃える（`scaffold.py check-library` が `rules-list-mismatch` を出す）
- `rules/` からの相対パスはスタックをまたいで重ねない（同じく `duplicate-rule-file`）
- `ci_setup` は任意で、`{"<ツール>":[<歩>,…]}` の形で持つ。ツールは検査コマンドの先頭の語（半角空白の前で切る。`FOO=1 cargo test` は `FOO=1`、`./gradlew check` は `./gradlew` になり、環境変数の前置きや `cd … &&` を付けたコマンドは準備手順を引けない）。空のリストは「runner にあり、準備が要らない」を表す。形が合わなければ `scaffold.py check-library` が `invalid-ci-setup` を出す
- `githooks_setup` は任意で、`[<歩>,…]` の形で持つ。`githooks/` の検査が使う道具を CI の runner へ入れる準備手順で、`.github/workflows/stack-githooks.yml` のそのスタックの入口の直前に、並べた順で走る（pre-push では走らない）。形が合わないか、`githooks/` が無いのに持てば `scaffold.py check-library` が `invalid-githooks-setup` を出す
- `ci_setup` と `githooks_setup` の 1 歩は、次の 2 つの形のどちらか。ほかのキーは足せない
  - `{"name":"…","run":"…"}`
  - `{"name":"…","uses":"<owner>/<repo>@<40 桁の commit SHA>","version":"v1.2.3","with":{"<入力>":"<値>"}}`。使える action は公式（`actions/*`・`github/*`）と、`scaffold.py` の `ExceptionActions` にあるものだけ。`version` はその SHA の版で、生成物では `uses:` の隣のコメントになる。`with` は要るときだけ書き、値は 1 行の文字列にする
- `run` は空にせず、1 文字目を空白にしない（`run: |` の字下げとして読まれ、ワークフローが YAML として読めなくなる）。1 文字目の改行も同じく弾く（YAML は壊さないが、条件を「1 文字目が空白文字でない」の 1 つに保つため）。`name`・`run` には `${{` を書かない（Actions が式として展開する）。歩の形が合わなければ、`ci_setup` なら `invalid-ci-setup`、`githooks_setup` なら `invalid-githooks-setup` になる
- `with` の値には `${{` を書いてよい。シェルのコードに展開される `run` と違い、setup 系の action は入力を値として読む。入力をコードとして走らせる action（`actions/github-script` の `script` など）の値には書かない（`check-library` は見分けない）
- `typescript` の `ci_setup`（npm・pnpm・yarn・bun）が入れる依存は、ルートの lockfile のものだけ。それで依存が入らない package の検査は CI で落ちる（選べる直し方は `harness-init` スキルの Step 3）
- setup 系の action のキャッシュは切る。準備手順を置くワークフロー（`stack-checks.yml`・`stack-checks-macos.yml`・`stack-githooks.yml`）は `pull_request` だけで走り、PR で保存したキャッシュは別の PR から使えない
- 準備手順と検査コマンドの `run` は Actions の既定のシェル（`bash -e`）で走り、途中の行が失敗すればそこで止まる。pre-push は同じ検査コマンドを `-e` 無しの `bash -c` で走らせるので、`;` でコマンドをつないだ検査コマンドは、途中の失敗が pre-push では最後のコマンドの結果に隠れ、CI では落ちる、と動きが分かれうる
- `common` は `rules/` を観点フォルダ `rules/<観点>/` に分け、ほかのスタックは `rules/<スタック>/` の 1 つだけを持つ。どちらも規範の `.md` と、判例の空の枠 `case-law.md`（自分だけを `paths:` に持つ）を並べる。スタックを足すときも 2 本とも置く（`drift-cases.sh` が見る）
- スタックの `rules/<スタック>/<スタック>.md` は先頭に frontmatter の `paths:` を持ち、合うファイルを触ったときだけ読み込まれる。`common` のうち `testing.md`（テストらしい名前）・`rule-upkeep.md`（規約・判例・記録）・`structure.md`（ソース・層・機能のフォルダらしい名前。モジュールの境界と置き場所の規範は、そこに置くコードを書くときだけ要る）は言語に依らない glob で、`dependencies.md`（依存の宣言と、取り込みの設定）は道具ごとのファイル名で、`github-actions.md`（ワークフローと action の定義）は GitHub が決めた置き場とファイル名で、`entity-identity.md`（スキーマとマイグレーションの定義）は道具ごとの置き場とファイル名で絞り、`coding.md`・`comments.md`・`naming.md` は付けない（言語に依らずにコードだけに合う glob が無い）。`common` の `rules/` は agent-harness の `rules/` と frontmatter も含めて同一
- `githooks/` は任意。持つなら入口 `githooks/pre-push-checks.sh` を必ず置く（無ければ `scaffold.py check-library` が `missing-githooks-entry` を出す。書き出したのに誰も呼ばないファイルを作らないため）。中身は入れ子も含めて `harness/githooks/<スタック>/<相対パス>` へバイト単位で同じに書き出す。入口は生成する pre-push と `.github/workflows/stack-githooks.yml` が `bash <パス>` で呼ぶので実行権は要らない。CI は環境変数 `PRE_PUSH_BASE` に `HEAD^1`（PR のマージコミットの第 1 親）を渡す。差分を取る検査はこれを base として読む。pre-push では渡さない（検査が origin から base を決める）。検査が使う道具（cargo・jq など）が無ければ、入口が「飛ばします」を出して通す（pre-push の「ツールが無い環境では飛ばす」と同じ方針）。`githooks_setup` で準備手順を配る道具は、CI（環境変数 `CI` が空でない）では失敗にしてよい（準備手順の欠けを、検査しないまま緑にしない）
- `cases/` は任意で、`githooks/` の判定表を置く。対象リポジトリへは書き出さず、agent-harness の `harness/githooks/run-case-tables.sh` へ 1 本ずつ足して走らせる

## 選ばれ方

`scaffold.py` は `common` と、detect の `stacks`（answers に `stacks` があればそちら）のうちこのフォルダがあるスタックを選ぶ。
選んだスタックの `rules/**/*.md` を対象リポジトリの `rules/` へ書き出す。`AGENTS.md` の `@rules/` に `common`、`stacks` の順で並ぶのは `paths:` の無いものだけで、
`paths:` のあるものは `.claude/rules`（`rules/` への symlink）から読み込まれる。
フォルダが無いスタックは `unsupported-stack` になり、そのスタックについては共通の規範だけが置かれる。

検査コマンドのうち、選んだスタックのどれかの `ci_setup` にツールがあるものは、そのツールの準備手順（スタックの順に並べ、同じ中身の歩は 1 回だけ）の後に
`.github/workflows/stack-checks.yml`（Linux の runner）で走る。macOS にしか無い `xcodebuild` のものだけは `.github/workflows/stack-checks-macos.yml`（macOS の runner）で走る。準備手順の無いツールの検査コマンドは CI に入れず、ツールごとに `ci_setup/<ツール>` の `ci-unprepared` として
plan に出る（pre-push では今まで通り走る）。2 つのワークフローは、それぞれ入る検査コマンドが 1 つも無ければ書き出さない。

選んだスタックが `githooks/` を持てば、その中身を `harness/githooks/<スタック>/` へ書き出し、生成する pre-push が検査コマンドより前に、
入口を持つスタックごとにスタックの順（`common`、`stacks` の順）で `bash harness/githooks/<スタック>/pre-push-checks.sh </dev/null` を呼ぶ
（標準入力の push する ref の一覧を検査へ渡さない）。入口が 0 以外で終われば push は止まる。入口を持つスタックが無ければ、その置き場はコメント 1 行になる。
入口を持つスタックがあれば `.github/workflows/stack-githooks.yml` も書き出し、同じ順で同じ入口を `</dev/null` で呼ぶ step を並べる（無ければ書き出さない）。`githooks_setup` を持つスタックは、その準備手順の step を自分の入口の step の直前に置く。

## 判断の軸

スタックの rules と githooks を書く・足すときに従う。

1. **言語に依らない核は書かず、そのスタックでの表し方だけを書く。** 核（その規則は誰の性質か・不正な状態を作れなくする・
   既定値で埋めない・生成時に検証する・語彙を閉じる・`rules/structure/structure.md` の構造の規範・`rules/structure/entity-identity.md` の同一性の規範）を各スタックに書くと、複数のスタックを選んだ生成先で二重に載る
2. **`common` と食い違う表し方は、ファイル冒頭の「共通の規範の読み替え」で `common` の節を名指して書く**
   （`rules/<フォルダ>/<名前>.md「見出し」` の形。名指す見出しが `common` に実在することを確かめる）。一般の優先則は置かない。
   スタック同士で答えが分かれるときも、相手のファイルの節を同じ形で名指す
3. **強制する道具を名指すのは、library がその設定を配るときだけ。** 配らないものは「〜で設定する」の指示か、
   道具の名を外した形にする。「◯◯が落とす」とは書かない（生成先では事実と食い違う）
4. **判例とリポジトリの名前を書かない。** スタックの rules は判例を持たず（`case-law.md` は空の枠のまま。書くのは生成先の `harness-growth`）、特定のリポジトリの外でも意味が通る形にする
5. **規範は 1 スタック 1 本、`<スタック>/<スタック>.md`**
6. **javascript はフォルダを置かない。** 元にできる JavaScript の規範が無い（detect が返しても `unsupported-stack` になる）
7. **スタックの規約は `paths:` でそのスタックのファイル（設定ファイルを含む）に絞る。** 設定ファイルは本文が名指すものだけを入れる
8. **ツールを入れる CI の準備手順（`ci_setup` はツールごと、`githooks_setup` はスタックごと）は、そのための setup 系の action が公式か `ExceptionActions` にあれば `uses:`、無ければ `run:` で書く。** runner に入っている版から選ぶだけの手順は `run:` でよい。公式以外の action は、`ExceptionActions` に載せたものだけ。
   `rules/process/github-actions.md` の「action を足す前に、CLI を `run:` で直接叩いてできないかを確かめる」は、ツールを入れる準備手順には当てない。`ExceptionActions` に足すときの条件は同じファイルに従う。
   固定した SHA は自動では上がらないので、agent-harness の PR で `uses` の SHA と `version` を一緒に上げる（生成先へは `harness-sync` が届ける）
9. **`githooks/` に置く検査は、`rules/<スタック>/<スタック>.md` か `common` に規範があるものだけにする。** 検査の冒頭の doc はその規範の節を名指す。規範の無い検査を配ると、
   生成先で何を守らせているのかを読む先が無い
10. **`githooks/` にも 4 を広げ、判例・リポジトリ・移植元の名前を書かない。** 書き出した先で、指す先の無い名前になる

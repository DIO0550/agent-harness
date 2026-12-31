# 記録のテンプレート

`harness/records/pr-<番号>.md` へコピーして使う。

## テンプレート

````markdown
# PR #<番号> <タイトル>

- マージ日: <YYYY-MM-DD>
- 関連 Issue: #<番号>
- 差分規模: <変更ファイル数> ファイル / +<追加行> -<削除行>

## ゴールと結果

<Issue に書いたゴールと、実際に達成できたか。ずれていたらそのずれ>

## 指摘

### 1. <一行で内容>

- 分類: `<語彙>`
- 出どころ: `<語彙>`
- 採否: `<語彙>`
- 形の名前: <名前>(添えられていたときだけ。写し方は harness-record スキル Step 2)
- 内容: <何が起きたか。対象のファイル・識別子も書く。人・bot の指摘で、採否が
  `不採用`・`誤検知` でなければ、すり抜けた理由も書く(分からなければ「不明」)>
- 既存ルール: rules/<file>.md「<見出し>」 / なし
- 次にどう防ぐか: <ルール追記 / 観点に追加 / フック追加 / 今回は記録のみ>

### 2. <一行で内容>

...

## 手戻り

<計画から外れた箇所と、外れた理由。無ければ「無し」>

## 発火

<発火ログ(record-firings.sh)から。次の 4 書式のどれかで書く(`count.sh --shrink` が
 装置の間引き候補として数えるので、書式を崩さない。`不明` はログを特定・集計できなかったときで、
 計測済みに数えない。読み方は harness-record スキル Step 1)>

- 発火: `<スキル・エージェント名>` <回数>回
- 発火: 無し
- 発火: 計測対象外(フック不発)
- 発火: 不明

## うまくいったこと

<次も同じようにやりたいこと。無ければ「無し」>

## 規約への反映

<介入した分類ごとに、置いた場所と、それより上の層を採らなかった理由。
 介入が無ければ「無し」とその理由>

**この回の介入（`count.sh` が数える行）:**

- 対策済: `<分類>` 層=<hook|skill|観点|rules> at pr-<番号>
````

**`対策済` と ``- 見送り: `<分類>` at pr-<番号>``(縮める候補を見送った印。`--shrink` が数える)の行を
書くのは `harness-growth` だけ**(理由と、介入が無い回の書き方は harness-record スキル Step 2「`対策済` の行は書かない」)。

---

## 層の語彙

`対策済` の行に書く `層=` はこの 4 つ。**強制力の強い順**で、
`harness/records/count.sh` が次回の起点として読む
(`../../harness-growth/SKILL.md`「Step 2」)。

| 層 | 使ったもの |
| --- | --- |
| `hook` | linter 設定(`.oxlintrc.json` / Biome など)・git hooks・CI・Claude Code のフック |
| `skill` | 新しいスキル |
| `観点` | 既存スキルの手順、検証エージェントの観点、エージェントを呼ぶ条件 |
| `rules` | `rules/` への追記・表現の修正 |

agent-harness と対象リポジトリのどちらに置いても同じ語を使う。場所は `../../harness-growth/placement.md`。

---

## 出どころの語彙

`出どころ` はこの 10 から**ちょうど 1 つ**選ぶ。`harness/records/count.sh` が
「すり抜け」列として読む(`../../harness-growth/SKILL.md`「Step 1」)。

| 出どころ | 何を指すか | すり抜け |
| --- | --- | :---: |
| `レビュー（人）` | 人が書いたレビュー。GitHub の PR(レビューコメント / レビュー本文 / PR コメント)と、セッション中に受けた指示の両方 | ○ |
| `レビュー（bot）` | Copilot など GitHub 上の自動レビュー | ○ |
| `レビュー（plan-reviewer）` | 計画検証のサブエージェント | |
| `レビュー（comment-reviewer）` | 実装検証のサブエージェント(記述) | |
| `レビュー（code-reviewer）` | 実装検証のサブエージェント(コード) | |
| `レビュー（ui-reviewer）` | 実装検証のサブエージェント(UI) | |
| `レビュー（test-reviewer）` | 実装検証のサブエージェント(テスト) | |
| `CI` | CI の失敗・報告(カバレッジ・VRT を含む) | |
| `フック` | git hooks / `../../../hooks/` が止めた | |
| `自己修正` | 上のどれでもなく、自分で気づいて直した | |

**括弧の中に自由記述を足さない。** 「2 巡目」「ミューテーション実測」「カバレッジ報告」
などの詳細は**「内容」に書く**。出どころに混ぜると、綴りが 1 件ずつ違って数えられなくなる。

### なぜ人・bot だけ「すり抜け」なのか

**`レビュー（人）` と `レビュー（bot）` は、`plan-reviewer` も、その差分で呼んだ実装検証のエージェントも
捕まえられなかったという実測データ。** 同じ指摘でもサブエージェント由来なら「ハーネスが
効いた」証拠だが、人まで届いたなら「効かなかった」証拠で、意味が正反対になる。
`分類` が同じでも、この 2 つを混ぜて数えると層を上げる判断を誤る。

**その観点を持つエージェントを呼んでいなかったなら、観点ではなく呼ぶ条件の漏れ。** Issue の採否のコメントの
「選んだ結果」に `呼ばない:` で出るので、「内容」にそのエージェントの名前を書く。

**この列は `harness-growth` の Step 2 の分岐で使う。** すり抜けが出ている分類は、
再発数が同じでも先に手を入れる(効いていない側が分かっているため)。

### 過去の記録は書き換えない

出どころの語彙を決める前の綴り（`レビュー`（括弧なし）・`レビュー（人間）`・
`レビュー（human）`・`レビュー（オーナー）`・`レビュー（Copilot）`）は `count.sh` が人・bot として読む。
過去の記録は遡って直さない。
`レビュー（implementation-reviewer）` は、実装検証を観点別のエージェントに分ける前の綴り。

---

## 採否の語彙

`採否` はこの 3 つから**ちょうど 1 つ**選ぶ。`不採用` と `誤検知` は `harness/records/count.sh` の
「再発」「すり抜け」から除かれる(「通算」には入る)。**括弧の補足を足さない**(除かれなくなる。理由は「内容」に書く)。

| 採否 | 何を指すか |
| --- | --- |
| `採用` | 正しい指摘として受け取った |
| `不採用` | 直さないと決めた |
| `誤検知` | 指摘の前提が事実と違い、成立しない |

材料は、サブエージェントの指摘なら Issue の `## 検証の採否`、人・bot の指摘なら PR の返信とスレッド。
**上から見て、最初に当てはまる行**で決める。`保留` だった指摘は、最後に決まった採否で見る。

| 指摘がどうなったか | 採否 |
| --- | --- |
| 材料が残っておらず、どうなったか分からない | 行ごと書かない(除かずに数える) |
| CI・フックが誤って落ちた・止めた。一時的な障害で落ちた場合と、検出器や書き方を直して通した場合も含む | `誤検知` |
| 直した、または別の Issue へ送った。指摘が見た版では正しく、届く前に直っていた場合も含む | `採用` |
| `対象外` とした | `不採用` |
| 採用しなかった。理由は、指摘の前提が事実と違うこと | `誤検知` |
| 採用しなかった。理由はそれ以外か、残っていない | `不採用` |

---

## 分類の語彙

`分類` はここから選ぶ。**勝手に増やさない。** どれにも当てはまらないなら ``- 分類: `なし` `` と書く
(それが規約の抜けの候補になる。バッククォートで囲まないと `count.sh` が数えない)。分類の中のどの形かは「形の名前」の行・「内容」・判例
(`rules/<観点>/case-law.md`)が持つ。写し方は harness-record スキル Step 2。

**表の「対応する規約」が `rules/architecture.md` / `rules/hooks.md` / `rules/components.md` /
`rules/ui-verification.md` を指す行は、共通の規約では配っていない規範を指している**(フォルダ構成・
React・Storybook を前提にした規範)。
`rules/coding/coding.md` の「コンパニオンオブジェクトパターン」「エラーと不在の表現(Result / Option)」「不正な状態を
型で表現できなくする(型による境界)」を指す行も、共通の `coding.md` には無い節を指している。スタック別の規約
(TypeScript の `rules/typescript/typescript.md`「コンパニオンオブジェクト」「エラーと不在」「状態の表し方」、Rust の
`rules/rust/rust.md`「置き場所と公開」「エラーと不在」「検証込みの入口」と「語彙と状態の表し方」)が入っていれば、
3 節の順にそちらを指す。
対象リポジトリに規範が無い形が実際に起きたら、記録では分類だけを使い、規範を立てるかどうかは `harness-growth` が
判断する。語彙を残してあるのは、分類を後から作り直すと過去の記録と数が繋がらなくなるため。

| 分類 | 対応する規約 |
| --- | --- |
| `ownership-reasoning` | rules/architecture.md「ロジックの帰属先」(帰属先の判断・理由付け。第1引数の型を見る、という判断の起点を実際に適用できていない形。置き場所自体は合っていても理由が間違っている場合を含む) |
| `domain-input-convention` | rules/architecture.md「逆向きも見る: 入力欄の約束事をドメインへ持ち込まない」 |
| `domain-scope-promotion` | rules/architecture.md「配置の判断基準」(`features/<x>/domains/` か `src/domains/` かの昇格判断) |
| `service-placement` | rules/architecture.md「services はドメインを探してから使う」 |
| `layer-dependency` | rules/architecture.md「依存方向のルール」 |
| `module-api` | rules/architecture.md「モジュールの公開API」 |
| `utils-form` | rules/architecture.md「utils の形式」 |
| `companion-object` | rules/coding/coding.md「コンパニオンオブジェクトパターン」 |
| `immutability` | rules/coding/coding.md「イミュータブル」 |
| `result-option` | rules/coding/coding.md「エラーと不在の表現(Result / Option)」 |
| `signature` | rules/coding/coding.md「関数のシグネチャ」 |
| `duplication-test` | rules/testing/testing.md「テスト用ヘルパーの置き場所」(`__tests__/` のヘルパー・定数・フィクスチャの重複。本体比較で見つけられる形) |
| `duplication-derivation` | rules/coding/coding.md「同じ処理が2箇所に現れたら共通化する」(同じ事実を別々のドメインオブジェクト・別々の道筋から独立に導いており、食い違う組み合わせが型で作れてしまう形) |
| `duplication-branch-shape` | 同上(`switch` や対応表の分岐が、由来ごとに同じ構造 — 器・見出し・件数・行の組み立て — を繰り返している形) |
| `duplication-traversal` | 同上(同じ走査・同じ判定を書き足しており、同じ層の既存モジュールと同じことをしている形。`find` と `findIndex` のように戻り値だけが違う形を含む) |
| `duplication-uncovered-shape` | 同上(同じ事実を 2 つの経路(コンパニオン経由と直接呼び出し等)から独立に引いている形 / 同じ見た目の UI 部品を手書きと共有コンポーネントの 2 実装で持っている形 / 関数型の注釈を 2 箇所に直書きしている形。上 4 語彙・`duplication-rationale` のどれにも当たらない重複) |
| `duplication-rationale` | rules/coding/coding.md「規約の適用範囲」(同じ判断根拠・説明(Why・仕様説明・定義理由・列挙)を、コードの経路や実装ではなく doc・comment・README・仕様書側で独立に複数箇所へ書いている形。重複しているのは実装ではなく説明文そのもので、`duplication-uncovered-shape` の経路/実装重複とは別軸) |
| `type-vocabulary` | rules/coding/coding.md「値の語彙を型で閉じる」 |
| `illegal-state` | rules/coding/coding.md「不正な状態を型で表現できなくする(型による境界)」 |
| `naming-prefix-collision` | rules/naming/naming.md「その名前が既に別の意味を持っていないか確認する」(既存の接頭辞・語幹が指している対象と、新しく付けた名前の対象がずれている形) |
| `naming-borrowed-convention` | 同上(他ツールの慣習名を借りたが、このリポジトリの文脈で何を指すかを言えない形) |
| `naming-absent-metaphor` | 同上(UI 案・仕様書に `grep -i` で 0 回の比喩・抽象語を使った形) |
| `naming-vocabulary-gap` | rules/naming/naming.md / rules/coding/coding.md(綴りの流儀や外部 API 名の借用可否など、命名規約にまだ判断基準が書かれていない論点がレビューで初めて示され、その場で rules へ追記して解消する形) |
| `naming-vocabulary-alignment` | rules/naming/naming.md「メソッド名を既存の語彙に揃える」/「名前と実体を一致させる」(新しく付ける名前が、既存の同じ意味の操作の呼び方 / 昇格先レイヤーの語彙 / 複数の公開物を 1 つの名前で覆えているかのいずれかに揃っていない形。`naming-prefix-collision` 等が指す「対象がずれている」とは別に、対象は合っているが規約の別の判断軸に揃っていない形) |
| `comment-behavior-claim` | rules/comments/comments.md「コメントは実装と一致させる」(実行・テストの結果についての主張を、実際に動かして確認しないまま書き、最初から事実と食い違っていた形) |
| `comment-structure-claim` | rules/comments/comments.md「コメントは実装と一致させる」(コード・外部ドキュメント(UI 案・仕様書等)の構造や中身についての主張を、読んで確認しないまま書き、最初から事実と食い違っていた形) |
| `comment-stale-edit` | rules/comments/comments.md「実装を変えたらコメントも同時に直す」(同じ差分内の別の変更に、コメント・doc の記述の一部だけが追随しなかった形のうち、下 4 語彙のどれにも当たらない単発の形) |
| `comment-referent-drift` | rules/comments/comments.md「実装を変えたらコメントも同時に直す」(コメント・doc が名指ししているシンボル名・型名・引数名・パスが、同じ差分内の改名・型変更・層移動に追随しなかった形) |
| `comment-enumeration-drift` | rules/comments/comments.md「実装を変えたらコメントも同時に直す」(コメント・doc が挙げる列挙・件数が、同じ差分内の項目の増減に追随しなかった形) |
| `comment-premise-drift` | rules/comments/comments.md「実装を変えたらコメントも同時に直す」(Why / Why not が前提にした構造が同じ差分内の別の変更で崩れ、理由や注記が古い前提・古い置き場所のまま残った形) |
| `comment-block-placement` | rules/comments/comments.md「実装を変えたらコメントも同時に直す」(doc コメントの物理的な付着先・行幅が、隣接する宣言や周囲の書式に対して機械的にずれた形) |
| `comment-missing` | rules/comments/comments.md「コメントは doc と Why / Why not に絞る」(書くべき Why / Why not がコードに無い形。読み手が『なぜこれではないのか』を聞くまで気づかれない。下 4 語彙のどれにも当たらない単発の形) |
| `comment-missing-precedent-echo` | 同上(同じ役割を持つ先行・兄弟モジュールに既にある注記・Why が、新しく足した側に転記されていない形) |
| `comment-missing-issue-only` | 同上(却下案・スコープ外の判断・非自明な選択の理由が Issue やコミットメッセージにしか書かれておらず、コードには転記されていない形) |
| `comment-missing-divergence` | 同上(既存のパターン・先例・仕様(UI 案等)から意図的に外れた判断や、隣接する要素との非対称を選んだ理由がどこにも書かれていない形) |
| `comment-missing-detection-limit` | 同上(テストにも視覚差分にも守られていないこと自体が書かれていない形。「気づく手段が無い」という開示の欠落) |
| `comment-excess` | rules/comments/comments.md「コメントは doc と Why / Why not に絞る」(型・テスト・lintが守っている理由、規約(`rules/`)の文面の写し、What の言い換えを削らず書き残した形。`comment-missing-*` 系が指す「書くべきものが無い」とは逆向きで、書くべきでないものが残っている形) |
| `test-placement` | rules/testing/testing.md「配置と命名」 |
| `test-default-input` | rules/testing/testing.md「既定値・フォールバックがある処理では、既定値と違う答えになる入力を選ぶ」(確かめた入力が既定値と一致しており、規則を壊すミューテーションでも既定値側で通ってしまう形) |
| `test-coverage-branch` | rules/testing/testing.md「古典学派のテスト」/ `test-reviewer`「テストが守っているかの観点」(分岐・出し分けそのものを参照するテストが 1 件も無く、枝を消しても全件通る形) |
| `test-coverage-branch-asymmetry` | rules/testing/testing.md「その assert は落ちうるか」/ `test-reviewer`「テストが守っているかの観点」(対になる入出力・状態(true/false・前後・幅軸/高さ軸・出る/出ない・成功/失敗の経路 等)のうち片方しか確かめておらず、対称のもう片方へ壊すミューテーションが通ってしまう形。新設した枝が単体で 1 度も踏まれない `test-coverage-branch`(残置)とは、**対になる相手側の確認自体は他で存在するのに片方だけ書かれている**点で区別する) |
| `test-coverage-wiring` | 同上(配線 — props → 表示、hook → コンポーネント — を通すテストが無く、配線を切っても全件通る形。単体だけを揃えた回に出る) |
| `test-coverage-conflict` | 同上(2 つの状態が同時に成り立つ入力を作ったテストが無く、優先順位を反転しても全件通る形) |
| `test-assert-unfalsifiable` | rules/testing/testing.md「その assert は落ちうるか」(計画時点で載せたテストケースが、純関数の当然の帰結・空入力の自明な結果など、実装をどう壊しても同じ結果になる形。`test-default-input` は既定値と一致する入力の話で別物) |
| `test-nesting` | rules/testing/testing.md「テストの書き方: ネスト禁止」 |
| `effect` | rules/hooks.md「useEffect: 最終手段として扱う」 |
| `state-management` | rules/hooks.md「useState / useReducer の使い分け」 |
| `ref-guard` | rules/hooks.md「useRef の使い分け」 |
| `composition` | rules/components.md「Composition パターン」 |
| `nested-interactive-event-boundary` | rules/hooks.md / rules/components.md(親(器・土台)側に張ったイベント受け口(`preventDefault` / `stopPropagation` / ドラッグ開始等)の適用範囲が、視覚的に重なる/構造的に入れ子になった対話可能な子要素(入力欄・リサイズハンドル等)の意図と衝突していない形) |
| `ui-fidelity` | rules/ui-verification.md「UIの拠り所」 |
| `ui-fidelity-misread` | rules/ui-verification.md「見るのはスクリーンショットではなくマークアップ」/ `ui-reviewer`「UI 要素の意味の観点」(マークアップを見たうえで、UI 要素が実際に何を表しているかを他の画面・状態・属性と突き合わせずに断定して読み違える形) |
| `vrt-blind-spot` | rules/ui-verification.md「Storybook の視覚差分(VRT)」(story のファイル移動・`title` 変更で story id が変わり VRT が「変更」ではなく new+deleted として出る形 / 視覚差分でしか守れない部品に単体 story が無く、器と中身が混ざった story でしか退行を追えない形。VRT という検知手段自体の死角で、`ui-fidelity` `ui-fidelity-misread` が指す「UI 案の読み違い」とは別軸) |
| `drag-feedback-incomplete` | rules/ui-verification.md「表示確認」(操作の**結果**だけを確認し、ドラッグ等の**操作の最中**の見え方(掴んだ要素が画面に映っているか・掴める範囲が実際に反応するか)を確認していない形。操作中の絵を撮っていても、そこに操作対象が映っているかを見落とす場合を含む) |
| `over-guard` | 過剰なブロック / フォールバック(implementation-flow のフェーズ 6。形「既定値での穴埋め」は rules/coding/coding.md「取れなかった値を既定値で埋めない」) |
| `plan` | 計画の誤り・不足(implementation-flow のフェーズ 3〜4。下記の `plan-*` 語彙のどれにも当たらない形) |
| `plan-scope-verification` | implementation-flow フェーズ 3(SKILL.md「計画」フェーズ 3 手順 2)(一括置換・複数箇所の書き換えを伴う計画で、立てた収集条件・件数・基数・判定基準(想定した接続先や条件が実例で成立するか、検証コマンド自体が意図した範囲を覆っているかを含む)を対象になる実例へ実際に当てて検算していない形。下 2 語彙へ分割した) |
| `plan-scope-count-verification` | 同上(フェーズ 3 手順 2)(計画に書いた件数・基数・列挙(モジュール表へ併記する実体の列挙を含む)を、対象になる実例へ項目ごとに突き合わせて数え直していない形。数え違い・見積もりの計算誤りを含む) |
| `plan-scope-premise-verification` | 同上(フェーズ 3 手順 3。`claim-verification` スキルで確かめる)(想定した接続先・前提・検証手段(検証コマンド自体が意図した範囲を覆っているかを含む)が実例で本当に成立する/機能するかを、実際に動かして確かめていない形) |
| `plan-file-omission` | `plan-reviewer`「妥当性の観点」(移動・変更の対象になるファイル・消費者(ストーリー・テストの入口・ドキュメント・private 型・使われなくなるテストヘルパー等)が、計画のファイル表・変更表に挙がっていない形) |
| `plan-goal-verification` | `plan-reviewer`「妥当性の観点」(検証可能なゴール(依存の辺が 0 であること等)を確かめるコマンド・grep が計画に書かれていない形) |
| `plan-path-coverage` | `plan-reviewer`「テストケースの観点」(単体だけを揃え、実装が横断する配線・イベントの戻り先・undo 等の通し経路を計画のテスト一覧が見落としている形) |
| `plan-comment-reference` | `plan-reviewer`「妥当性の観点」(移動・書き換えの対象を doc / Why コメント内でだけ名指ししているシンボルが、コードの参照だけを拾ったファイル表に挙がっていない形) |
| `plan-migration-mapping` | `plan-reviewer`「テストケースの観点」(既存テストファイルの分割・統合で、元のケース一覧と新しいファイルへの対応が計画に無く、観点が黙って抜け落ちる形) |
| `plan-implicit-condition` | `plan-reviewer`「妥当性の観点」(述語の統合・参照方式の変更で、それまで暗黙に満たしていた条件・挙動が計画に書かれないまま変わる形) |
| `plan-split-usability` | `plan-reviewer`「妥当性の観点」(rules/process/process.md「タスクの分割」の「独立してマージできるか」だけを基準に分け、届けた PR 単体では動作確認できない・症状が直っていない状態のまま出す形。残りをどう束ねる/同じ PR へ畳むかの基準が計画に無い) |
| `version-bump-unverified` | `plan-reviewer`「妥当性の観点」(フォーマットバージョン等を上げる判断が規約の文面としては正しくても、判断が前提にする実物の状態(該当ファイルの実在・その版で動作確認済みか)を確かめていない形) |
| `plan-rejection-reasoning` | implementation-flow フェーズ 3(SKILL.md「計画」フェーズ 3 手順 5)(却下案・据え置き判断の理由が、実際のコード・仕様・時系列に照らして成立しているかを検算していない形。理由が事実と違う/実際に起こりやすい向きと逆/一時的な事実に依っている/対象の一部しか覆っていない、を含む) |
| `plan-rejection-coverage` | implementation-flow フェーズ 3(SKILL.md「計画」フェーズ 3 手順 6)(却下案の一覧に、実在するいちばん近い代替案が挙がっておらず、却下の検討そのものが閉じないまま計画が進む形) |
| `rules-consistency` | rules/process/rule-upkeep.md「規約の更新」/ `harness-growth`「Step 2a-1」(規約へ足した記述が、同じファイルの前の節と矛盾する / 規約自身が挙げている例で判定文が逆の答えを出す / 表の行が実在するケースを網羅していない / Why not の根拠が一時的な事実になっている形) |
| `docs-consistency` | rules/process/rule-upkeep.md「規約の更新」/ `rules-consistency` の docs 版(`docs/` へ新設・追記した記述が、同じファイルの既存の記述・参照形式と矛盾する / 両方が同時に成立する入力が実在する形。`rules-consistency` は `rules/` への追記のみが対象で `docs/` を含まない) |
| `subagent-control` | `implementation-flow`「サブエージェントの使い方」(検証エージェントが指示に反して実装を書き換えた / バックグラウンド起動の結果を取り逃した形) |
| `hook-environment` | `../../../hooks/README.md`「強制力の序列」(`echo hook-canary` が deny されず、`../../../hooks/` が発火しない実行環境だった形のうち、git hooks / CI の後工程が担保していて実害が無かった形。本来ブロック・検知するはずだった操作や欠陥が実際に素通りした形は `hook-environment-guard-miss`) |
| `hook-environment-guard-miss` | `../../../hooks/README.md`「強制力の序列」(同上のうち、PreToolUse / PostToolUse が発火しなかったことで、本来その場でブロック・検知するはずだった操作や欠陥が実際に素通りし、コミットへの混入・禁止コマンドの実行・レビューまでの検知漏れなど後工程まで残った形) |
| `tooling-rule-scope-gap` | rules/coding/coding.md「規約の適用範囲」(`rules/` の規律が `../../../hooks/` `.github/scripts/` などハーネス自身のツールにも及ぶかどうかが宣言されていない形。ネスト段数・重複禁止等の判断基準はあっても対象範囲が書かれておらず、対象を harness 自身のスクリプトへ広げると気づかれない) |
| `harness-process-drift` | `implementation-flow`「フェーズ 7: PR」/ rules/coding/coding.md「規約の適用範囲」(`.github/scripts/` や `../../../hooks/` へ新設・変更した検査内容が、対応する `rules/` の規範・`harness/githooks/README.md`「何が走るか」のどちらにも反映されず、CI でしか気づけない形。`tooling-rule-scope-gap` は「対象範囲の宣言」自体の欠落を指し、こちらは宣言済みの範囲内で**実際に新設した検査が手順書へ反映されていない**形) |
| `tool-behavior-unverified` | rules/coding/coding.md「外部の挙動は動かして確かめる」(シェル・CLI・パーサ・外部フォーマットの実際の挙動を、小さく実行して確かめないまま前提にして書いた形。heredoc の並び・PR 本文中のプレースホルダの記法・`git status --porcelain` の状態記号・設定ファイルが許可するフィールド・シェルの実行モード・`grep` の抽出条件などを含む) |
| `なし` | 既存の規約に対応が無い(＝規約の抜けの候補) |

---

## 書き方の例

````markdown
### 1. 新しく付けた接頭辞が、既存の別ドメインの語彙とかぶっていた

- 分類: `naming-prefix-collision`
- 出どころ: `レビュー（人）`
- 採否: `採用`
- 内容: `AssetPreviewCard` と名付けたが、`Asset*` はこのリポジトリでは「アセットパネルの
  一覧行」に使われている（`AssetList` / `AssetSearchField`）語彙で、この部品はカンバス上の
  プレビューだった。既存の接頭辞と対象が食い違っていたため `CanvasAssetPreview` へ改名した。
  `code-reviewer` は差分の中の名前だけを見ており、既存の `Asset*` と突き合わせていなかった
- 既存ルール: rules/naming/naming.md「名前と実体を一致させる」
- 次にどう防ぐか: 今回は記録のみ(1 回目)
````

``- 分類: `なし` `` の再発が 10 件に達したら語彙へ昇格させる
(`../../harness-growth/SKILL.md`「`なし` の逃し弁」)。
**この表を更新するのは `harness-growth` の 2c と逃し弁だけ**で、
各記録を書く時点(`harness-record`)では増やさない。

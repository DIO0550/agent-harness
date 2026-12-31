---
paths:
  - "**/*.swift"
---
# Swift の規約

Swift の規範。共通の規範（`rules/coding/coding.md` ほか）に足すもの。

## 共通の規範の読み替え

- `rules/naming/naming.md`「メソッド名を既存の語彙に揃える」: 値を組み立てる入口は `create` ではなく `init`（失敗しうるなら `init?` か `throws` の `init`）。
  別の表現から作り直す `from*` は変換先の型の `init` にし、値を保ったまま型だけを変えるならラベルを付けない `init(_:)`、
  それ以外は変換元を表すラベルを付ける。別の型の値を作って返すメソッド（ファクトリメソッド）は `make*` で始める（`x.makeIterator()`）
- `rules/naming/naming.md`「ファイル名」の 1 ファイル 1 関数: 型のメソッドと extension の中の関数はトップレベルの関数に数えない。
  型を宣言するファイルは型名、extension だけのファイルは `<型名>+<何を足すか>.swift` にする（準拠を足すならプロトコル名でよい）
- `rules/coding/coding.md`「イミュータブル」: 自前の関数の引数に `inout` を足さず、新しい値を返す（プロトコルの要件が `inout` を求めるもの（`hash(into:)` など）は対象外）。
  `mutating` のメソッドは引数ではなく自分の値を書き換えるもので、「引数で受け取った値を変更しない」の対象外
- `rules/comments/comments.md`「doc に書く項目」: doc は `///` で書き、`@param` / `@returns` / `@throws` ではなく `- Parameter <名前>:` / `- Returns:` / `- Throws:` を使う
- `rules/testing/testing.md`「配置と命名」: テストは実装のフォルダの `__tests__/` ではなく、テストのターゲットのフォルダ（SwiftPM なら `Tests/<ターゲット>Tests/`、
  Xcode なら `<ターゲット>Tests/`）に置く。ファイル名は `<対象><カテゴリ>Tests.swift` にする
- `rules/testing/testing.md`「テストの書き方: ネスト禁止」の「ファイル直下にテストをフラットに並べる」は、XCTest なら `XCTestCase` のサブクラス 1 つの中を、
  Swift Testing ならファイル直下に並べた `@Test` の関数、または型 1 つの中を、ファイル直下の並びとして読む。
  その中にテストを持つ型（`@Test` の関数を持つ型（`@Suite` の有無を問わない）・`XCTestCase` のサブクラス）を入れ子にしない

## 置き場所

- 振る舞いの置き場所は、そのデータを持つ型（struct / enum / class）のメソッド・プロパティ（`Calculator.area(of: rect)` ではなく `rect.area`）
- case の無い enum に static を並べた名前空間は、持ち主の型が無いステートレスな関数・定数だけに使う。型が持つべき不変条件・判定を static へ出さない
- テストでフェイクに差し替える境界は protocol で受け、static の関数にしない

## ネスト型

- 外側の型の文脈でしか意味を持たない型はネスト型にし、外側の型を名前空間にする。複数の型が共有する型はトップレベルに置く
- ネストは 2〜3 階層までにする
- ネスト型が標準の型と同じ名前（`Result`・`Error` など）を持つなら、外側の型の中では標準の型を `Swift.Result` のように書く

## 戻り値

- `@discardableResult` は、戻り値を無視するのが正当な使い方のとき（`self` を返して連ねる・取り除いた要素を返す）だけに付ける

---
paths:
  - "**/*.{ts,tsx,mts,cts}"
---
# TypeScript の規約

TypeScript の規範。共通の規範（`rules/coding/coding.md` ほか）に足すもの。

## 共通の規範の読み替え

- `rules/naming/naming.md`「ファイル名」の 1 ファイル 1 関数: 型と同名の `const`（下のコンパニオンオブジェクト）は
  関数を束ねる 1 つの値で、ファイル名は型名にする。このファイルにトップレベルの関数を足さない

## コンパニオンオブジェクト

型の振る舞いの置き場所は、型と同名の `const` オブジェクト（`type Span = …` と `const Span = { create, isEmpty, toText }`）。

- 型とその `const` は同じファイルに置き、型だけを別のファイルへ分けない
- `class` は使わない

## エラーと不在

- **例外を投げない。** 失敗しうる処理は `Result<T, E>` を、不在になりうる処理は `Option<T>` を返す
- `Result` / `Option` の型は 1 か所に持ち（無ければ最初に置く）、在／不在・成否の判定はその型の関数を通す
- 不在を表す戻り値に `T | undefined` / `T | null` を使わない
- `Result` の伝播は `map` / `flatMap` で書く
- 同じモジュールの中で `throw` と `Result` を混ぜない
- 例外を `Result` へ変換するのは、外部との境界のモジュールとテストだけ

## ジェネリクス

- **呼び出し側が型を決めるときだけ使う。** 選択肢を列挙できるなら直和にする
- 閉じた union への束縛は、実装が `T` の中身で実行時に分岐しないときだけ

## 値の語彙の表し方

- 語彙は union・テンプレートリテラル型で表す。単位付きの値は単位を型に含める
- 既存の定数から導出できるなら `as const satisfies` で導出する
- 自前で値の集合を定義するなら、定数オブジェクトと `(typeof Xs)[keyof typeof Xs]` で union を作る。
  union の型名は単数形、定数オブジェクトは複数形にし、同じファイルから export する
- 閉じたことは、不正な値が型検査で弾かれるのを確かめ、型のテスト（Vitest なら `expectTypeOf`）で固定する

## 状態の表し方

- 取りうる状態は判別可能な union で並べる（boolean や `Option` の組み合わせで表さない）
- 網羅は strict の下で、`switch` に `default` を置かず戻り値型に `undefined` を含めないことで型検査に強制させる。
  `never` への代入や網羅のためだけの対応表は使わない
- 検証込みの入口はコンパニオンオブジェクトの `create` で、失敗しうるなら `Result` / `Option` を返す
- 検証済み・解決済みなどの前提は boolean ではなく、構造の違う型への変換で表す。消費側は前提とする状態の型を引数で求める
- 構造が同じ型の別名（`type ResolvedProps = Props`）を作らない
- 狭い型への `as` は、実行時にその事実を成り立たせる処理の戻り値 1 か所だけにする
- ブランド型は構造で表せないときの最終手段にする
- 型の保証が仕様の一部なら、型のテストで退行を検知する

## 書き方

- ドメインの型は `Readonly` にする
- `any` を使わない
- `const` は SCREAMING_SNAKE_CASE ではなく PascalCase にする。対応表のキーを PascalCase にするのは、
  値が id や union の値そのもの（キーが値の別名）のときだけ
- フォルダを 1 つのモジュールにするなら `index.ts` を入口にし、外から内部のファイルを直接 import しない。
  `index.ts` から export するのは外に要るものだけ
- lint を抑えるコメント（`biome-ignore`・`eslint-disable`・`oxlint-disable` の類）を書かない。抑えたくなったらコードを直す

---
paths:
  - "**/*.{ts,tsx,mts,cts}"
  - "**/{vite,vitest,jest}.config.*"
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
- ブランド型は構造で表せないときの最終手段にする。書くなら `T & { readonly [Tag]: { readonly [K in Name]: true } }` の形の
  `Brand<T, Name extends string>` を 1 か所に置き（`Tag` は export しない `unique symbol`）、`as` で付けるのは `create` の中だけにする
- 型の保証が仕様の一部なら、型のテストで退行を検知する

## モジュールの公開口

`rules/structure/structure.md`「モジュールの公開口」の、TypeScript での表し方。

- フォルダを 1 つのモジュールにするなら、公開の範囲は入口の `index.ts` で表し、外からはそれだけを import する
  （サーバー・CLI・Lambda の本体など、実行の起点の `index.ts` は入口に数えない）
- 入口の `index.ts` は外に要るものの re-export だけにし、本体を書かない。モジュールの中のファイル（テストを除く）は自分の入口を import しない
- 型と同名の `const` は、`export { X }` で型と一緒に外へ出る。`const` を値として使わせないなら `export type { X }` にする
- `export type` にしても、`typeof X` で `const` のシグネチャはたどれる。隠すと決めた内部の依存を引数・戻り値に持つ関数は、
  公開する型の `const` ではなく、入口から出さないファイルに置く

## 外の形の型

`rules/structure/structure.md`「外の形とドメインの型を分ける」の、TypeScript での表し方。

- 外の形の型は `Wire<名前>`（`WireCard`）と名付け、ドメインの型との変換はその同名の `const` に置く
  （`WireCard.toCard(wire)`・`WireCard.fromCard(card)`）。ドメインの型の `const` に `fromWire`・`toWire` を置かない

## 書き方

- ドメインの型は `Readonly` にする
- `any` を使わない
- `const` は SCREAMING_SNAKE_CASE ではなく PascalCase にする。対応表のキーを PascalCase にするのは、
  値が id や union の値そのもの（キーが値の別名）のときだけ
- lint を抑えるコメント（`biome-ignore`・`eslint-disable`・`oxlint-disable` の類）を書かない。抑えたくなったらコードを直す

## テストランナーの対象

- テストランナーの設定で `.claude/worktrees/` を対象から外す。外さないと、エージェントの worktree にある別のブランチのテストまで拾い、
  手元の変更と関係なく落ちる。worktree の中で走らせたときは、そこのテストが走る形にする
  - Vitest（`vitest.config.*`。無くて `vite.config.*` に書いているならそのファイル）: `test.exclude` に `"**/.claude/worktrees/**"` を足す
    （未設定なら `[...configDefaults.exclude, "**/.claude/worktrees/**"]`）
  - Jest（`jest.config.*`）: `modulePathIgnorePatterns` に `"<rootDir>/.claude/worktrees/"` を足す。`testPathIgnorePatterns` で外すと、
    テストは外れても worktree の `__mocks__` が使われうる

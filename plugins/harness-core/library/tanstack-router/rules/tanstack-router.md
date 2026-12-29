---
paths:
  - "**/*.{ts,tsx,js,jsx}"
  - "**/tsr.config.json"
---
# TanStack Router の規約

TanStack Router（v1、React）の規範。共通の規範（`rules/coding/coding.md` ほか）と、置かれていれば `rules/react.md`・`rules/typescript.md` に足すもの。

## 共通の規範の読み替え

- `rules/naming/naming.md`「ファイル名」の 1 ファイル 1 関数: file-based routing のルートのファイルは、名前を Router が決める形
  （`__root.tsx`・`index.tsx`・`posts.$postId.tsx` など）にし、関数名に揃えない
- TypeScript なら、`rules/typescript.md`「エラーと不在」の「例外を投げない」と「同じモジュールの中で `throw` と `Result` を混ぜない」:
  `validateSearch` を関数で書くなら、検証の失敗は throw で表す（Router は throw を見て `errorComponent` を描く。`Result` を返すと、それが検証済みの値として扱われる）。
  Router に渡す関数のうち、`Result` を throw に直してよいのは `validateSearch` の中だけにする

## ルートの定義

- ルートツリーは file-based routing で生成し、`createRoute` と `addChildren` での手書きは、生成を使えない理由があるときだけにする
- 生成された `routeTree.gen.ts` は手で編集せずにコミットし、linter・formatter の設定で対象から外す。
  既定の見出しにある `eslint-disable` のコメントは、生成の設定（プラグインの引数か `tsr.config.json`）の `routeTreeFileHeader` で外す（抑制のコメントは生成物にも残さない）
- TypeScript なら、router を作るファイルで `Register` に `typeof router` を登録する（忘れてもエラーにならず、存在しないパスへの `Link` が型検査を通る）

## 対象のルートを絞る

- `useSearch`・`useParams` などは、ルートのファイルの中では `Route.useSearch()` のように `Route` から呼ぶ
- 決まった 1 つのルートの部品を別のファイルに分けたら、ルートの定義を import せず `getRouteApi` で読む
- `useSearch`・`useParams` のように値を読むフックの `from` には、その部品が必ずその下で描かれるルートを指定する（型が通っても、描かれた場所が違えば実行時に例外になる）。
  複数のルートで使い、読む値を持つ共通の親のルートが無い部品だけ `strict: false` を明示し、どの値も欠けうるものとして扱う
- TypeScript なら、`LinkProps` をそのまま props の型に使わず、行き先まで型引数で絞る。リンクの値を定数に置くなら、
  型注釈ではなく `as const satisfies LinkProps` で検査する

## search params

- search params は外から来る入力として、使うルートの `validateSearch` で検証と型付けをし、コンポーネントは検証済みの値だけを読む
- 不正な値は検証の失敗にし、`errorComponent` で受ける。既定値へ落とす（スキーマの `.catch()` など）のは、不正な値のときの既定値まで仕様が決めている項目だけにする
- 値が無いときの既定値だけを仕様が決めている項目は、欠落だけを埋める形（スキーマの `.default()` など）にする。既定値が無く、無くてよい項目は省略できるものとして宣言する

## loader

- loader が使う search params は `loaderDeps` で宣言する。`location` から直接読まない（Router のキャッシュのキーに入らず、値だけが変わっても loader が走らず前の結果が残る）
- `loaderDeps` は loader が使う値だけを返し、search 全体を返さない（関係の無い値が変わっても loader が走る）
- loader が使う `QueryClient` などの依存は、モジュールのスコープで作って `createRouter` の `context` で渡す。TypeScript なら、`createRootRouteWithContext` で型を宣言する（渡し忘れが型エラーになる）

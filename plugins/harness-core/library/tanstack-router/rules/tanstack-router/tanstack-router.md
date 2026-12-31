---
paths:
  - "**/*.{ts,tsx,js,jsx}"
  - "**/tsr.config.json"
---
# TanStack Router の規約

TanStack Router（v1、React）の規範。共通の規範（`rules/coding/coding.md` ほか）と、置かれていれば `rules/react/react.md`・`rules/typescript/typescript.md` に足すもの。

## 共通の規範の読み替え

- `rules/naming/naming.md`「ファイル名」の 1 ファイル 1 関数: file-based routing のルートのファイルは、名前を Router が決める形
  （`__root.tsx`・`index.tsx`・`posts.$postId.tsx` など）にし、関数名に揃えない
- TypeScript なら、`rules/typescript/typescript.md`「エラーと不在」の「例外を投げない」と「同じモジュールの中で `throw` と `Result` を混ぜない」:
  Router に渡す関数のうち、throw してよいのと、`Result`・`Option` を throw に直してよいのは、次の 4 つの中だけにする
  - `validateSearch` を関数で書くとき: 検証の失敗（Router は throw を見て `errorComponent` を描く。`Result` を返すと、それが検証済みの値として扱われる）
  - `params.parse`: 値の形が合わないときの `notFound()`（下の「path params」）
  - `beforeLoad`・`loader`: 別のルートへ送る `redirect()`、対象が無いときの `notFound()`、そのルートを描けなくする失敗（下の「遷移と失敗」）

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

## path params

- 形か取りうる値が決まっている param（数値の id・UUID・言語コードなど）は、その param をパスに持つルート（`$id` の区間を定義するルート）の `params.parse` で検証し、要るなら変換する。
  loader とコンポーネントは、子のルートのものも含めて検証済みの値だけを読む（子のルートの `params.parse` に置くと、親の loader が検証前の値で走る。
  `Number()` で変換するだけだと、不正な値が `NaN` のまま届く）
- 形が合わない URL を渡す別のルートが同じ位置に無いなら、形の合わない値は URL の指す対象が無いものとして、`params.parse` の中で `throw notFound()` する
  （そのルートの `beforeLoad`・`loader` は走らず、`notFoundComponent` が描かれる）。
  失敗を `Result` で返すと成功として扱われ、元の文字列のまま先へ進む。スキーマの `parse` をそのまま渡すと、失敗が `errorComponent` に届く
- 渡す別のルートが同じ位置にあるとき（`/posts/$postId` に対する `/posts/$slug` など）だけ、throw せずに `false` を返す。同じ位置で `params.parse` を持つルートが複数あるなら、どれも `false` を返す
  （throw では渡らず、ルートの並びによっては、別のルートに合う URL まで `notFoundComponent` になる。`false` は実験的な機能で、渡す先が無いと、そのルートではなく上の階層の `notFoundComponent` が描かれる）
- 値を変換するなら、URL の形へ戻す `params.stringify` も対で書く（無いと `String()` の形でリンクが作られ、`Date` などは元の形に戻らない。型検査では気づけない）
- `notFoundComponent` で読む param は、変換前の文字列のことがある（TypeScript の型は変換後のまま）ので、変換後の値として使わない
- `params.parse` は 1 回の遷移で何度も呼ばれるので、値の形だけを見る純粋な関数にする。対象があるかは loader で確かめる

## search params

- search params は外から来る入力として、使うルートの `validateSearch` で検証と型付けをし、コンポーネントは検証済みの値だけを読む
- 不正な値は検証の失敗にし、`errorComponent` で受ける。既定値へ落とす（スキーマの `.catch()` など）のは、不正な値のときの既定値まで仕様が決めている項目だけにする
- 値が無いときの既定値だけを仕様が決めている項目は、欠落だけを埋める形（スキーマの `.default()` など）にする。既定値が無く、無くてよい項目は省略できるものとして宣言する

## loader

- loader が使う search params は `loaderDeps` で宣言する。`location` から直接読まない（Router のキャッシュのキーに入らず、値だけが変わっても loader が走らず前の結果が残る）
- `loaderDeps` は loader が使う値だけを返し、search 全体を返さない（関係の無い値が変わっても loader が走る）
- loader が使う `QueryClient` などの依存は、モジュールのスコープで作って `createRouter` の `context` で渡す。TypeScript なら、`createRootRouteWithContext` で型を宣言する（渡し忘れが型エラーになる）

## 遷移と失敗

- `redirect()`・`notFound()` は return せずに throw する
  （`beforeLoad`・`loader` では return しても Router は同じに扱うが、通常の戻り値と見分けにくく、TypeScript ではその型が loader のデータや context の型に混ざる。
  `params.parse` で return すると、検証済みの値として扱われる）
- `redirect()`・`notFound()` を投げるのは `beforeLoad`・`loader` の本体だけにする（`params.parse` の `notFound()` は除く）。呼び出した先の関数は判定の結果を値で返す（投げると、どこへ遷移しうるかがルートの定義から読めない）。
  TanStack Query の `queryFn` からも投げない（`retry` の設定によっては、再試行が終わるまで遷移しない）
- コンポーネントの描画中にも投げない（`redirect()` は遷移せず `errorComponent` に届く。`notFound()` は届くが、描画を始めてから切り替わる）
- 複数のルートで同じ確認（ログインなど）をするなら、共通の親のルートの `beforeLoad` に置く（親が throw すると、子の `beforeLoad` も `loader` も走らない）
- そのルートを描けなくする失敗は throw し、`errorComponent` で受ける。失敗を値で返すと成功として扱われる
  （`beforeLoad` なら `loader` がそのまま走り、`loader` なら失敗の値がデータとしてコンポーネントに届く）
- 失敗として投げるのは `Error` にし、元の失敗の値は `cause` に入れる。`errorComponent` は、受け取った値を絞ってから読む（TypeScript の型は `unknown`）
- `loader` の戻り値を描画に使うルートで、一部が取れなくても描けるなら、その失敗は throw せず戻り値に値のまま入れ、コンポーネントで出し分ける
- typescript-eslint の `only-throw-error` を使うなら、設定の `allow` に `@tanstack/router-core` の `Redirect` と `NotFoundError` を足す

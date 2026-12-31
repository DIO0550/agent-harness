---
paths:
  - "**/*.{ts,tsx,js,jsx}"
---
# TanStack Query の規約

TanStack Query（v5）の規範。共通の規範（`rules/coding/coding.md` ほか）と、置かれていれば `rules/react/react.md`・`rules/typescript/typescript.md` に足すもの。

## 共通の規範の読み替え

- `rules/react/react.md`「state と ref」の「UI の状態と連打防止は `useState` と `disabled` で受ける」（`rules/react/react.md` が置かれているとき）:
  Query で扱う取得・送信の状態は自前の state に持たず、Query の状態で受ける。送信中の連打防止は `useMutation` の `isPending` を `disabled` に渡す
- TypeScript なら、`rules/typescript/typescript.md`「エラーと不在」の「例外を投げない」と「同じモジュールの中で `throw` と `Result` を混ぜない」:
  `queryFn`・`mutationFn` は失敗を throw / reject で表す（query は throw を見て `status` が `'error'` に遷移し、mutation の失敗は `error` の状態と `onError` に届く）。
  Query に渡す関数のうち、`Result` を throw / reject に直してよいのは、この 2 つの関数の中と、この 2 つの関数からだけ呼ぶ変換の関数（直す処理を 1 か所にまとめたもの）に限る

## QueryClient

- `QueryClient` はコンポーネントの本体で作らず、モジュールのスコープか `useState(() => new QueryClient())` で 1 回だけ作る

## 取得

- サーバーの状態の取得で、重複の排除と古い応答による上書きの対策を自前のフックに書かず、Query に任せる
- `fetch` を使う `queryFn` は `res.ok` を見て throw する（4xx・5xx でも reject しない）
- `queryFn` は `signal` を受け取り、`fetch` などに渡す。離脱しても結果をキャッシュに残したい重い取得では渡さない選択もある。
  `signal` を受け付けない SDK では `signal` を読まない（読むとキャンセル扱いで状態が戻るのに通信は続く）
- `useQuery` では、初回の表示（全面のスピナー・スケルトン）は `isPending`、再取得中の表示は `isFetching` で分け、`isFetching` で画面全体を置き換えない
- フォーカスでの再取得を止めたいときは、`refetchOnWindowFocus` を切る前に、データに合った `staleTime` を設定することを検討する
- トーストなど横断的なエラーの通知は、`QueryCache` の `onError` の 1 か所にまとめる

## Query Key

- `queryKey` には `queryFn` が依存する値をすべて入れる。ESLint を使うなら、`@tanstack/eslint-plugin-query` の `exhaustive-deps` で含め忘れを検出するよう設定する
- キーは持ち主の名（機能名。どの機能にも固有でないデータなら、その概念の名）→ 種別（`list`・`detail`）→ 具体値の順に並べ、無効化したい単位を前方一致で切り出せる形にする
- キーと `queryFn` は分けず、持ち主ごとに `queryOptions` のファクトリとして置き、キーはそこからだけ作る（コンポーネントに生のキーの配列を書かない）。
  階層の途中（無効化に使う単位）はキーだけを返し、末端だけを `queryOptions` にする
- どの機能にも固有でないデータのファクトリは、機能の外の、その概念のデータ取得を持つモジュールに置く
- 別の機能のファクトリの import は、機能どうしの import を禁じる lint の規則（参照してよいのは、直下の入れ子の機能の公開口だけ）を設定して止める
- 生のキーで別の機能のクエリを指すと、機能どうしの import を lint で制限していてもすり抜ける。ESLint を使うなら、`@tanstack/eslint-plugin-query`（5.96.0 以降）の
  `prefer-query-options` を有効にし、生のキーの配列を検出するよう設定する（`recommended` には入っていない）。`invalidateQueries`・`setQueryData` などに渡す、変数に入れたキー・`predicate` と、
  同じファイルの `useQueryClient()`・`new QueryClient()` から辿れない client（import・引数・コールバックの `context.client`）での呼び出しは検出されない

## mutation

- mutation の後は、関連するクエリを `invalidateQueries` で取り直すのを基本にする。レスポンスが更新後のエンティティを返すなら、
  詳細は `setQueryData` で書き込み、一覧など影響の広いものは invalidate する
- invalidate の Promise は `onSuccess`・`onSettled` から return し、取り直しが終わるまで `isPending` を保つ
- mutation を持つ機能が直接 invalidate・書き換えをするのは、参照してよいファクトリ（自分・直下の入れ子の機能・どの機能にも固有でないデータ）のクエリだけにする。
  兄弟など、それ以外の機能のクエリは、両方を使う上位がコールバックを差し込んで取り直す。コールバックは、取り直す相手ではなく起きたこと（`onOrderPlaced` など）で名付ける
- 差し込まれたコールバックは、`mutate(…, { onSuccess })` ではなく `useMutation` の `onSuccess`・`onSettled` から呼ぶ（`mutate` の側は、呼び出したコンポーネントがアンマウントされると呼ばれない）。
  コールバックの Promise も、自分の invalidate と `Promise.all` でまとめて return する（差し込む上位の側も、invalidate の Promise を return する）
- 楽観的更新は、表示する箇所が 1 つ（同じコンポーネントか `useMutationState` で届く範囲）なら `variables` を描く方式にし、
  複数の箇所へ一斉に反映したいときだけキャッシュを書き換える方式にする
- キャッシュを書き換える方式では、`onMutate` の最初の `cancelQueries`・現在の値の退避・`setQueryData`・`onError` での復元・`onSettled` での invalidate をそろえて書く
- キャッシュを書き換える方式で、同じデータへの mutation が並行しうるなら、`mutationKey` と `queryClient.isMutating()` で invalidate を最後の 1 つに絞る

## テスト

- テストごとに `QueryClient` を作って wrapper で渡し、テストの間で使い回さない
- テストの `QueryClient` は query の `retry` を切る（`retry: false`）
- クエリごとにリトライ回数を変えるなら、`useQuery`・`queryOptions` に直書きせず `QueryClient` の側（`setQueryDefaults` など）に置く
  （直書きした値には `defaultOptions` が効かず、テストで `retry: false` に切れない）

## SPA で TanStack Router の loader と併用するとき

- loader は Query のキャッシュを埋めるだけにし、描画する側は同じ `queryOptions` を `useQuery`・`useSuspenseQuery` で購読する（`useLoaderData` だけで読まない）
- キャッシュの鮮度の判断は Query の `staleTime` に一本化し、Router の `defaultPreloadStaleTime` を 0 にする
- 対象が無いことをルートの `notFoundComponent` で見せるなら、`queryFn` の失敗にせず `undefined` 以外の値（`null` など。TypeScript なら `Option`）で返し、
  loader の本体でその値を見て `throw notFound()` する（上の「埋めるだけにし」の例外。404 の応答は、`res.ok` を見て throw する前に分ける。
  `queryFn` の失敗にすると `errorComponent` に届く。`undefined` を返すのも失敗として扱われる）。描画する側にも不在の枝を書き、`notFoundComponent` と同じ表示を描く
  （表示した後の取り直しで不在に変わっても、loader は走らず `notFoundComponent` に切り替わらない）
- 取れなくてもルートを描けるデータは、loader で取得の失敗を捨てて（`.catch` など）キャッシュを埋め、コンポーネントは `useQuery` の `error` の状態で失敗を受ける
  （loader で捨てないときと、内側にエラー境界を置かずに `useSuspenseQuery` で読むときは、ルート全体が `errorComponent` になる）

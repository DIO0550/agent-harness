---
name: verify-storybook
description: "Storybook を使うリポジトリで、静的ビルドした Storybook の story を実ブラウザで操作・撮影し、期待どおりかを確かめて PNG と report.json を残す。UI の変更を目で確かめるとき、Issue に書かれた UI の操作を再現するとき、ドラッグ中など操作の途中の見え方を撮るときに使う。Storybook の無いリポジトリでは使わない。"
---

# Storybook の story を実ブラウザで確かめる

対象リポジトリに `harness/flow/verify-storybook.md` があれば先に読み、そこが足す・置き換える手順に従う。食い違えば `harness/flow/` が勝つ(決まりと理由は `${CLAUDE_PLUGIN_ROOT}/README.md`)。

対象の story・操作・期待する見え方を先に決める。操作による状態の変化を確かめるなら、固定の props の単体の story ではなく、操作を受けて状態が変わる画面を組んだ story を選ぶ。

## 前提

- **Node 22 以降。** CDP を node 組み込みの `WebSocket` で話す(21 以前には無い)。npm の依存は無い
- **Chrome / Chromium。** `CHROME_BIN`、無ければ PATH の `google-chrome`・`google-chrome-stable`・`chromium`・`chromium-browser` の順に、`--version` が通るものを使う
- **root で走らせるなら、`--no-sandbox` を足して Chrome を起動するラッパを `CHROME_BIN` に渡す。** Chrome は root では `--no-sandbox` 無しに起動しない。スクリプトは `--no-sandbox` を自動では足さない(開くのは取り込み側のコードで、sandbox を外すかは環境の持ち主が選ぶ)。外していなければ `kind: browser-start` で止まる
- **対象のコミットから作った静的 Storybook。** ビルドは取り込み側の `package.json` のスクリプト(例: npm なら `npm run build-storybook -- --output-dir <DIR>`、pnpm なら `--` を渡すとそのままスクリプトへ届くので `pnpm run build-storybook --output-dir <DIR>`)か、入れ済みの `storybook` で行う。`npx` などで取ってきて走らせない。既にある静的ビルドは、対象のコミットから作ったものと分かるときだけ使い回す

## 走らせる

```bash
node "${CLAUDE_PLUGIN_ROOT}/skills/verify-storybook/scripts/verify-storybook.mjs" \
  --storybook-dir <静的 Storybook のディレクトリ> --story <story の ID> [--steps <操作ファイル>] [--out <出力先>]
```

- **`--story ID` の代わり**: `--title <title> --name <name>`(完全一致で 1 つに決まらなければ止まる)。ID は `<DIR>/index.json` の `entries` で引く
- **`--out DIR`**: `report.json` と PNG の置き場。既に `report.json` があれば上書きせず 1 で終わる。省略すると新しい一時ディレクトリに置き、場所は報告の `reportPath` に出る
- ビューポートは 1280×720 で固定。story が 10 秒以内に描画を終えなければ止まる

## 操作を書く

`--steps FILE` に手順の JSON 配列を渡す。手順は配列の順に走り、1 つでも期待と違えばそこで止まり、後の手順は走らせない。要素は 1 つに決まる CSS セレクタ(できれば `aria-label` など)で指す。

| `kind` | フィールド |
| --- | --- |
| `click` / `double-click` | `selector` |
| `fill` | `selector`、テキストの入力欄に入れる `value` |
| `press` | `key`(Enter / Escape / Tab / Backspace) |
| `pointer-down` | `selector`、または画面内の `x` と `y` |
| `pointer-move` | `x` と `y`、または今の位置からの `dx` と `dy` |
| `pointer-up` | 省くと今の位置。位置を指すなら `x` と `y` |
| `expect-visible` | `selector` と、何を確かめるかを書く `description` |
| `expect-text` | `selector`、前後の空白を除いた文言と完全一致させる `expected`、`description` |
| `capture` | 拡張子の無い一意な画像名 `name`(英数字で始め、英数字・`-`・`_`)と `description` |

```json
[
  { "kind": "click", "selector": "[aria-label='追加']" },
  { "kind": "expect-text", "selector": "[aria-label='件数']", "expected": "1", "description": "追加で件数が増える" },
  { "kind": "capture", "name": "added", "description": "追加した後の画面" }
]
```

ドラッグ中を撮るなら `pointer-down` → `pointer-move` → `capture` → `pointer-up` の順に並べる。`capture` が 1 つも無ければ、全手順を終えた画面を `final.png` に撮る。静止画だけなら `--steps` を省いてよい。

## 結果の読み方

終了コードは、`--help` だけを渡したときを除き「確かめて通った」ときだけ 0。引数の誤りは報告を書かず、使い方を標準エラーに出して 1。`--out` に `report.json` が既にあるとき・`--out` や `report.json` を作れない・書けないときも報告を書かず、理由を標準エラーに出して 1。それ以外の 1 は `report.json` の `kind` で読む。

| `kind` | 何が起きたか | 呼んだ側がすること |
| --- | --- | --- |
| (無し・`status: passed`) | 全手順が期待どおり | PNG を目で見て、証拠を残す |
| `step-failed` | `step` 番目の手順が期待と違った・操作や撮影ができなかった(`expected` / `observed`・それまでの `screenshots`) | 確かめた結果の NG として扱う |
| `render-error` | story が描画エラーを出した・ページを開けなかった(`message`) | 確かめた結果の NG として扱う |
| `render-timeout` | 10 秒以内に描画が終わらなかった | 確かめた結果の NG として扱う(重い描画なら story を見直す) |
| `invalid-input` | 操作ファイルが読めない・JSON の配列でない・未対応の操作か欠けた引数・撮影名の重複 | 操作ファイルを直して走らせ直す |
| `index-unreadable` | `--storybook-dir` に `index.json` が無い・読めない(ディレクトリが無い場合も)・`index.json` がオブジェクトの `entries` を持たない(古い形式の index) | 静的 Storybook をビルドし直す・パスを確かめる。`entries` が無いならビルドし直しても変わらないので、`entries` を書く版の Storybook でビルドする |
| `not-found` | 指した ID / title と name の story が無い(docs は選ばない) | `index.json` で ID を確かめる |
| `ambiguous` | title と name が 2 つ以上の story に当たる(`ids` に候補) | `--story` で 1 つを選ぶ |
| `websocket-unavailable` | node に `WebSocket` が無い(Node 21 以前) | **確かめられなかった**として人に返す(確かめたことにしない)。Node 22 以降で走らせ直す |
| `chrome-not-found` | Chrome / Chromium が見つからない | **確かめられなかった**として人に返す。入れるか `CHROME_BIN` で指す |
| `browser-start` | Chrome が起動しない・CDP のポートが 15 秒以内に開かない(`message` と、`stderr` に Chrome の標準エラーの末尾。root で `--no-sandbox` が無いと `Running as root without --no-sandbox is not supported`) | **確かめられなかった**として人に返す。root なら前提のラッパを渡す |
| `runtime-error` | 上のどれでもない例外(`message`) | **確かめられなかった**として `message` を添えて人に返す |

## 何を確かめたか残す

1. **報告を読む。** `report.json` で選ばれた story と、各確認の期待と観測値を見る。止まったなら、撮影済みの画像と止まった理由を見る
2. **PNG を目で見る。** 崩れ・重なり・はみ出しが無く、意図した見え方か(ドラッグ中なら操作の対象が映っているか)を確かめる。自動の確認が通っただけでは目で見た代わりにならない
3. **証拠を残す。** 作業ログや PR に、走らせたコマンド・確かめた対象・結果と画像を添える

# GitHub Actions の許可の設定

`rules/process/github-actions.md` の「公式の action だけを、commit SHA で固定」を、GitHub の設定で縛る。
**エージェントは設定を変えない。** 「公開か非公開かを見る」と「止まりうるものを調べる」だけを走らせ、人へ渡すのは、その結果と、「設定する」「確かめる」のコマンド。

`<owner>/<repo>` は `harness-init` では Step 2 の `.git/harness-init/detect.json` の `github`、`harness-sync` では `python3 "${CLAUDE_PLUGIN_ROOT}/scaffold/detect.py" .` の出力の `github`。`null` なら人に聞く。コマンドは、`<owner>/<repo>` を置き換えてから走らせ、渡す。

## 公開か非公開かを見る

```bash
gh api 'repos/<owner>/<repo>' --jq .private
```

`false` が公開、`true` が非公開。例外の一覧(`patterns_allowed`)が効くのは公開リポジトリだけ。取れなければ `確かめられない` として、公開と非公開の両方の形を渡す。

## 止まりうるものを調べる

リポジトリのルートで走らせる。何も出なければ、このリポジトリに直に書いた `uses:` で止まるものは見つかっていない。

```bash
git grep --untracked -nE "^[^#]*(^|[[:space:]{,])[\"']?uses[\"']?[[:space:]]*:([[:space:]]|\$)" -- .github/workflows ':(glob)**/action.yml' ':(glob)**/action.yaml' |
  grep -vE "uses[\"']?[[:space:]]*:[[:space:]]+[\"']?([.\$]/|(actions|github)/[^@[:space:]]+@[0-9a-f]{40}([\"'[:space:],}]|\$))"
```

- `--untracked` を付けるのは、書き出したばかりでまだ `git add` していないワークフローも見るため
- 出たものは、公式に替える・CLI に替える・SHA で固定する・例外にする、のどれかを人が決める。同じ持ち主の action を SHA で固定したものは対応不要
- `stack-checks.yml` の `pnpm/action-setup` と `oven-sh/setup-bun` は、`harness-init` が書き出したもの。例外として残す
- 拾わない形: 1 行に `uses` が 2 つあり片方が公式の SHA 固定 / `? uses` の形 / `uses` より前に `#` がある行
- **出るのは、このリポジトリに直に書いた分だけ。** SHA 必須の設定は、呼び先(composite action・再利用ワークフロー)の中の `uses:` にも効く。呼び先は、使っている SHA(再利用ワークフローは参照先の版)の定義を開いて中の `uses:` を見る。固定されていなければ、固定済みの版へ上げるか CLI に替える

## 設定する

管理権限のある人が、止まりうるものを片付けてから、この順に流す。`allowed_actions` が既に `selected` なら、先に「確かめる」の 2 本目で今の一覧を控え、残すものも 2 本目の `PUT` に渡す。

```bash
gh api -X PUT 'repos/<owner>/<repo>/actions/permissions' -F enabled=true -f allowed_actions=selected -F sha_pinning_required=true
gh api -X PUT 'repos/<owner>/<repo>/actions/permissions/selected-actions' -F github_owned_allowed=true -F verified_allowed=false -F 'patterns_allowed[]'
```

- 公開で例外がある: 末尾の `-F 'patterns_allowed[]'` を `-f 'patterns_allowed[]=pnpm/action-setup@*'` の形に替え、1 件ごとに足す(`stack-checks.yml` に書き出されたものも含む)
- 非公開: 末尾の `-F 'patterns_allowed[]'` を外す。例外がある間は、1 本目の `selected` を `all` にして流し、2 本目は流さない(SHA の固定だけを縛る)
- 画面なら Settings → Actions → General の「Allow <持ち主>, and select non-<持ち主>, …」・「Allow actions created by GitHub」・「Require actions to be pinned to a full-length commit SHA」

## 確かめる

2 本目は `allowed_actions` が `selected` のときだけ流す。設定した値が出ることを見たら、ワークフローを一度走らせて通ることを見る。

```bash
gh api 'repos/<owner>/<repo>/actions/permissions'
gh api 'repos/<owner>/<repo>/actions/permissions/selected-actions'
```

## 渡す

公開か非公開か、止まりうるもの(`ファイル:行` と、選べる対応)、公開・非公開と例外に合わせた「設定する」「確かめる」のコマンドを渡す。続けて、次を書く。

- 同じ持ち主とリポジトリ内の action は、この設定でも許される(同じ持ち主のものにも SHA の固定は要る)
- 別の持ち主の再利用ワークフローも許可の一覧に要る。再利用ワークフローの**参照そのもの**はタグのままでも SHA の設定で止まらない(中の `uses:` は止まる)
- 組織の方針が優先される。設定は差分に出ない

---
name: harness-init
description: "新しいリポジトリへハーネスを入れる。スタック・構成を調べ、コードから分からないことだけを人に聞いて、AGENTS.md(CLAUDE.md はその symlink)・rules/・harness/ の骨組み・git hooks・CI・プラグインの有効化設定を書き出し、一度走らせて確かめてから渡す。「ハーネスを入れて」「harness-init」「このリポジトリにハーネスを導入して」といった依頼で、人が /harness-init で起動する。既に入っているリポジトリの更新には使わない(`harness-sync` を使う)。"
disable-model-invocation: true
---

# ハーネスを入れる

対象リポジトリに `harness/flow/harness-init.md` があれば先に読み、そこが足す・置き換える手順に従う。食い違えば `harness/flow/` が勝つ(決まりと理由は `${CLAUDE_PLUGIN_ROOT}/README.md`)。

決まった部分(検出・書き出し・食い違いの判定)は `${CLAUDE_PLUGIN_ROOT}/scaffold/` のスクリプトが持つ。
**このスキルが持つのは、人に聞くこと・食い違いを人に渡すこと・一度走らせて確かめることだけ。**
スクリプトの出力を手で書き換えない・書き出すファイルを手で作らない(書き出したもの(conflict を残したパスは
そのとき生成した中身)の sha256 を `harness/scaffold.json` に残し、`harness-sync` がそれを読むため)。

**既存のファイルは上書きしない。** 食い違うものは差分を見せ、人が選んだ手順だけを行う。

各手順のコマンドは、対象リポジトリのルートで**それぞれ単独の Bash 呼び出しとして**走らせる。シェル変数は
呼び出しをまたいで残らないので、手順の間で受け渡すファイル(`detect.json` / `answers.json`)は固定の
作業ディレクトリ `.git/harness-init/` に置く(作業ツリーの外なので `git status` に出ない)。

---

## Step 0: 前提を確かめる

```bash
test -f "${CLAUDE_PLUGIN_ROOT}/scaffold/detect.py" && echo ok
```

`ok` が出なければ止まる(`${CLAUDE_PLUGIN_ROOT}` が置き換わっていない・プラグインが古い)。
空のまま先へ進むと、スクリプトのパスが `/scaffold/detect.py` になって別の失敗に見える。

## Step 1: 作業ツリーが clean か

```bash
test "$(git rev-parse --show-toplevel)" = "$(pwd -P)" && test -d .git && echo root-ok
git status --porcelain
```

`root-ok` が出なければ止まる(リポジトリのルートにいない・`.git` がディレクトリでない worktree などで、
作業ディレクトリ `.git/harness-init/` を置けない)。`git status` の出力があれば止まり、commit か stash を
人に頼む。書き出したものと元からあった変更が混ざると、人が差分を確かめられない。

## Step 2: 調べる

```bash
mkdir -p .git/harness-init
python3 "${CLAUDE_PLUGIN_ROOT}/scaffold/detect.py" . >.git/harness-init/detect.json; echo "exit=$?"
cat .git/harness-init/detect.json
```

- exit 3: Python 3.11 以上が要る(`tomllib`)。標準エラーの版を人に伝えて止まる
- exit 0: `stacks` / `package_manager` / `check_commands` / `ambiguous` / `github` を読む。
  **`detect.json` は加工せずに Step 5 へ渡す**(上書きは answers で行う)

## Step 3: 聞く(1 回にまとめる)

コードから分からないことだけを、1 つのメッセージで聞く。

1. **何を作るリポジトリか、1 行**(`summary`。必須)
2. `ambiguous` の各項目(下の表の答えのキーで受ける)
3. `check_commands` がこれでよいか(push 前に走らせる検査。library に CI の準備手順があるツールのものは CI でも走る。足す・外すなら答えで置き換える)
   - `swift test` は、テストが 1 件も無いパッケージでは失敗する。無ければ外す
   - iOS など Apple の SDK が要る Swift パッケージは、`stack-checks.yml` の runner(Linux)で通らない。`swift build` / `swift test` を外し、代わりに
     `xcodebuild` のコマンド(下の「`xcodebuild` のコマンドの形」)を書く。CI では `stack-checks-macos.yml`(macOS の runner)で走る。pre-push では Mac 以外は飛ばす
   - Maven・Gradle の検査は、CI ではルートの `.java-version` の JDK(無ければ runner の既定。`ubuntu-24.04` では 17)、pre-push では
     手元の JDK で走る。CI の版を決めたいなら `.java-version` を置く
   - npm・pnpm・yarn・bun の検査は、CI ではルートの lockfile から依存を入れた後に走る。`package.json` と食い違えば落ちる。
     lockfile が無いと、npm・pnpm・yarn 2 以降は落ち、yarn 1 と bun は版を固定しないまま通るので、コミットしてあるかを確かめる
     - yarn・bun は、ルートの `package.json` の `packageManager` に版を書く(`"yarn@4.11.0"` の形)。pnpm は同じ `package.json` の
       `devEngines.packageManager`(`name` が `pnpm` で `version` があれば優先)か `packageManager` に書く。無ければ CI は落ちる
     - Node は、ルートの `.nvmrc`・`.node-version`・`package.json` のうち先にあるファイルの版を使う。そこに版が無ければ runner の既定。bun の検査では選ばず、runner の既定のまま
     - ルートの lockfile で依存が入らない package の検査(workspace に入っていない `web/` への `npm --prefix web run test` など)は、CI で落ちる。次から選んでもらう。はじめの 2 つはルートの `package.json` と lockfile が要る
       - その package をルートの workspace に入れる
       - ルートの script の中でその package の依存も入れ(`npm --prefix web ci && npm --prefix web run test`)、その script を検査コマンドにする
       - `check_commands` から外す(pre-push でも走らなくなる)
4. Issue の `flow:*` ラベル(`flow:feature` / `flow:bugfix` / `flow:perf` / `flow:refactor` / `flow:investigation`)を
   作るか(作るのは Step 8 で人が行う)

| `ambiguous` の kind | 何が曖昧か | 答えのキー |
| --- | --- | --- |
| `package-manager` | `packageManager` 欄が無く、lockfile が 2 種類以上ある(検査コマンドの `<pm> run` が決まらない) | `check_commands` |
| `test-script` | `test:run` が無く `test` だけある(watch で止まらないか分からない) | `check_commands` |
| `nested-manifest` | workspace に数えられない `package.json` / `Cargo.toml` がある | `check_commands` |
| `nested-xcode-project` | ルートに `Package.swift` も Xcode プロジェクトも無く、`candidates` のルートより下にだけ `*.xcodeproj` / `*.xcworkspace` がある(React Native の `ios/` など。Swift の規約を入れるか分からない) | `stacks`。detect の値を置き換えるので、入れるなら detect の `stacks` に `swift` を足した全部、入れないなら detect の `stacks` のまま書く。入れるなら `xcode-scheme` と同じ 3 つを聞き、`check_commands` も書く(候補にスキームは出ないので、`<path>/xcshareddata/xcschemes/` を見る) |
| `xcode-scheme` | ルートに Xcode のプロジェクトがあり、どのスキームをどう検査するか決まらない。`schemes` は `path` の中に置かれた共有スキーム | `check_commands`。次の 3 つを聞いて `xcodebuild` のコマンドを組む。(1) project か workspace か。CocoaPods なら workspace。workspace の `schemes` が空でも、中の project のスキームを使える (2) スキーム。どの候補にも無ければ、Xcode で共有(Shared)してコミットしてから Step 2 をやり直す (3) テストまでか、ビルドだけか。対象は macOS か iOS Simulator か。CI は macOS の runner で走り、private のリポジトリでは Linux より 1 分あたりの料金が高いことも伝える |
| `pnpm-workspace` | `pnpm-workspace.yaml` の `packages` をブロック形式で読めない | `check_commands` |
| `unreadable-manifest` | スタックの判定に読むマニフェスト(ルート・workspace の `package.json`、ルート・`src-tauri` の `Cargo.toml`、java のときのビルドファイル(`pom.xml`・`build.gradle`・`build.gradle.kts`・`libs.versions.toml`))のうち `path` のものが、あるのに読めない | 無し。人が直してから Step 2 をやり直す |
| `unreadable-directory` | `path` のディレクトリ(`.` はルート自身)の中を読めず、下のマニフェスト・ビルドファイル・`*.java`・`*.xcodeproj` / `*.xcworkspace`・共有スキームを数えていない | `check_commands`。検出漏れのスタックがあれば `stacks` も。読めるようにして Step 2 をやり直してもよい |
| `gradle-wrapper` | ルートに Gradle のビルドファイルか設定ファイルがあるのに `gradlew` が無い(どの版の Gradle で検査するか決まらない) | 推奨は、wrapper を足して(`gradle wrapper`)Step 2 をやり直す。足さないなら `check_commands`。`gradle check` は pre-push だけで走る(CI には入らず `ci-unprepared` に出る) |
| `unexecutable-wrapper` | `candidates` の `mvnw` / `gradlew` に、作業ツリーか git の index で実行権が無い。作業ツリーに無ければ pre-push が「無いため飛ばします」と出して検査せず、index に無ければ CI が落ちる | 推奨は、`chmod +x <名前>` と `git update-index --chmod=+x <名前>` をコミットして Step 2 をやり直す。直さないなら `check_commands` |

`xcodebuild` のコマンドの形(`<…>` を埋める。workspace なら `-project '<path>'` を `-workspace '<path>'` に、Xcode のプロジェクトが無く
`Package.swift` だけなら `-project '<path>'` を外す。その `<スキーム>` は Mac の `xcodebuild -list` で見る):

```bash
# macOS のテスト
xcodebuild test -project '<path>' -scheme '<スキーム>' -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO
# iOS Simulator のテスト。<機種> は手元の Mac と CI の runner(macos-26)の両方にあるもの(例: iPhone 17)
xcodebuild test -project '<path>' -scheme '<スキーム>' -destination 'platform=iOS Simulator,name=<機種>' CODE_SIGNING_ALLOWED=NO
# iOS のビルドだけ
xcodebuild build -project '<path>' -scheme '<スキーム>' -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO
```

CI は `pod install` を走らせない。`Pods/` をコミットしていない CocoaPods のリポジトリでは、CI の `xcodebuild` は落ちる見込みだと伝える。

`check_commands` の答えは detect の値を丸ごと置き換え、答えのキーが `check_commands` の項目をすべて解いた扱いにする。

- detect の値のうち残すもの(`swift build`・`swift test` など)も含めた全部を書く。`xcodebuild` を入れないなら、detect の値をそのまま書く
- **すべての項目の答えを人から得てから書く。** 「直して Step 2 をやり直す」を選んだ項目が 1 つでもあれば、answers を書かずに先に直す

答えを `.git/harness-init/answers.json` に書く。answers は object で、キーは `summary`(必須。空白だけでない
1 行)・`stacks`(文字列のリスト)・`check_commands`(文字列のリスト)だけ(`stacks` と `check_commands` は
detect の値を上書きする)。形の誤り・知らないキー・解いていない `ambiguous` があると、次の Step の
スクリプトが exit 2 で理由を出す。ほかに exit 2 になるのは次の 2 つ。

- library に誤りがあると、`check-library` の種別を出して exit 2 になる。answers では直せないので、出た行を人へ報告して止まる
- 検査コマンドが Actions の式 `${{` を含むと、そのコマンドを出して exit 2 になる。answers の `check_commands` で書き換える

## Step 4: ブランチを切る

保護ブランチ(`main` など)の上なら `harness-init` 用のブランチを切る。

## Step 5: 書き出す前に見る

```bash
python3 "${CLAUDE_PLUGIN_ROOT}/scaffold/scaffold.py" plan . --detect .git/harness-init/detect.json --answers .git/harness-init/answers.json
```

```bash
python3 "${CLAUDE_PLUGIN_ROOT}/scaffold/scaffold.py" diff . --detect .git/harness-init/detect.json --answers .git/harness-init/answers.json
```

`plan` の `actions` を表にして見せる(path / action / reason)。

| action | 意味 |
| --- | --- |
| `create` | 無いので書き出す |
| `same` | 既に同じ中身がある。何もしない |
| `merge` | `.claude/settings.json` に元のキーを残してプラグインの 2 つのキーを足す |
| `conflict` | 既に違う中身がある。**書き出さない** |
| `unsupported-stack` | そのスタックの規範がまだライブラリに無い。共通の規範だけを置く |
| `ci-unprepared` | library にそのツールの CI の準備手順が無い。そのツールの検査コマンドは CI に入れず、pre-push だけで走る |

`conflict` があれば `diff` の出力を貼り、パスごとに人に選んでもらう。エージェントが行うのは人が選んだ
手順だけ。終わったら `plan` を取り直し、`conflict` が残っていない(または残すと人が決めた)ことを
確かめてから Step 6 へ進む。

| conflict のパス | 選んでもらうこと |
| --- | --- |
| `AGENTS.md` | 生成した中身の `@rules/` の行と節を既存の `AGENTS.md` へ手で足す(**足さないと `rules/` がロードされない**) |
| `CLAUDE.md`(reason `not-symlink`) | 中身を `AGENTS.md` へ移してから、`CLAUDE.md` を `AGENTS.md` への symlink に置き換える |
| `.claude/rules`(reason `not-symlink`) | 次のどちらか。(1) 既存の中身を `rules/` へ移し、`.claude/rules` を `../rules` への symlink に置き換える(推奨)。(2) 既存を残し、paths 付きの各規約について `ln -s ../../rules/<名前>.md .claude/rules/<名前>.md` を置く。入れ子の規約は階層 1 つごとに `../` を 1 つ足す(`rules/<フォルダ>/<名前>.md` なら `ln -s ../../../rules/<フォルダ>/<名前>.md .claude/rules/<フォルダ>/<名前>.md`)。(2) を選べるのは、既存の `.claude/rules` に paths の無い規約が無いときだけ(あると Claude Code が常に読むのに ratchet が数えない)。あれば (1)。どちらも ratchet の `-ef` の照合を通る。paths 付きの規約があるときにどちらも選ばないと、ratchet が exit 2 で止める |
| `.claude/rules`(reason `differs`) | 別の場所を指す symlink。指す先に規約があれば `rules/` へ移してから、`.claude/rules` を `../rules` への symlink に張り直す |
| `.claude/settings.json` | 該当キー(`enabledPlugins` / `extraKnownMarketplaces.agent-harness`)を人が直す |
| `rules/` ほか | 既存を残すか、生成したもので置き換えるか |

## Step 6: 書き出す

```bash
python3 "${CLAUDE_PLUGIN_ROOT}/scaffold/scaffold.py" apply . --detect .git/harness-init/detect.json --answers .git/harness-init/answers.json
```

書くのは `create` と `merge` だけ。出力の `actions` は Step 8 で渡す一覧に使う。

## Step 7: 一度走らせる

### push 前検査を配線する

別のフックが効いているかの判定は `wire-githooks.sh` が持ち、効いていれば何も書かずに通知を出す。

```bash
CLAUDE_PROJECT_DIR="$PWD" bash "${CLAUDE_PLUGIN_ROOT}/hooks/wire-githooks.sh" </dev/null
```

```bash
test "$(git rev-parse --git-path hooks)" -ef harness/githooks && test -x harness/githooks/pre-push && echo hooks-wired
```

- `hooks-wired` が出た: 配線できた
- 通知も `hooks-wired` も出ない: `harness/githooks/` の `set-hooks-path.sh` か `pre-push` が無いか、`pre-push` に実行権が無い
- 「向けられなかった」という通知: その文に従って原因を見る
- 「別の git フックの置き場か、フックを切る指定」という通知: **利用者が選ぶ前に上書きしない。** 次の出力を見せて、下の表から選んでもらう。答えが無ければ残す

```bash
git config --show-origin --get core.hooksPath
git rev-parse --git-path hooks
```

1 行目に出どころだけが出て値が空なら「フックを切る指定がある」とだけ伝える。それ以外なら、置き場にあるフックの名前も見せる。

| 選択 | すること |
| --- | --- |
| 残す | 何も変えない。push の前に `bash harness/githooks/pre-push` を手で走らせてもらう |
| 残して、今のフックから呼ぶ | 下の手順で、今の `pre-push` に `harness/githooks/pre-push` を呼ばせる。フックを切る指定があるときと、設定の出どころか置き場そのものがこのリポジトリの外のとき(global・system・環境変数・外のフォルダを指す絶対パス)は選べない |
| 向け直す | このリポジトリでは今の置き場のフックが**すべて**止まると伝えてから `bash harness/githooks/set-hooks-path.sh` を走らせ、上の `hooks-wired` のコマンドで確かめる。出なければ、`harness/githooks/pre-push` が無いか実行権が無い、または別の値が勝っている(`${CLAUDE_PLUGIN_ROOT}/hooks/README.md`「カバー範囲と残る穴」の「`set-hooks-path.sh` では変わらない値」)。インストールの後処理が `core.hooksPath` を書くなら、そこも直さないと次のインストールで戻る |

「今のフックから呼ぶ」の手順:

1. 足す先を決める。今の `pre-push` が管理ツールの生成物なら、その元のファイル(husky v9 なら `.husky/pre-push`)にする。`pre-push` が無ければ作り、git が直接走らせるファイルなら実行権も付ける。既にあって実行権だけが無いなら、付けると元の中身も動き出すと伝え、確かめてから付ける
2. 標準入力を読む処理と、途中で抜ける処理(`exit`・`exec`)のどちらよりも前に、次の 1 行を足す。シェルスクリプトでないファイル(別の言語・YAML・JSON)には、同じこと(ファイルがあるときだけ走らせる・標準入力を渡さない・失敗したら push を止める)をその書き方で書く。書けなければ「残す」にする

   ```sh
   if [ -f harness/githooks/pre-push ]; then bash harness/githooks/pre-push </dev/null || exit 1; fi
   ```

3. `git hook run pre-push </dev/null`(git 2.36 以上。元の中身も走る)で、`harness/githooks/pre-push` の出力(`pre-push: ` で始まる行)が出ることを確かめる。`git push --dry-run` は、リモートへの接続が要り、元のフックへ本番と同じ入力が渡るので使わない

### 検査を走らせる

次をすべて走らせ、終了コードと出力の末尾を控える。1 つでも 0 以外なら、直すか人に渡すかを決めるまで
Step 8 へ進まない。

```bash
bash harness/githooks/pre-push
bash harness/records/count.sh
bash harness/records/count.sh --ratchet
bash harness/records/count-cases.sh
bash .github/scripts/check-first-stage-tests-cases.sh
command -v jq >/dev/null && bash .github/scripts/check-pr-closing-issue-cases.sh
command -v jq >/dev/null && bash .github/scripts/comment-duplicate-issue-pr-cases.sh
echo hook-canary
```

- `pre-push` の「<コマンド> が無いため飛ばします」は、その検査が走らなかったことを示す。渡すときに書く
- `pre-push` の library のスタックの検査（`harness/githooks/<スタック>/pre-push-checks.sh`）が落ちたら、そのスタックの規範
  （`rules/<スタック>/<スタック>.md`。typescript のコード規約の検査は、共通の規範 `rules/naming/naming.md`・`rules/coding/coding.md`・`rules/testing/testing.md`）に合わない箇所が既存のコードにある。直すか、`harness/githooks/pre-push` からそのスタックの 2 行
  （`echo "pre-push: <スタック> の検査…"` と `bash harness/githooks/<スタック>/pre-push-checks.sh </dev/null`）と
  `.github/workflows/stack-githooks.yml` のそのスタックの step（準備手順の step があれば一緒に）を外すかを人に渡す
  （勝手に直さない・外さない）。外すとそのスタックの検査がすべて走らなくなる。外した後、`harness-sync` がテンプレートの変更か、
  入口を持つスタックの顔ぶれの変更で `pre-push` を `both-changed` として出すと（検査のスクリプトの中身の変更では出ない）、新しい生成物の側にはこの 2 行が戻った形で出る（外したままにするなら、
  手で取り込むときに 2 行を入れない）。`stack-githooks.yml` の step だけを外すと pre-push では走り続ける。外した後に `harness-sync` が
  `stack-githooks.yml` を `both-changed` として出すと、新しい生成物の側にはその step が戻った形で出る（外したままにするなら、手で取り込むときに
  step を入れない）
- `harness/githooks/typescript/` を書き出したら、次の 2 つを人に渡す（設定は勝手に変えない）
  - 対象リポジトリの ESLint・Prettier・Biome・TypeScript の `checkJs` が `harness/githooks/typescript/*.cjs` を見るなら、対象から外すか。
    外さないと、書き出したファイルに指摘が出うる（直すと `harness-sync` で `both-changed` になりうる）
  - 生成したコードは `linguist-generated`、取り込んだコードは `linguist-vendored` を `.gitattributes` に書けば、コード規約の検査から外せる。
    フォルダは `dist/** linguist-generated` の形で書く（`dist/` では中のファイルに効かない）
- `echo hook-canary` は、プラグインのフックが発火するセッションなら拒否される。拒否されなければ、
  プラグインがまだ効いていない(Step 8 の「新しいセッション」)
- [依存の公開からの期間](release-age.md)の手順で、道具ごとの判定を控える
- [worktree のテストを拾わない設定](worktree-tests.md)の「判定する」で、ランナーごとの判定を控える

## Step 8: 渡す

次を 1 つのメッセージで渡す。commit と PR は `commit` / `pull-request` スキルで行う(人が頼んだとき)。

1. `apply` の `actions` を action ごとにまとめた一覧(`create` / `merge` / `same` / `conflict`)
2. `unsupported-stack` のスタック(規範がまだ無いので、共通の規範だけを置いた)と、`ci-unprepared` のツールとその検査コマンド(CI では走らず、pre-push だけで走る)と、書き出した library のスタックの検査(`harness/githooks/<スタック>/`。pre-push と `stack-githooks.yml` から呼ぶ)
3. Step 7 の配線の結果(向けた・残した・今のフックから呼ぶ)と、そのために変えたか作った作業ツリーのファイル、検査の各コマンドの終了コードと、飛ばした検査
4. 人の作業
   - GitHub の必須チェックに、ワークフロー `pr-closing-issue` のジョブ「PR が閉じる Issue のチェック」「第 1 工程のテストの照合」と
     ワークフロー `harness` のジョブ「ハーネスの検査」の 3 つを登録する。`stack-checks.yml` を書き出したときは、
     ワークフロー `stack-checks` のジョブ「スタックの検査」も登録する。`stack-checks-macos.yml` を書き出したときは、
     ワークフロー `stack-checks-macos` のジョブ「スタックの検査（macOS）」も登録する。`stack-githooks.yml` を書き出したときは、
     ワークフロー `stack-githooks` のジョブ「library のスタックの githooks」も登録する。`pr-closing-issue` の残りのジョブ
     「同じ Issue を閉じる PR の知らせ」は、重なりがあっても赤にならないので登録しない(PR にコメントを書くため、このジョブだけが `pull-requests: write` を持つ)
   - テストの置き場が `.github/scripts/check-first-stage-tests.sh` の `test_paths` に当たらなければ、`harness/flow/test-paths.txt` に
     glob を 1 行ずつ足す(足さないと、第 1 工程のテストが見つからずに落ちる)
   - 公式以外の action と SHA で固定していない action を、GitHub の設定で止める。[GitHub Actions の許可の設定](actions-policy.md)の「公開か非公開かを見る」「止まりうるものを調べる」を走らせ、「渡す」に書いたものを渡す
     (設定を変えるのは人)。宛先は Step 2 の `detect.json` の `github` で、`null` なら人にリポジトリを聞く。
     `stack-checks.yml` に `pnpm/action-setup` か `oven-sh/setup-bun` を書き出したときは、push して CI を走らせる前に設定を済ませてもらう(許されていないと CI が止まる)
   - Step 3 で作ると答えたなら `flow:*` の 5 つのラベル(Step 3 の 4 に並べたもの)を作る。宛先は Step 2 の `detect.json` の `github`
     (`<owner>/<repo>`)で、ラベルごとに `gh api repos/<github>/labels -f name=flow:feature` の形で作る。
     `github` が `null`(origin が GitHub でない・無い)なら宛先が決まらないので、人にリポジトリを聞く
   - 新しいセッションを開き、`.claude/settings.json` でプラグインが有効になったかを `echo hook-canary` で確かめる
   - インストールの後処理(npm の `prepare` 等)があれば、そこから `bash harness/githooks/set-hooks-path.sh` を呼ぶ(Claude Code を使わない人のため。プラグインが効くセッションでは開始時に自動で配線される。リポジトリを並べた親ディレクトリで起動したセッションは例外で、配線せずに知らせるだけ)。`set-hooks-path.sh` を走らせると、別の `core.hooksPath` も既定の置き場(`.git/hooks`)のフックも使われなくなる(ほかの開発者の手元でも)ので、次のときは足さない
     - Step 7 で「残す」か「残して、今のフックから呼ぶ」を選んだ
     - 後処理が既に `core.hooksPath` を書く(husky など)。どちらの置き場を使うかを確かめる
   - Windows で clone するなら `git config core.symlinks true` が要る(`CLAUDE.md` が symlink のため)。`.claude/rules` も symlink で、無いと paths 付きの規約が読まれず、ratchet が exit 2
5. [依存の公開からの期間](release-age.md)の「渡す」に書いたもの
6. [worktree のテストを拾わない設定](worktree-tests.md)の「渡す」に書いたもの
7. `harness/githooks/typescript/` を書き出したなら、`.cjs` を lint・整形の対象から外すかの選択と、生成したコード・取り込んだコードの印の付け方(Step 7「検査を走らせる」の 2 つ)

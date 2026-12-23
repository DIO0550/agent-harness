# 依存の公開からの期間

`rules/process/dependencies.md` の 7 日が道具(パッケージマネージャ)の設定で効くかを、道具ごとに判定する。
**設定ファイルは作らず、書き換えない。** 人へ渡すのは、判定・足す行・確かめ方。

## 道具を決める

`harness-init` では Step 2 の `.git/harness-init/detect.json` を読む。`harness-sync` ではそれが残っていても使わず、`python3 "${CLAUDE_PLUGIN_ROOT}/scaffold/detect.py" .` を走らせ直した出力を使う。

- ルートに `package.json` があれば `package_manager`。`null` なら `ambiguous` の `package-manager` の候補すべて。候補も無ければ `確かめられない` とし、npm・pnpm・yarn・bun の行を渡す
- `stacks` に `rust` があれば cargo、`java` があればルートのビルドファイルに合わせて Maven か Gradle、`swift` があれば SwiftPM
- ここまでで決まらなかった依存の宣言(`stacks` に出ない Gradle・Maven、`nested-manifest` の候補など下位のフォルダのもの、Python など)は、`確かめられない` として名前を挙げる。`rules/process/dependencies.md` の `paths:` にある宣言のファイル名と、`pyproject.toml`・`requirements*.txt` を `git ls-files` で引いて探す

手元の版は、ルートと、宣言のある下位のフォルダのそれぞれで `<道具> --version` を走らせて見る。違えば、いちばん古い版で判定し、版の違うフォルダを添える。

## 道具ごとの設定

| 道具 | 7 日の設定 | 効く版 | 古い版で止める方法 | 弱める設定 | 急ぐ版の例外 |
| --- | --- | --- | --- | --- | --- |
| `npm` | `.npmrc` に `min-release-age=7`(日) | 11.10.0 以上 | `package.json` の `engines.npm` に `>=11.10.0` と、`.npmrc` に `engine-strict=true` | `before`、`min-release-age-exclude` | `.npmrc` に `min-release-age-exclude[]=<名前>`(11.17.0 以上) |
| `pnpm` | `pnpm-workspace.yaml` に `minimumReleaseAge: 10080`(分) | 10.17.0 以上 | `package.json` の `engines.pnpm` に `>=10.17.0` | `minimumReleaseAgeExclude`、`minimumReleaseAgeStrict: false` | `minimumReleaseAgeExclude` に `<名前>@<版>`(10.19.0 以上) |
| `yarn` | `.yarnrc.yml` に `npmMinimalAgeGate: 10080`(分) | 4.11.0 以上 | `package.json` の `packageManager` に `yarn@4.11.0` 以上 | `npmPreapprovedPackages`、`npmScopes` の下の `npmMinimalAgeGate`、下位の `.yarnrc.yml` にある期間・例外の設定 | `npmPreapprovedPackages` に `<名前>@<版>` |
| `bun` | `bunfig.toml` の `[install]` に `minimumReleaseAge = 604800`(秒) | 1.3.0 以上 | CI の install の前に、`bun --version` が 1.3.0 未満なら失敗する手順を置く。手元で止める方法は見つかっていない | `minimumReleaseAgeExcludes` | `minimumReleaseAgeExcludes` に `<名前>@<版>`(1.4.4 以上。それより前は `<名前>`) |
| `cargo` | ルートの `.cargo/config.toml` の `[registry]` に `global-min-publish-age = "7 days"` | 1.100 以上 | ルートの `rust-toolchain.toml` の `channel` に 1.100 以上の数字(rustup が要る) | `registries.<名前>.min-publish-age`、`resolver.incompatible-publish-age`、下の「cargo」のファイル | `CARGO_RESOLVER_INCOMPATIBLE_PUBLISH_AGE=allow cargo update -p <名前> --precise <版>` |
| `Maven` / `Gradle` / `SwiftPM` | 見つかっていない | — | — | — | — |

- **npm**: `engines` だけでは警告で通る。`engine-strict` は依存の `engines` にも効き、公開するパッケージでは `engines.npm` が利用者にも見える。例外に版は書けず、その名前のどの版も通るので、宣言の側で版を 1 つに固定する
- **pnpm**: 11 以降は `.npmrc` に書いた期間を無視する。10 系は `.npmrc` の `minimum-release-age-exclude` も読むので、弱める設定に数える。11 以降の既定(1 日)は版を名指しすると通すので、既定に頼らず書く
- **yarn**: 4.10 系は `packageManager` で止まらず、`7d` の形も効かないので、整数の分で書く。yarn 1 には設定が無い。4.11.0 以上へ上げれば使えることを添える
- **cargo**: 弱める設定に数えるファイルは次のもの。ルートの `.cargo/config`(中身を問わず、`config.toml` が読まれなくなる)、期間の設定(`global-min-publish-age`・`min-publish-age`・`incompatible-publish-age`)を持つ下位の `.cargo/`、1.100 以上の数字でないルートの `rust-toolchain`(`rust-toolchain.toml` より優先される)と下位の `rust-toolchain`・`rust-toolchain.toml`。ルートの `rust-toolchain` が 1.100 以上の数字なら、古い版で止める方法に数える。`rust-version` だけでは古い cargo の `cargo update` が通る。例外の後に `cargo update` を走らせると、期間内の版は古い版へ戻る
- **レジストリの指定**: npm・pnpm・bun は `.npmrc` の `registry`・`@<scope>:registry`。pnpm は `pnpm-workspace.yaml` の `registry`・`registries`、bun は `bunfig.toml` の `[install]` の `registry`・`[install.scopes]` も見る。yarn は `.yarnrc.yml` の `npmRegistryServer`(`npmScopes` の下も)。cargo は `.cargo/` の設定の `[source.<名前>]` の `replace-with` と `[registries.<名前>]` の `index`
- **更新の bot**: どの道具でも、bot の待ち期間を別に 7 日にする(Dependabot は `cooldown`)

## 判定する

読むだけで決め、道具ごとに上から順に当てて 1 つにする。

1. `仕組みが無い` — 「7 日の設定」が見つかっていない道具と yarn 1
2. `確かめられない` — 道具が決まらない・手元の版が分からない・設定ファイルを読めない・公式以外のレジストリを指している(表の下の「レジストリの指定」)。理由と、読めた範囲で `足りない` に当たるものも一緒に挙げる
3. `足りない` — 次のどれかに当たる。**当たるものをすべて挙げる**
   - 7 日の設定が表の場所に無いか、単位を直すと 7 日に満たない
   - 古い版で止める方法が揃っていない
   - 弱める設定がある(外す行として挙げる)。急ぐ版の例外は、外す日(公開から 7 日になる日)を添えて挙げ、期間を過ぎたものと理由の分からないものを外す行にする。どちらでもない例外は `足りない` に数えない
   - 手元の版が効く版より古い
4. `設定は揃っている（未確認）` — 上のどれでもない。読んだだけでは「効いている」と書かない

## 渡す

道具ごとに 1 行、`<道具> <手元の版>: <判定> — <足す行・外す行と、そのファイル>` の形で渡す。`仕組みが無い` には、版を範囲で書かず公開日を人が確かめることを添える。
続けて、次を 1 度だけ書く。

- 環境変数・利用者ごとの設定・CI で使う別の版は、読んでも分からない
- lockfile に既に入った版は、期間内でも素通りすることが多い
- 公開日を返さないレジストリでは、設定があっても黙って通る道具がある
- 下の「確かめ方」を人が行い、通ったら `この環境では効いている` と書ける。言えるのは、試したフォルダの設定とその環境だけ

## 確かめ方

init と sync では走らせず、手順を人へ渡す。リポジトリの外に `mktemp -d` で作った一時フォルダで、使っているレジストリごとに行う。

1. 表の「7 日の設定」のファイルと、それが指すファイルを写す(pnpm・bun は `.npmrc` も)。npm・pnpm・yarn・bun は、`engines` と `packageManager` だけを写した新しい `package.json` を置く。cargo は `.cargo/`(`config` も)と `rust-toolchain.toml`・`rust-toolchain` を写し、`cargo init --lib --vcs none --name probe` を走らせる。認証情報の入った設定は、写しも出力も人に見せない
2. レジストリで公開日を見て、7 日に届く直前(公開から 5〜7 日)の版と、7 日以上たった版を、同じ名前から 1 つずつ選ぶ。無ければ別の名前で探す
3. **7 日に届く直前の版**を名指しする。**失敗し、その文に期間が理由だと出ていれば正しい**(yarn 4.11・4.12 は `No candidates found` としか出ないので、次の成功と合わせて見る)
4. 同じフォルダで**7 日以上たった版**を名指しする。**成功すれば正しい**。両方が失敗したら、期間ではない理由(古い版で止まった・設定が指すファイルが無いなど)なので、直してやり直す
5. 終わったら一時フォルダを消す

どれも依存のスクリプトを走らせない形で名指しする。

| 道具 | 名指しのコマンド |
| --- | --- |
| npm | `npm install --package-lock-only --ignore-scripts <名前>@<版>` |
| pnpm | `pnpm add --lockfile-only --ignore-scripts <名前>@<版>` |
| yarn | 空の `yarn.lock` を置いてから `yarn add --mode=update-lockfile <名前>@<版>` |
| bun | `bun add --lockfile-only --ignore-scripts <名前>@<版>` |
| cargo | `cargo add <名前>@=<版>` |

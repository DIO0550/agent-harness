# 依存の公開からの期間

`rules/process/dependencies.md` の 7 日が道具(パッケージマネージャ)の設定で効くかを、道具ごとに判定する。
**設定ファイルは作らず、書き換えない。** 人へ渡すのは、判定・足す行・確かめ方。

## 道具を決める

`detect.json` を読む。無ければ `python3 "${CLAUDE_PLUGIN_ROOT}/scaffold/detect.py" .` の出力を使う。

- ルートに `package.json` があれば `package_manager`。`null` なら `ambiguous` の `package-manager` の候補すべて。候補も無ければ `確かめられない` とし、npm・pnpm・yarn・bun の行を渡す
- `stacks` に `rust` があれば cargo、`java` があればルートのビルドファイルに合わせて Maven か Gradle、`swift` があれば SwiftPM
- `nested-manifest` の候補と、表に無い道具(Python など)の依存の宣言は、`確かめられない` として名前を挙げる

手元の版は、ルートと、宣言のある下位のフォルダのそれぞれで `<道具> --version` を走らせて見る。

## 道具ごとの設定

| 道具 | 7 日の設定 | 効く版 | 古い版で止める方法 | 弱める設定 | 急ぐ版の例外 |
| --- | --- | --- | --- | --- | --- |
| `npm` | `.npmrc` に `min-release-age=7`(日) | 11.10.0 以上 | `package.json` の `engines.npm` に `>=11.10.0` と、`.npmrc` に `engine-strict=true` | `before`、`min-release-age-exclude` | `.npmrc` に `min-release-age-exclude[]=<名前>`(11.17.0 以上) |
| `pnpm` | `pnpm-workspace.yaml` に `minimumReleaseAge: 10080`(分) | 10.17.0 以上 | `package.json` の `engines.pnpm` に `>=10.17.0` | `minimumReleaseAgeExclude`、`minimumReleaseAgeStrict: false` | `minimumReleaseAgeExclude` に `<名前>@<版>`(10.19.0 以上) |
| `yarn` | `.yarnrc.yml` に `npmMinimalAgeGate: 10080`(分) | 4.11.0 以上 | `package.json` の `packageManager` に `yarn@4.11.0` 以上 | `npmPreapprovedPackages`、`npmScopes` の下の `npmMinimalAgeGate` | `npmPreapprovedPackages` に `<名前>@<版>` |
| `bun` | `bunfig.toml` の `[install]` に `minimumReleaseAge = 604800`(秒) | 1.3.0 以上 | bun の設定には無い。CI と手元の入口で `bun --version` を確かめる | `minimumReleaseAgeExcludes` | `minimumReleaseAgeExcludes` に `<名前>@<版>`(1.4.4 以上。それより前は `<名前>`) |
| `cargo` | ルートの `.cargo/config.toml` の `[registry]` に `global-min-publish-age = "7 days"` | 1.100 以上 | ルートの `rust-toolchain.toml` の `channel` に 1.100 以上の数字(rustup が要る) | `registries.<名前>.min-publish-age`、`resolver.incompatible-publish-age`、下の「cargo」のファイル | `CARGO_RESOLVER_INCOMPATIBLE_PUBLISH_AGE=allow cargo update -p <名前> --precise <版>` |
| `Maven` / `Gradle` / `SwiftPM` | 見つかっていない | — | — | — | — |

- **npm**: `engines` だけでは警告で通る。`engine-strict` は依存の `engines` にも効き、公開するパッケージでは `engines.npm` が利用者にも見える。例外に版は書けず、その名前のどの版も通るので、宣言の側で版を 1 つに固定する
- **pnpm**: 11 以降は `.npmrc` に書いた期間を無視する。10 系は `.npmrc` の `minimum-release-age-exclude` も読むので、弱める設定に数える。11 以降の既定(1 日)は版を名指しすると通すので、既定に頼らず書く
- **yarn**: 4.10 系は `packageManager` で止まらず、`7d` の形も効かないので、整数の分で書く。yarn 1 には設定が無いので、4.11.0 以上へ上げないなら `仕組みが無い` とする
- **cargo**: 設定は走らせたフォルダから上へ探される。ルートの `.cargo/config`(`config.toml` より優先される)と、下位の `.cargo/`・`rust-toolchain.toml`・`rust-toolchain` は、ルートの設定に勝つので弱める設定に数える。`rust-version` だけでは古い cargo の `cargo update` が通る。例外の後に `cargo update` を走らせると、期間内の版は古い版へ戻る
- **更新の bot**: どの道具でも、bot の待ち期間を別に 7 日にする(Dependabot は `cooldown`)

## 判定する

読むだけで決め、道具ごとに上から順に当てて 1 つにする。

1. `仕組みが無い` — 「7 日の設定」が見つかっていない道具と yarn 1
2. `確かめられない` — 道具が決まらない・手元の版が分からない・設定ファイルを読めない。理由を添える
3. `足りない` — 次のどれかに当たる。**当たるものをすべて挙げる**
   - 7 日の設定が表の場所に無いか、単位を直すと 7 日に満たない
   - 古い版で止める方法が揃っていない
   - 弱める設定がある(外す行として挙げる)
   - 手元の版が効く版より古い
4. `設定は揃っている（未確認）` — 上のどれでもない。読んだだけでは「効いている」と書かない

## 渡す

道具ごとに 1 行、`<道具> <手元の版>: <判定> — <足す行・外す行と、そのファイル>` の形で渡す。`仕組みが無い` には、版を範囲で書かず公開日を人が確かめることを添える。
続けて、次を 1 度だけ書く。

- 環境変数・利用者ごとの設定・CI で使う別の版は、読んでも分からない
- lockfile に既に入った版は、期間内でも素通りすることが多い
- 下の「確かめ方」を人が行い、通ったら `この環境では効いている` と書ける

## 確かめ方

init と sync では走らせず、手順を人へ渡す。リポジトリの外の新しい一時フォルダで行う。

1. 表の「7 日の設定」のファイルと、それが指すファイルを写す(pnpm は `.npmrc` も)。npm・pnpm・yarn・bun は、`engines` と `packageManager` だけを写した新しい `package.json` を置く。cargo は `.cargo/` と `rust-toolchain.toml` を写し、`cargo init --lib --vcs none --name probe` を走らせる
2. レジストリで公開日を見て、公開から 7 日たっていない版と、7 日以上たった版を、同じ名前から 1 つずつ選ぶ
3. **7 日たっていない版**を名指しする。**失敗すれば正しい**
4. 同じフォルダで**7 日以上たった版**を名指しする。**成功すれば正しい**。両方が失敗したら、期間ではない理由(古い版で止まった・設定が指すファイルが無いなど)なので、直してやり直す

どれも依存のスクリプトを走らせない形で名指しする。

| 道具 | 名指しのコマンド |
| --- | --- |
| npm | `npm install --package-lock-only --ignore-scripts <名前>@<版>` |
| pnpm | `pnpm add --lockfile-only --ignore-scripts <名前>@<版>` |
| yarn | 空の `yarn.lock` を置いてから `yarn add --mode=update-lockfile <名前>@<版>` |
| bun | `bun add --lockfile-only --ignore-scripts <名前>@<版>` |
| cargo | `cargo add <名前>@=<版>` |

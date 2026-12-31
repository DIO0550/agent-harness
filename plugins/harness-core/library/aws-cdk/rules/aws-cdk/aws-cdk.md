---
paths:
  - "**/*.{ts,mts,cts}"
  - "**/cdk.json"
  - "**/cdk.context.json"
---
# AWS CDK の規約

AWS CDK（TypeScript）の規範。共通の規範（`rules/coding/coding.md` ほか）と `rules/typescript/typescript.md` に足すもの。

## 共通の規範の読み替え

- `rules/typescript/typescript.md`「コンパニオンオブジェクト」の「`class` は使わない」: 論理単位は `Construct` を、Stack は `Stack` を、
  Stack の組を `Stage` で包むときは `Stage` を継承するクラスにする
- `rules/coding/coding.md`「イミュータブル」: `super(scope, id)` で `scope` の下に作ることと、props で受け取った Construct の `grant*` を呼ぶことは、
  引数の変更に数えない。それ以外の props の値は変更しない

## App のエントリポイント（`bin/`）

- `bin/` には、どの Stack をどの環境（アカウント・リージョン）にいくつ作るかだけを書き、リソースを定義しない
- Stack と Construct のクラスの中では `process.env` と context（`tryGetContext`）を読まず、設定を props で受け取る。
  設定を読むのは `bin/` にする
- 環境ごとの値は `config/<環境>.ts` に共通の型を付けた設定オブジェクトとして置き、`bin/` で環境を選んで渡すか、
  全環境分の Stack（または Stage）を並べてそれぞれに渡すかのどちらかで、props で渡す。選ぶときに context で渡すのは、環境の名前までにする
- Stack の `env` にはアカウント ID とリージョンを明示する
- パスワード・API キーは設定に書かず、Secrets Manager・SSM Parameter Store の名前か ARN だけを設定に持つ

## コミットするもの

- `cdk.json` と `cdk.context.json` はコミットし、`cdk.out/` はコミットしない
- `cdk.context.json` は手で書き換えない。lookup の値を取り直すときは `cdk context --reset <KEY>` で消してから synth し直す

## 論理単位

- `lib/` はリソースの種別（`lambda/`・`dynamodb/`・`iam/`）ではなく論理単位（API・データベース・監視）で分け、
  単位のフォルダにインフラの定義とランタイムのコード（Lambda の本体）を一緒に置く。Construct が 3〜4 個を超えるまでは `lib/` の直下に並べる
- 論理単位の間の受け渡し（テーブルを API に渡すなど）は props で行う

## Stack

- Stack には論理単位の組み合わせとデプロイの配置だけを書く
- 1 つの Stack から始め、機能・チーム・ファイルの長さでは分けない。分けるのはライフサイクル・権限・削除や置き換えからの保護・
  デプロイ先のアカウントやリージョンが違うときと、1 つの Stack のリソース数が上限に近づいたときだけ
- 最初に分けるならステートフルとステートレスで分け、ステートフルの Stack には `terminationProtection: true` を付ける
- Stack をまたぐ参照は一方向（ステートフル → ステートレス）にする。参照を外すときは、参照される側に `exportValue` で値を残して先に
  参照する側をデプロイし、次のデプロイで消す
- 同じ Stack の組を複数の環境に並べるときは `Stage` で包む

## 論理 ID

- ステートフルなリソースの論理 ID を変えない。ステートフルなリソースを、名前が変わりそうな Construct の中に入れない。
  ステートフルなリソースには `removalPolicy: RETAIN` を付ける
- Construct で包む・Construct の ID を変える変更はそれだけのコミットに分け、前後で `cdk diff` に
  置き換え（同じリソースの `[-]` と `[+]`）が出ないことを確かめてからマージする
- 置き換えが出たら、主リソースの ID を `Default` にする・`overrideLogicalId()` で旧い ID に固定する・`cdk refactor` で移動として扱わせる、
  のどれかで論理 ID を保つ
- 既存のリソースを別の Stack へ移すと作り直しになるので、`cdk refactor` などで移動として扱わせる

## テスト

- Stack のテストは `Template.fromStack()` で合成したテンプレートに対して書き、環境の値は設定オブジェクトを props に直接渡して差し替える
- 論理 ID の意図しない変化をテストで検出するなら、テンプレートの論理 ID の一覧を固定する

## モノレポ

- 1 つのリポジトリに複数の CDK アプリ（`cdk.json`）を置くのは避け、要るなら所有の単位でリポジトリを分ける
- CDK アプリは 1 つのパッケージ（`infra/` など）にまとめ、Lambda の本体はまずその中の論理単位のフォルダに置く。
  フロントエンドなどと型やロジックを共有する必要が出たら、ハンドラを別のパッケージに切り出す
- `NodejsFunction` の `depsLockFilePath`（要るなら `projectRoot`）は、ワークスペースのルートを基準に明示する

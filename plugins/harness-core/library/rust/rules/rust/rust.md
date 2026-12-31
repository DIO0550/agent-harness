---
paths:
  - "**/*.rs"
  - "**/Cargo.toml"
  - "**/clippy.toml"
---
# Rust の規約

Rust の規範。共通の規範（`rules/coding/coding.md` ほか）に足すもの。

## 共通の規範の読み替え

- `rules/naming/naming.md`「メソッド名を既存の語彙に揃える」: 値を組み立てる入口は `create` ではなく `new`。
  複数をまとめて返すものは `<返すもの>_of`（`dependencies_of`。接尾辞の `_of` は common の `of*`（接頭辞）とは別）にし、自前の関数・型の名前に
  `collect` / `Collection` を使わない（`Iterator::collect` と同じ操作に読まれる）。判定は `is_*` / `has_*`、変換は `to_*` / `into_*`
- `rules/naming/naming.md`「条件を組んだ式に名前を付ける」の三項演算子の入れ子・連鎖: Rust では値として使う if（`let x = if …` のように値を選ぶ if）の中の値として使う if と、その `else if` の連鎖に当たる
- `rules/naming/naming.md`「ファイル名」の 1 ファイル 1 関数: `impl` のメソッドはトップレベルの関数に数えない
- `rules/naming/naming.md`「ファイル名」の、関数を束ねるファイルとしての `mod.rs`: `tests` 以外の子モジュールを宣言する `foo.rs` と読む
- `rules/comments/comments.md`「doc に書く項目」: doc は rustdoc（`///` / `//!`）で書く。`@param` / `@returns` は使わず
  引数と戻り値を本文に書き、`Result` を返すなら `# Errors`、パニックしうるなら `# Panics` の節を置く
- `rules/testing/testing.md`「配置と命名」: 実装のファイルには `#[cfg(test)] mod tests;` だけを置き、テストは `tests.rs` に書く。
  カテゴリ（=ファイル）での分割は、観点が 2 つ以上なら `tests.rs` に `mod <観点>;` だけを置いて `tests/<観点>.rs` に分ける形で行う。
  段をつないだ結果は crate 直下の `tests/` で見る。テスト関数の名前は英語で `test_<対象>_<条件>_<期待結果>` にする
- `rules/testing/testing.md`「テストの書き方: ネスト禁止」の「ファイル直下にテストをフラットに並べる」は、`tests.rs`・`tests/<観点>.rs` の
  各ファイルをテストファイル 1 本として読む

## 前提として守るもの

- 早期 return でネストを浅くする
- push 前に `cargo clippy --all-targets -- -D warnings` を通す
- マジックナンバーは定数にする
- 参照を優先し、変更が要るときだけ `&mut`
- `let` を基本にし、`mut` は要るときだけ
- 失敗は `Result`、伝播は `?`
- ソートの前の順が決まっていない（`HashMap` の反復など）なら、中身の違う要素が同じ順位にならなくなるまで `then_with` かタプルでキーを足す。
  前の順を残したいなら安定ソート（`sort_by_key` など）を使い、`sort_unstable*` は使わない

## unwrap / expect

- **本番のコードで `unwrap()` / `expect()` を使わない。** `Cargo.toml` の `[lints.clippy]` で `unwrap_used` /
  `expect_used` を `deny` にする（workspace なら根の `[workspace.lints.clippy]` に置き、各メンバーに
  `[lints] workspace = true` を書く）。`clippy.toml` で `allow-unwrap-in-tests` / `allow-expect-in-tests` を `true` にする
- テストの中では使ってよい。`expect()` には、崩れた前提が分かるメッセージを付ける

## エラーと不在

- 「見つからない」「まだ取れていない」は `Option`。やってみて駄目だったもので、呼び出し側が理由で分岐しうるなら `Result`
- エラーを `String` 1 本にしない。呼び出し側が分岐できる粒度で enum のバリアントを分け、`Display` で人が読む文にする。
  直す先が違う失敗を 1 つのバリアントにまとめない
- バリアントが持つ値は、直すために要る情報（読めなかった文字列など）に限る

## 検証込みの入口

- 検証込みの入口は `new` で、失敗しうるなら `Option` / `Result` を返す
- 自前の型を作る前に標準の型を探す（「0 が無い」だけなら `NonZeroUsize`）
- 標準の型がその値の意味まで言えないなら newtype にする。判断の軸は、その型に置き場所が要る操作があるか
- `type Score = f64;` のような別名は素の型がそのまま入り、何も狭めない。狭めるなら newtype にする

## 語彙と状態の表し方

- 語彙は `String` ではなく enum で、意味の違う数は素の `f64` ではなく別の newtype で表す
- 取りうる状態は enum のバリアントで並べ、値はそれを持つバリアントにだけ置く
  （`struct { available: bool, score: f64 }` ではなく `enum { Unavailable { reason }, Measured { score } }`）
- `match` に `_` の受け皿を置かない。網羅のためだけの `_ => unreachable!()` も書かない

## 置き場所と公開

- 値を組み立てる・判定する・変換するコードの置き場所は、その値の型の `impl`。`(String, String)` のようなタプルは、
  名前の付いていない型があるサイン
- ただし、外の形とドメインの型の間の変換（`rules/structure/structure.md`「外の形とドメインの型を分ける」）は、外の形を持つ側
  （外部ライブラリの型なら、それを包む側）のモジュール・crate に置き、`From`（失敗しうるなら `TryFrom`）の `impl` で書く。
  ほかの値も要る変換と、どちらの型も定義しない crate に置く変換は、`From` にせず関数かメソッドにする。
  閉じ込める外部ライブラリの型（エラーの型を含む）と公開する型の間の変換も、`From` の `impl` は可視性を絞れず外部の型が
  公開 API に出るので、公開しない関数かメソッドにする
- 型のファイルが大きくなったら、自由関数に開かず、`impl` をその型のモジュールの子モジュールへ責務ごとに分ける。子からは private な
  フィールドが見えるので、フィールドの公開は広げない。移したメソッドの公開の範囲も変えず、private だったものを親や別の子から呼ぶときだけ
  `pub(super)` にする
- `rules/structure/structure.md`「モジュールの公開口」の入口は、子モジュールを宣言する、そのモジュール自身のファイルにする。
  内部の子モジュールは private な `mod` で宣言し、外に見せるものだけを `pub use` で出す。
  可視性は private を既定にし、広げるなら `pub(super)` / `pub(in <祖先のモジュール>)` / `pub(crate)` / `pub` のうち要る範囲を満たす最も狭いものにする（`use` での再公開も同じ）
- モジュールは `foo/mod.rs` ではなく `foo.rs` に書く（子は `foo/bar.rs`）。`Cargo.toml` の lints で clippy の `mod_module_files` を `deny` にする
  （置き方は「unwrap / expect」と同じ）
- crate 直下の `tests/`・`examples/`・`benches/` と `src/bin/` は、直下の `.rs` が 1 本ずつ別の crate になるので、補助のモジュールを直下に置かず、
  `<名前>/main.rs` の形にした crate の中に置く。複数で使うなら、テストどうし・ベンチどうしは 1 つの crate にまとめ、それ以外は lib に置く
- bin の crate は `lib.rs` と `main.rs` に分け、`main.rs` は引数を受けて `lib.rs` を呼ぶだけにする

## 差し替えと crate の分割

- I/O を包むモジュールを差し替える手段は trait にする。そのための trait を置くのは、次のどれかのときだけにする
  - 判断を純粋な関数へ移してもつなぐ層に残る振る舞い（再試行・途中で失敗したときの扱いなど）の結果を、I/O をフェイクに替えて確かめるとき
  - 本番の実装が 2 つ以上あり、使う側に同じ形で渡すとき
  - 依存の向きを保つために、つなぐ層を I/O の実装に依存しない crate に置くとき（trait はつなぐ層の側に置き、I/O を包む側で実装する）
- 外部の依存を閉じ込める単位も、層・機能の単位も、まずモジュールにする。workspace の別の crate に分けるのは、次のどれかのときだけにする
  - 依存の向きや外部の依存を使う範囲を、モジュールの約束だけでは守りきれず（規模が大きくて見きれない場合を含む）、コンパイラに止めさせるとき
  - 大きい crate がビルドを詰まらせていると `cargo build --timings` で分かったとき
  - crate の単位が要るとき（proc-macro・別のパッケージからの再利用・単独の公開・ターゲットの違うビルドなど）

## 禁止事項

- `#[allow]` などで lint を抑えない。deny / forbid 以外の水準（`allow` / `expect` / `warn`）を付けた lint の属性を書かない（水準を上げる `warn` も含む）。
  抑えたくなったら設計を変える（`dead_code` なら lib と bin に分ける）
- `unsafe` を使わない

## 外部プロセスを要するテスト

- 外部プロセス（言語サーバ・git など）が無い環境で走らないテストを黙って通さない。理由を書いた `#[ignore]` を付けるか、
  飛ばしたことを出力する

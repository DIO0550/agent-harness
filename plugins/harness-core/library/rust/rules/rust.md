# Rust の規約

Rust の規範。共通の規範（`rules/coding.md` ほか）に足すもの。

## 共通の規範の読み替え

- `rules/naming.md`「メソッド名を既存の語彙に揃える」: 値を組み立てる入口は `create` ではなく `new`。
  複数をまとめて返すものは `<返すもの>_of`（`dependencies_of`）にし、自前の関数・型の名前に
  `collect` / `Collection` を使わない（`Iterator::collect` と同じ操作に読まれる）。判定は `is_*` / `has_*`、変換は `to_*` / `into_*`
- `rules/naming.md`「ファイル名」の 1 ファイル 1 関数: `impl` のメソッドはトップレベルの関数に数えない
- `rules/coding.md`「doc に書く項目」: doc は rustdoc（`///` / `//!`）で書く。`@param` / `@returns` は使わず
  引数と戻り値を本文に書き、`Result` を返すなら `# Errors`、パニックしうるなら `# Panics` の節を置く
- `rules/testing.md`「配置と命名」: 単体のテストは実装のファイルの `#[cfg(test)] mod tests` に、段をつないだ結果は
  crate 直下の `tests/` に置く。テスト関数の名前は英語の snake_case で `<対象>_<条件>_<期待>` にする

## 前提として守るもの

- 早期 return でネストを浅くする
- push 前と CI で `cargo clippy --all-targets -- -D warnings` を通す
- マジックナンバーは定数にする
- 参照を優先し、変更が要るときだけ `&mut`
- `let` を基本にし、`mut` は要るときだけ
- 失敗は `Result`、伝播は `?`

## unwrap / expect

- **本番のコードで `unwrap()` / `expect()` を使わない。** `Cargo.toml` の `[lints.clippy]` で `unwrap_used` /
  `expect_used` を `deny` にする（workspace なら根の `[workspace.lints.clippy]` に置き、各メンバーに
  `[lints] workspace = true` を書く）。`clippy.toml` で `allow-unwrap-in-tests` / `allow-expect-in-tests` を `true` にする
- テストの中では使ってよい。`expect()` には、崩れた前提が分かるメッセージを付ける

## エラーと不在

- 「見つからない」「まだ取れていない」は `Option`。やってみて駄目だったもので、呼び出し側が理由で分岐しうるなら `Result`
- 失敗を握りつぶして既定値へ戻さず、`?` で伝える
- エラーを `String` 1 本にしない。呼び出し側が分岐できる粒度で enum のバリアントを分け、`Display` で人が読む文にする。
  直す先が違う失敗を 1 つのバリアントにまとめない
- バリアントが持つ値は、直すために要る情報（読めなかった文字列など）に限る

## 生成時の検証

- 制約を持つ値は `new` が検証込みで作り、失敗しうるなら `Option` / `Result` を返す
- 自前の型を作る前に標準の型を探す（「0 が無い」だけなら `NonZeroUsize`）
- 標準の型がその値の意味まで言えないなら newtype にする。判断の軸は、その型に置き場所が要る操作があるか
- `type Score = f64;` のような別名は素の型がそのまま入り、何も狭めない。狭めるなら newtype にする

## 語彙と状態を enum で閉じる

- 取りうる値が決まっているものを `String` / `f64` のままにせず enum にする。意味の違う数（スコアと閾値など）を
  素の `f64` で混ぜない
- まだ動かない選択肢を enum に並べない。選択肢と、それが変える振る舞いは同じ差分に入れる
- 矛盾した状態が作れるなら取りうる状態を enum のバリアントで並べ、値はそれを持つバリアントにだけ置く
  （`struct { available: bool, score: f64 }` ではなく `enum { Unavailable { reason }, Measured { score } }`）
- `match` に `_` の受け皿を置かない。網羅のためだけの `_ => unreachable!()` も書かない

## 置き場所と公開

- 値を組み立てる・判定する・変換するコードは、その値の型の `impl` に置く。引数を 4 つ以上取る中間の関数や
  `(String, String)` のようなタプルは、名前の付いていない型があるサイン
- `pub` は外から触る必要があるものだけにし、`pub(crate)` で段階を作る
- bin の crate は `lib.rs` と `main.rs` に分け、`main.rs` は引数を受けて `lib.rs` を呼ぶだけにする

## 禁止事項

- `#[allow]` などで lint を抑えない。抑えたくなったら設計を変える（`dead_code` なら lib と bin に分ける）
- `unsafe` を使わない

## 外部プロセスを要するテスト

- 外部プロセス（言語サーバ・git など）が無い環境で走らないテストを黙って通さない。理由を書いた `#[ignore]` を付けるか、
  飛ばしたことを出力する

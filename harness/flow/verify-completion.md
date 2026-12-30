# `verify-completion` に足す・置き換える手順（agent-harness）

決まりは [`plugins/harness-core/README.md`](../../plugins/harness-core/README.md)「リポジトリ固有の手順（`harness/flow/`）」。

変えたものごとに、次のとおり動かす。

| 変えたもの | 動かし方 |
| --- | --- |
| フック・スクリプト | 標準入力の JSON や引数を、利用者と同じ形で渡して走らせる。書き込む先は `mktemp -d` の一時リポジトリにする |
| スキル・エージェント・規約の文書 | 同じ依頼を想定し、変更前と変更後の入口（スキルなら `SKILL.md`）からそれぞれ辿り、選ぶ操作と止まる先の違いを書く |
| `harness-init` の書き出し（`scaffold/`・`library/`） | 一時リポジトリへ書き出し、書き出したファイルを見る |

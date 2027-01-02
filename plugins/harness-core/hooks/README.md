# hooks — セッション中に効くフック

Claude Code のセッション中に走るフックスクリプトの置き場。**言語・スタックに依らないもの**を置く。例外は、見る拡張子が
決まっている `post-edit-rust.sh`（Rust）・`block-lint-suppression.sh`（TS / JSX と Rust）・
`block-code-style-violation.sh`（TS / JS・Python・Rust）。
ほかのリポジトリから写したコードの写し元は、agent-harness の `README.md`「写し元」が持つ。

## 何を置いているか

検出器を呼ぶ 5 本（`block-issue-without-flow-kind.sh`・`block-issue-assign.sh`・`block-issue-comment-format.sh`・`block-code-style-violation.sh`・`block-lint-suppression.sh`）は、検出器を走らせる処理系（python3。コード規約の TS / JS だけは node）が使えなければ通し、検出器が異常終了したら deny する。python3 は `-I` で走らせ、対象リポジトリの `json.py` などを読まない。

| スクリプト | イベント | 内容 |
| --- | --- | --- |
| `hook-canary.sh` | `PreToolUse` (Bash) | **カナリア**。`echo hook-canary` を必ず deny する。フックが発火する環境かを確かめるためだけのもの |
| `session-url-notice.sh` | `SessionStart` | **セッション URL の提示**。Issue へ残すよう促し、assignee は付けさせない(rules/process/process.md「Issue に紐づいて起動したら、セッションの URL を Issue に残す」)。ブランチ名から読める Issue 番号を出し、着手前に既存のコメント・assignees・同じ Issue を閉じる open の PR を確かめさせる(重複着手の防止) |
| `wire-githooks.sh` | `SessionStart` | **push 前検査の配線**。`harness/githooks/set-hooks-path.sh` を持つ対象リポジトリで `core.hooksPath` が `harness/githooks` へ向いていなければ、それを走らせて向ける。別のフックの置き場(フックを切る空の値を含む)が効いていれば上書きせずに知らせる。知らせるほかの条件と `harness-init` での使い方はフックの冒頭 |
| `record-firings.sh` | `SessionStart` / `PostToolUse` (Skill/Task/Agent) | **スキル・サブエージェントの発火ログ**。`harness-record` の「発火」欄の材料。`block-parent-session-edit.sh` も implementation-flow の中かどうかを決めるために読む |
| `post-merge-review.sh` | `PostToolUse` (Bash / merge) | **マージ後の 3 つ**を提示する(Issue への追記 / 続きの Issue / `harness-record`) |
| `track-verification-agent-activity.sh` | `PreToolUse` + `PostToolUse` (Task/Agent) | **作業ツリーを書き換えるサブエージェントの実行中フラグ**。`plan-reviewer` / `test-reviewer` / `implementer` の開始・終了をセッション別・種類別のマーカーで数える。この 3 つの起動のうち、**`run_in_background: true` を明示したものは拒否する**(背景で起動すると印が起動の直後に消えるため。フックの冒頭) |
| `block-git-during-verification-agent.sh` | `PreToolUse` (Bash) | 上のマーカーがある間、`git add` / `commit` / `push` を拒否する。止めすぎる形と見ない綴りは「カバー範囲と残る穴」、古いマーカーの扱いは「例外(エスケープハッチ)」 |
| `block-parent-session-edit.sh` | `PreToolUse` (Edit/Write) | **implementation-flow の中の親セッションの編集を拒否**(`implementation-flow`「役割の分担」)。止めるのはリポジトリの中のファイルだけ。親と flow の中の見分け方と、通す入力はフックの冒頭 |
| `block-run-without-install.sh` | `PreToolUse` (Bash) | **インストールせずに取ってきて実行するコマンドの禁止**(`npx`・`pnpm dlx`・リモートを渡した `go run` など。一覧はフックの冒頭)。止めるのはパッケージマネージャの選択ではなく、**取ってきて即実行すること** |
| `block-issue-without-flow-kind.sh` | `PreToolUse` (Bash / `mcp__github__issue_write`) | **作業の種類を決めていない Issue と、本文の共通節(ゴール / 完了の確かめ方 / 拠り所 / 決めてよい範囲)が揃っていない Issue の作成を拒否**(`implementation-flow` フェーズ 1「種類の確定」の 4)。作成とみなす形・通す条件・行の書式は `lib/issue-flow-kind-violations.py` の docstring と定数が持つ |
| `block-issue-assign.sh` | `PreToolUse` (Bash / `mcp__github__issue_write`) | **自リポジトリの Issue に assignee を付ける呼び出しを拒否**(rules/process/process.md「Issue に紐づいて起動したら、セッションの URL を Issue に残す」)。assign とみなす形は `lib/issue-assign-violations.py` の docstring が持つ |
| `block-issue-comment-format.sh` | `PreToolUse` (Bash / `mcp__github__add_issue_comment` / `mcp__github__update_issue_comment`) | **自リポジトリの Issue コメントの先頭 2 行(見出しとセッション URL)を検査**し、`implementation-flow` の `issue-comment-format.md` の書式と対象を外れたら拒否する |
| `block-git-add-all.sh` | `PreToolUse` (Bash) | **一括ステージングの禁止**(規範は `commit` スキル「禁止事項」)。`git add -A` / `--all` / `.` / `-a` を拒否する。ヒアドキュメントの本文と引用符の中(コマンド置換を含まないもの)は見ない |
| `block-commit-md-heading.sh` | `PreToolUse` (Bash) | **コミット本文の行頭 `#` の禁止**(規範は `commit` スキルの本文の「書式」)。引用符の外に `git commit` があれば、ヒアドキュメントの本文(無ければコマンド全体)の行頭 `#` を拒否する |
| `block-protected-branch-edit.sh` | `PreToolUse` (Edit/Write/MultiEdit/NotebookEdit) | **保護ブランチでの編集の禁止**。フックの作業ディレクトリのブランチが保護ブランチ(一覧はフックの `protected_branches`)なら拒否する。入力は読まず、どのツールで止めるかは matcher が決める |
| `post-edit-rust.sh` | `PostToolUse` (Edit/Write/MultiEdit) | **Rust の編集の後の fmt と clippy**。編集した `.rs` に最も近い crate に `cargo fmt` をかけ、`cargo clippy --all-targets -- -D warnings` の診断を標準エラー出力に出して exit 2 で返す。crate の決め方・何もしない条件・`--locked` / `--offline` の選び方はフックの冒頭。timeout は 300 秒（既定は 600 秒。下の残る穴「300 秒の打ち切り」） |
| `block-code-style-violation.sh` | `PreToolUse` (Edit/Write/MultiEdit) | **TS / JS・Python・Rust の編集が持ち込むコード規約の違反を拒否**。見るのは `if` の組んだ条件・三項演算子の入れ子・`else if` の連鎖・1 ファイル 1 関数・ブロックのネスト(4 段目から)・引数の数(4 つから)・テストのグルーピングの入れ子の 7 つ。Python は連鎖・ネスト・引数だけを、Rust は組んだ条件・値として使う if の入れ子・連鎖だけを見る。違反になる形と対応する規範はフックの冒頭。**書き換え前から在った違反は数えない**。構文解析は、TS / JS が対象リポジトリの `typescript`(使えるものが無ければ通す)、Python が python3 の `ast`、Rust が python3 で書いた字句解析 |
| `block-lint-suppression.sh` | `PreToolUse` (Edit/Write/MultiEdit) | **TS / JSX と Rust の編集が新しく足す lint の抑制を拒否**。**書き換え前から在った抑制は数えない**。見る拡張子と対応する規範はフックの冒頭、抑制とみなす綴りと突き合わせ方は `lib/lint-suppression-violations.py` の docstring |

**TypeScript の lint・typecheck・doc コメント・テスト規約（`describe` 自体の禁止・テストの中の条件分岐・ファイル名・置き場所）・import 規約・判別子の直読みを見るフックは置いていない。** 対象リポジトリのソースと道具に依るため（`describe` 自体を禁じない理由は下の「テストの入れ子の数え方」）。ソースが入ったら、その言語の検査を**まず層 1・層 2 へ**置き（下の「強制力の序列」）、ここにはその共有版を足す。TS / JSX の lint 抑制と TS / JS のコード規約は例外で、層 3 を先に置いた。層 2・層 1 は `../library/typescript/githooks/` の `added-lint-suppressions.sh` と `added-code-style-violations.sh`（typescript を選んだリポジトリだけ）。

## 配線

`hooks.json` から参照する。パスは `${CLAUDE_PLUGIN_ROOT}` 基準で、プラグインを有効にしたリポジトリのセッションで効く。
書き換えが効く時点は `../README.md`「変更が効く時点」の表。

`lib/` はフック本体から読む共有部品と、フックの判定を手で確かめるための表の置き場。
`hooks.json` からは参照しない。
「使う側」の `run-case-tables.sh` は `harness/githooks/run-case-tables.sh`（除く表と呼ぶ側は `harness/githooks/README.md`「何が走るか」。手で走らせる形は「動作確認」）。

判定表に共通すること（見るものと要る道具の詳しくは各表の冒頭とケースの名前）:

- 検出器を呼ぶ 5 本のフックの表（`issue-flow-kind` / `issue-assign` / `issue-comment-format` / `code-style` / `lint-suppression`）は、作業ディレクトリか PYTHONPATH に `json.py` がある・PYTHONPATH に `sitecustomize.py` がある・標準入出力が ASCII か EUC-JP の python3 の経路も見る
- `case-table.sh` の `report_unrunnable` を使う表は、道具やロケールの欠けで走らせられない行を飛ばしたと出す（`CI` が空でなければ NG）。python3 が無いときの文字コードを変えた行だけは、`CI` が空でも NG

| ファイル | 使う側 | 内容 |
| --- | --- | --- |
| `lib/case-table.sh` | これを source する `*-cases.sh`。走行部（`run_case_table`・`run_labeled_case_table`・`hook_judge`・`judge_payload`・`judge_output`）を使う表と、`report_case` などの補助だけを使う表がある。どの表が何を使うかは `git grep -nwE '^[^#]*<関数名>' -- '*-cases.sh' '*-fixtures.sh'`（`lib/edit-tool-fixtures.sh` に出た関数は、それを `source` する 3 本も使う） | 判定表の走行部と補助。関数の一覧・期待の語・source した時点で外れる git の環境変数は冒頭の doc。**判定表は共有してよいが、フック本体は共有しない**（表は `source` の失敗がその場で落ちて分かるのに対し、フックは PreToolUse のフェイルオープンに吸われて黙って素通りするため） |
| `lib/canary-cases.sh` | `run-case-tables.sh` | `hook-canary.sh` の判定表 |
| `lib/run-without-install-cases.sh` | `run-case-tables.sh` | `block-run-without-install.sh` の判定表。jq の無い経路も見る |
| `lib/hooks-wiring-cases.sh` | `run-case-tables.sh` | `hooks.json` の配線の判定表。(イベント; matcher; スクリプト) の組が期待と過不足なく一致するかなどを見る（他の判定表は JSON を実物のフックへ直接流すので、配線が切れていても全件通る） |
| `lib/wire-githooks-cases.sh` | `run-case-tables.sh` | `wire-githooks.sh` と、`harness-init` の Step 7 が配線に使うコマンド(`SKILL.md` から取り出す)の判定表。一時ディレクトリが git リポジトリの中にあれば、何も書かずに NG で止まる |
| `lib/harness-init-wiring-steps-cases.sh` | `run-case-tables.sh` | `harness-init` の `SKILL.md` が持つ配線の手順(Step 7 の `hooks-wired` を出すコマンドなど)の判定表 |
| `lib/verification-agent-cases.sh` | `run-case-tables.sh` | `track-verification-agent-activity.sh` と `block-git-during-verification-agent.sh` を通しで流す判定表 |
| `lib/parent-session-edit-cases.sh` | `run-case-tables.sh` | `block-parent-session-edit.sh` の判定表。発火ログを本物の `record-firings.sh` に書かせ、2 本が各自で組み立てるログのパスの綴りが揃っていることも守る |
| `lib/issue-flow-kind-violations.py` | `block-issue-without-flow-kind.sh` | Issue を作る呼び出しが作業の種類を決めているかを見る検出器。種別の一覧と意味、行の書式は docstring と定数が持つ |
| `lib/issue-flow-kind-cases.sh` | `run-case-tables.sh` | 上の検出器とフックの判定表 |
| `lib/issue-flow-kind-real-gh-cases.sh` | `.github/workflows/case-tables.yml` | 上の検出器が通す作成を実物の bash と gh で走らせ、作業の種類か共通節の欠けた作成が自リポジトリへ送られたら NG にする判定表。gh と openssl が要り、1 回 14 秒ほどかかる(実測)ので push 前検査には入れず、CI でだけ走らせる。検出器か `issue-flow-kind-cases.sh` を触ったら走らせる |
| `lib/issue-assign-violations.py` | `block-issue-assign.sh` | Issue に assignee を付ける呼び出しの検出器。Bash の字句分割は `issue-flow-kind-violations.py` を import して共有する。assign とみなす形は docstring が持つ |
| `lib/issue-assign-cases.sh` | `run-case-tables.sh` | 上の検出器とフックの判定表 |
| `lib/issue-comment-format-violations.py` | `block-issue-comment-format.sh` | 自リポジトリの Issue コメントの書式の検出器。Bash の字句分割は `issue-flow-kind-violations.py` と共有する。書式不正のときだけ、Issue と PR で共有される経路の番号が Issue かを GitHub へ照会する |
| `lib/issue-comment-format-cases.sh` | `run-case-tables.sh` | 上の検出器とフックの判定表。GitHub への照会は偽物へ向け、ネットワークを使わない |
| `lib/issue-flow-kind-fixtures.sh` | 上の判定表 2 本 | 2 本が共有する前提(自リポジトリの origin・提案の行・本文のファイルを置く `place_files`) |
| `lib/command-literals.sh` | `block-git-add-all.sh` / `block-commit-md-heading.sh` が `source` する | コマンド文字列から、すべてのヒアドキュメントの本文を出す `heredoc_bodies` と、本文と引用符の中を除いて 1 行にする `command_line_outside_literals`。**フック本体の部品を共有しない決まりの例外**(理由はファイルの冒頭) |
| `lib/git-add-all-cases.sh` | `run-case-tables.sh` | `block-git-add-all.sh` の判定表 |
| `lib/commit-md-heading-cases.sh` | `run-case-tables.sh` | `block-commit-md-heading.sh` の判定表 |
| `lib/protected-branch-edit-cases.sh` | `run-case-tables.sh` | `block-protected-branch-edit.sh` の判定表 |
| `lib/code-style-violations.cjs` | `block-code-style-violation.sh` | TS / JS の検出器。終了コードは doc が持つ。違反の種類・例外・数え方は、push 前の検査と共有する `../library/typescript/githooks/code-style-violations-of.cjs` の doc と定数が持つ（下の「検出器の `NestingStatementKinds`」などの TS / JS の名前もそこを指す）。使う `typescript` の選び方（候補の順・使えないとみなす条件・例外を投げる条件）は、`../library/typescript/githooks/load-typescript.cjs` の doc が持つ |
| `lib/python-code-style-violations.py` | `block-code-style-violation.sh` | Python の検出器。違反の種類・ネストの段に数える文・終了コードは doc と定数が持つ |
| `lib/rust-code-style-violations.py` | `block-code-style-violation.sh` | Rust の検出器。違反の種類・数え方・一覧ごとの漏れの倒れる向き・見ない形は docstring と定数が持つ |
| `lib/code-style-report.py` | 上の 2 つの検出器と `lib/lint-suppression-violations.py` が `importlib` で読む(`-I` で走るので import できない) | 書き換え前後の内容を組み(規則は `code-style-violations.cjs` と同じ)、増えた違反だけを報告の行にする共有部品 |
| `lib/code-style-cases.sh` | `run-case-tables.sh` と、`typescript` を 7.1.2 にした `.github/workflows/case-tables.yml` の `code-style` ジョブのステップ | 上の TS / JS・Python・Rust の検出器とフックの判定表。処理系が無い・使える `typescript` が無い・検出器が落ちる・構文解析できないなどの経路も見る。欠けた道具ごとに飛ばす表は冒頭 |
| `lib/code-style-typescript7-cases.sh` | `run-case-tables.sh` | TypeScript 7 の入ったリポジトリでの、TS / JS の判定表。使えない版を飛ばして次の候補で検査するかと、7.1.2 での報告が 6 系と同じかを見る。要る 2 つの版の入れ方は冒頭 |
| `lib/edit-tool-fixtures.sh` | `lib/code-style-cases.sh`・`lib/code-style-typescript7-cases.sh`・`lib/lint-suppression-cases.sh` が `source` する | 3 本の判定表が共有する、入力を組んでフックへ流す補助と、検出器だけを落とす python3 のラッパを置く関数 |
| `lib/lint-suppression-violations.py` | `block-lint-suppression.sh` | lint の抑制の検出器。綴り・突き合わせの `key` の切り出し方・漏れの倒れる向き・見ない形・Rust の式の写し元は docstring が持つ |
| `lib/lint-suppression-cases.sh` | `run-case-tables.sh` | 上の検出器とフックの判定表。層 2 の `lint-level-attributes.sh`・`added-lint-suppressions.sh` と拾う行などが一致することも見る(git が要る) |
| `lib/post-edit-rust-cases.sh` | `run-case-tables.sh` | `post-edit-rust.sh` の判定表。一時ディレクトリに置いた実物の crate で走らせる |
| `lib/unrunnable-cases.sh` | `run-case-tables.sh` | 判定表が道具やロケールの欠けで走らせられない行の判定表。`path_without` が外すコマンドだけを外すかも見る |
| `lib/stdio-encoding-report-cases.sh` | `run-case-tables.sh` | `case-table.sh` の `report_stdio_encoding_cases` の判定表。偽の道具とフックを渡し、黙って ok にせず NG(または skip)を出すかを見る |

## 強制力の序列 — フックが発火しない実行環境がある

リモート実行環境（Claude Code on the web など）ではプラグインの配線が
読み込まれないことがある。**フェイルオープンかつサイレント**なので、通ったのか
検査されなかったのかを区別できない。したがって **Claude Code のフックを enforcement の
最上位として数えることはできない**。序列は次のとおり。

| # | 層 | 効く範囲 | タイミング | 置き場所 |
| --- | --- | --- | --- | --- |
| 1 | CI | 無条件 | push の後 | `.github/workflows/` |
| 2 | git hooks | クライアント非依存 | push の前 | 対象リポジトリの `harness/githooks/` |
| 3 | Claude Code hooks | CLI 起動セッションのみ | 編集・コマンドの直前 | ここ |
| 4 | skill / rules | お願いベース | 読まれたとき | `../skills/` / 対象リポジトリの `rules/` |

**push 前検査の enforcement は git hooks が担う。** `harness-growth` が「層 1(`hook`)に置く」と
判断したときは、`harness/githooks/` か CI のどちらかに置き、Claude Code 側はその共有版として足す。
どちらのリポジトリに置くかは `../skills/harness-growth/placement.md`。

### カバー範囲と残る穴

git hooks へ移せるのは **push 前に痕跡が残る検査だけ**。いまここにあるものは、どれも
git のイベントに対応物が無い。発火する環境でも残る穴は、次の表の後にフックごとに並べる。

| 効かなくなるもの | CI の代替 |
| --- | --- |
| `block-git-during-verification-agent.sh`(セッション中の行為の禁止) | **無し**。この競合はセッションの実行タイミングだけが原因で、コミット後のリポジトリの状態には痕跡が残らない |
| `block-run-without-install.sh`(セッション中の行為の禁止) | **無し**。取ってきて即実行したことはリポジトリに何も残さない(依存ファイルにもロックファイルにも書かれない)ので、push の時点では検査する対象が無い |
| `session-url-notice.sh`(セッション URL の提示) | **無し**。URL はセッションの中にしか無く、残す先も GitHub のコメントなので、push の時点で痕跡が残らない。落ちても穴は開かない(規約が rules/process/process.md に残り、失っても情報が 1 つ足りないだけでガードは破れない)ので、不発への対応も要らない |
| `wire-githooks.sh`(push 前検査の配線) | 検査そのものは CI でも走る(`harness/githooks/README.md`)。配線されていたかは、push の後には分からない |
| `record-firings.sh`(発火ログ) | **無し**。`harness-record` の計測は失敗しても穴は開かない(セッション見出しが無いログは `harness-record` が「計測対象外」と書く設計で、フック不発が誤ったゼロにはならない。ただしスキルは、Skill ツールを通らない起動だと見出しがあっても発火行が書かれない → 下の「区切りがログに残らない起動」)。一方、同じログを読む `block-parent-session-edit.sh` は、ログに implementation-flow の区切りが無ければ素通りするので、こちらが落ちると親の編集の拒否も効かなくなる |
| `block-parent-session-edit.sh`(セッション中の行為の禁止) | **無し**。誰が編集したか(親かサブエージェントか)はコミットに残らない |
| `post-merge-review.sh`(マージ後の提示) | **無し**。提示するだけでブロックしないので、落ちても穴は開かない |
| `block-issue-without-flow-kind.sh`(セッション中の行為の禁止) | **無し**。Issue の作成は push と関係なく起き、リポジトリに痕跡が残らない |
| `block-issue-assign.sh`(セッション中の行為の禁止) | **無し**。Issue の操作は push と関係なく起き、リポジトリに痕跡が残らない |
| `block-issue-comment-format.sh`(投稿の検査) | **無し**。判定表は層 1・2 で走るが、実際の投稿は検査しない |
| `block-git-add-all.sh`(セッション中の行為の禁止) | **無し**。どのコマンドでステージしたかはコミットに残らない |
| `block-commit-md-heading.sh`(コミット本文の検査) | **無し**。ただし本文はコミットに残るので、push 前・CI へ移せる(まだ移していない) |
| `block-protected-branch-edit.sh`(セッション中の行為の禁止) | **無し**。取り込む側が GitHub のブランチ保護を掛けていれば、push の時点では止まる |
| `block-code-style-violation.sh`(書いた内容の検査) | TS / JS は、typescript スタックを選んだリポジトリの `harness/githooks/typescript/added-code-style-violations.sh` が、base との差分で足した分を push の前と CI(`.github/workflows/stack-githooks.yml`)で落とす(規則は同じ定義を使う。選んでいなければ **無し**)。`.gitattributes` で `linguist-generated` か `linguist-vendored` を付けたファイルは見ない(フックは見る。印は PR の中でも足せる)。Python・Rust は **無し**(まだ移していない)。内容はコミットに残るので、対象リポジトリの lint(oxlint / ESLint の `no-nested-ternary` 等。`else if` の連鎖は ESLint に直接禁じる組み込みが無く、`no-restricted-syntax` の `IfStatement > IfStatement.alternate` と `no-lonely-if` で書ける)か push 前の検査へ移せる。スタック別ルール集(#27)では lint 設定を配らない。Python は ruff の PLR5501(pylint 由来)が `else:` の直下の `if` を `elif` へ寄せる逆向きで、`elif` の連鎖を直接禁じる規則は無い(近いのは分岐数の上限 PLR0912)。ネストの深さは ESLint の `max-depth`(上限 3)で移せるが、数え方が 3 点でフックと違う(下の「ネストの数え方」)。Rust は clippy に該当する lint が無く、近い `collapsible_if`(既定 warn)は if の入れ子を `if a && b` へ畳ませる逆向き(下の「clippy との関係」)。引数の数は ESLint の `max-params`(既定の上限 3)と ruff の PLR0913(`max-args` を 3 にする)で移せるが、数え方がフックと違う(下の「引数の数え方」)。テストの入れ子は eslint-plugin-jest と `@vitest/eslint-plugin` の `max-nested-describe`(`max: 1`)で移せるが、数え方が違う(下の「テストの入れ子の数え方」) |
| `block-lint-suppression.sh`(書いた内容の検査) | Rust は、rust スタックを選んだリポジトリの `harness/githooks/rust/lint-level-attributes.sh`(層 2)が、既存の行も含めて push の前と CI(`.github/workflows/stack-githooks.yml`)で落とす。TS / JSX は、typescript スタックを選んだリポジトリの `harness/githooks/typescript/added-lint-suppressions.sh` が、base との差分で足した分を push の前と CI で落とす(選んでいなければ **無し**) |
| `post-edit-rust.sh`(編集の後の診断) | 取り込み側の push 前検査と CI(harness-init が書き出す `cargo fmt --check`・`cargo clippy … --all-targets -- -D warnings`。`scaffold/detect.py`)。フックはその共有版で、発火しなくても穴は開かず、編集の直後に診断が返る即時性が失われるだけ |

`block-protected-branch-edit.sh`・`block-code-style-violation.sh`・`block-lint-suppression.sh`・`post-edit-rust.sh` は matcher が編集ツールだけなので、`sed -i` やリダイレクトでの書き換えを見ない（保護ブランチの上でも。`block-parent-session-edit.sh` の分は下の表）。この 4 本と `block-git-add-all.sh`・`block-commit-md-heading.sh` の意図した取りこぼしは各判定表が `miss` で、止めすぎる形は `overdeny` で固定している（`post-edit-rust.sh` と `block-git-add-all.sh` の表に `overdeny` の行は無い）。

`wire-githooks.sh` の残る穴:

| 残る穴 | 内容 |
| --- | --- |
| 信頼していないリポジトリ | 開いたリポジトリの `set-hooks-path.sh` が走り、向けた後は `harness/githooks/` に置かれたどの git フックも走る(`pre-push` だけではない。`post-checkout` があれば `git checkout` で走る)。利用者がプラグインをユーザー全体で有効にしていれば、git が所有者違い(dubious ownership)で拒むものを除き、どのリポジトリを開いても当てはまる。**信頼していないリポジトリを開くセッションでは harness-core を有効にしない** |
| 配線が残る | 向けた `core.hooksPath` は、プラグインを無効にしても残る。外すなら、無効にしてから `git config --unset core.hooksPath`(有効なままだと次のセッションでまた向ける)。有効なまま切るなら、空の値(`git config core.hooksPath ""`)を入れる(上書きせず、セッションのたびに知らせる) |
| `set-hooks-path.sh` では変わらない値 | 書くのはリポジトリの設定(local)なので、worktree の設定(`extensions.worktreeConfig`)か環境変数で渡された `core.hooksPath` があると、走らせてもそちらが勝つ。向け直すなら、`git config --show-origin --get core.hooksPath` が示す出どころのほうを直す |
| `pre-push` の有無と実行権 | 見ない。向いていても、`harness/githooks/pre-push` が無ければ push は何も言わずに通る。実行権が無ければ git は hint を出すだけで通す |
| 別の置き場からの呼び出し | 別の置き場のフックが `harness/githooks/pre-push` を呼んでいるかは見分けないので、呼んでいても知らせる |
| リポジトリを並べた親ディレクトリでの起動 | 配線せずに知らせるだけ(開くつもりのない隣のリポジトリのスクリプトを走らせないため)。見るのは直下だけで、2 段以上下のリポジトリと、直下でも名前が `.` で始まるフォルダは知らせもしない |

`block-git-during-verification-agent.sh` の残る穴。前にある `"` の数だけで引用符の内外を分け、
字句解析は持たない。

| 残る穴 | 内容 |
| --- | --- |
| 止めすぎ | git を実行しない綴りでも、シングルクォート・ヒアドキュメント・コメントの中なら止める(`grep -rn 'git add ' .`)。`'"'` のように対にならない `"` の後ろでは内外が逆になり、ダブルクォートの中の綴りも止める(`grep -c '"' f; echo "git add x"`) |
| ダブルクォートの中で走る git | `bash -c "git add a"` と `echo "$(git commit -m x)"` は見ない。シングルクォートの `bash -c 'git add a'` は止める |
| 対にならない `"` の後ろの git | 内外が逆になるので、`grep -c '"' f; git add a` は見ない |
| `git` と `add` / `commit` / `push` の間のオプション | `git -C <パス> add` と `git -c <設定> commit` は見ない。`git -C` は、サブエージェントが一時リポジトリで作業するための書き方として残し、拒否文でも案内する |
| 直後に空白・終わり・`"` 以外が続く綴りと、引用符で囲むサブコマンド | `add` / `commit` / `push` の直後が空白・終わり・`"` のどれでもない綴り(`git push; ls`・`(git push)`)と、サブコマンドを引用符で囲む `git "add" a` は見ない |

`block-parent-session-edit.sh` の残る穴:

| 残る穴 | 内容 |
| --- | --- |
| 区切りがログに残らない起動 | Skill ツールを通らない起動は、スキルの起動がログに残らない(`skill` の行が書かれない)。利用者が打ったスラッシュコマンドと、手順を読んで implementation-flow を進める回がこれに当たる。実測は `/implementation-flow` を打った回だけで、`skill` の行が書かれず、`planner` を起動する前の親の Write は通り、起動した後は deny された。他のスラッシュコマンド・手順を読んで進める回は**推論**。その推論では、implementation-flow の区切りの後に `/harness-record` / `/harness-growth` を打った回は、前の区切りが残ったまま拒否が続く(抜け方は「例外」) |
| matcher の外の道具 | `NotebookEdit` / `MultiEdit` は matcher(`Edit\|Write`)に入っていないので見ない。入力のキーが違う(`NotebookEdit` は `notebook_path`) |
| Bash 経由の書き換え | `sed -i` やリダイレクトでの書き換えは見ない。コマンド文字列から書き換え先のパスを確定できず、このフックでは判定できない |
| 正規化しないパス | `..` を挟んだ絶対パスや symlink 越しのパスは、綴りがルートと前方一致しないとリポジトリの外として通る(正規化はしない) |
| 発火しない起動の形 | フックが発火しない起動の形(「発火しているかを確かめる」)では効かない |

`block-issue-without-flow-kind.sh` の残る穴。取りこぼす形は判定表
`lib/issue-flow-kind-cases.sh` が `miss` で、止めすぎる形・読む位置を誤る形の多くは `deny` で固定している。
検出器が通す形が gh と bash の実際の送信と食い違っていないかは `lib/issue-flow-kind-real-gh-cases.sh` が
実物で見る(止めすぎる向きは見ない)。

| 残る穴 | 内容 |
| --- | --- |
| 取りこぼす | `bash -c` / `sh -c` / `eval` / `xargs` / スクリプトの中 / `gh alias` / GraphQL の `createIssue` / `curl` / GitHub の UI(Issue テンプレートを含む)からの作成は見ない。入れ子のコマンドを解くと字句解析が二重になり、回避を防ぐことは目的にしない。前置きの後ろにオプションや名前が付く形(`time -p` / `command -p` / `exec -a NAME` / `env -i` / 名前付きの `coproc NAME { … }`)の後ろも読まない |
| 止めすぎる | `export GH_REPO` を先に実行する形と `cd <他リポジトリ>` の後の作成は、1 回の入力から作成先が決まらないので自リポジトリとして止める。展開を含むラベル・`-R`・`gh api` の作成先も同じ。展開はまねないので、ダブルクォートの中と区切りをクォートしないヒアドキュメントの本文は `$` `` ` `` `\` を 1 つでも含めば確定できないとして止める(`$(cat <<D …)` の形を除く) |
| 止めすぎる(算術) | 算術の `((…))` の中の `<<` をヒアドキュメントの開始と読むので、`gh` を含むコマンド全体を読めないとして止める |
| 読む位置を誤る | `cd sub && … --body-file rel.md` の相対パスは入力の `cwd` から読む |
| 区別しない | 対話中かどうか、ラベルを人が選んだかどうかは見ない(「種類の確定」の 4 の (a)・(b) の使い分けは拒否文の案内に頼る) |
| MCP の発火 | `mcp__github__issue_write` で PreToolUse が発火するかは、本物のセッションで確かめていない |

`block-code-style-violation.sh` の残る穴:

| 残る穴 | 内容 |
| --- | --- |
| 見る構文の範囲 | 組んだ条件は `if` の条件だけを見る(`while`・三項演算子の条件・JSX の `{a && b && <X />}` は見ない。規範が `if` だけを名指すため)。条件の中のコールバックの中は数えない。`else` の後は、直接続く `if` と、`if` 1 文だけを包んだブロックを連鎖と見る(ブロックに他の文も並べば数えない) |
| 1 ファイル 1 関数が関数として数える形 | `function` 宣言と、アロー関数・関数式を(括弧・`as`・`satisfies` を外して)直接入れた `const` / `let` だけ。`memo(() => …)` のように呼び出しで包んだもの・クラス・オブジェクトのメソッドは数えない |
| 使える構文解析器が無い | 使える `typescript` が 1 つも無いときは、何も見ずに通す。対象リポジトリにも `NODE_PATH` にも無い(依存を入れる前のクローンを含む)・7.0 系だけがある・7.1 系だけがあるが API を読めないか OS 用のパッケージが無い(別の OS で入れた `node_modules` を見ているなど)・入口のファイルが欠けているとき。Yarn PnP の 7.1 系は、node に `.pnp.cjs` だけを渡した形では通す(`.pnp.loader.mjs` も渡せば見る)。逆に、次の 2 つでは異常終了として止める(違反の無い編集も止まる)。使える版が無く、`typescript` 自体の読み込みが例外を投げた候補があるとき。7.1 系の OS 用の実行ファイルに実行権が無いとき(`NODE_PATH` に 6 系があっても止まる)。`typescript` の読み込みは層 2 の検査と同じものを使う。Python・Rust の編集は python3 が無ければ通す |
| python3 の版 | 3.8 より古い python3 は対象にしない。Python の検出器は `ast.get_source_segment` と、位置専用の引数の `/` と同じく 3.8 から在る `posonlyargs` を使うので、3.8 より古い python3 では、書き換え前か後に関数(`def`・`async def`・`lambda`)を含む `.py` への編集は、検出器が異常終了して止まる(連鎖か、4 段目以上に `try` 以外の文を置いた内容も同じ)。`match`(3.10 から)・`except*`(3.11 から)は、それより古い python3 では構文解析できないので見ない(下の「Python で見ない形」) |
| 対象の言語 | 規範は言語を問わないが、フックが見るのは上の「何を置いているか」の表の `block-code-style-violation.sh` の行に並べた TS / JS・Python・Rust の形だけ(テストの入れ子はテストのファイルだけ)。Python のテストの入れ子(pytest の入れ子の `class Test…`)は見ない。Rust のネストの深さ・引数の数・1 ファイル 1 関数・テストの入れ子は見ない(ネストと引数は clippy の `excessive_nesting` / `too_many_arguments` の持ち物。ただし規範の上限 3 で効くのは、取り込み側が `clippy.toml` の `excessive-nesting-threshold` / `too-many-arguments-threshold` を 3 にしたときだけ(既定では `excessive_nesting` は何もせず、`too_many_arguments` は 8 つから)。harness-core はその設定を配らない)。他の言語の編集は通す |
| Python で見ない形 | 構文解析できない内容(書き換え前・後のどちらかが構文エラー・孤立サロゲート・動かした python3 が読めない新しい構文)は見ない。`for`・`while`・`try` の `else:` の直下の `if` は連鎖として数えない。Python で組んだ条件は見ない。TS / JS は構文エラーを含む内容も見ないことにはせず、`typescript` が回復した構文木で見る(`)` が欠けた 4 段目の文も、見出しを本体の手前までで取って報告する) |
| ネストの数え方 | 段に数える文は検出器の `NestingStatementKinds` / `NESTING_STATEMENTS`、数え直す境界は `restartsNesting` / `NESTING_RESTARTS` が持つ。`else if` / `elif` は前の `if` と同じ段で、深さ 4 以上でも報告しない(`else { if … }` と `else:` の直下の `if` は 1 段深い)。ESLint の `max-depth`(10.1.0)とは 3 点で違う: then にブロックを置かず続けた `if` も 1 段と数える(ESLint は数えない) / Python の `class` の本体で数え直す(理由は `NESTING_RESTARTS` の doc) / ESLint は `IfStatement:exit` で `else if` の分も段を戻すので、`else if` の連鎖の後に置いた 4 段の入れ子を取りこぼすが、フックは取りこぼさない |
| ネストの突き合わせ | 違反は文の見出し(文の先頭から本体の手前まで、`try` は `try`、`do` は `do … while (<条件>)`。Python は見出しの最後の式の終わりまで)の綴りで突き合わせる。既存の 4 段目の文の条件を書き換える編集は新しい違反として止まり(`overdeny`。名前の一括変更(`replace_all`)で 4 段目以上の文の見出しの綴りが変わる編集も同じ理由で止まる)、既存の 4 段目の文を消して同じ綴りの文を別の場所の 4 段目に足す編集は止めない(`miss`)。Python の見出しは、見出し全体を囲む括弧の閉じ括弧を含めずに報告する(`if (a and b):` は `if (a and b`) |
| 引数の数え方 | 数える関数と、1 つと数える引数・数えない引数は検出器の doc(`[parameter-count]` の行)が持つ。ESLint の `max-params`(10.1.0)とは 2 点で違う: `this` 引数を型によらず数えない(ESLint の既定 `countThis: "except-void"` は `void` でない `this` を数える) / 本体の無い宣言(オーバーロード・`declare`)と関数型の注釈を数えない(ESLint のルールは `TSDeclareFunction`・`TSFunctionType` も見る。判定表の `miss`)。ruff の PLR0913(0.16.9)とは 4 点で違う: `*args`・`**kwargs` を 1 つずつ数える / `lambda` を数える / `_` で始まる引数(ruff の `dummy-variable-rgx`)も数える / `@override` を付けた関数も見る。呼ぶ側が引数の数を決めるコールバック(Express のエラーミドルウェア `(err, req, res, next) =>` など)も、構文から見分けられないので止める(`overdeny`) |
| 引数の突き合わせ | 違反は関数名と数えた引数の名前の並び(型・型注釈・既定値は含めず、分割代入は `{…}` / `[…]` と中身を伏せる)で突き合わせる。既存の 4 つ以上の関数の本体・型・既定値を書き換える編集と、上に行を足す編集は通る。引数の名前・関数名を書き換える編集は新しい違反として止まり(`overdeny`)、既存の 5 つの関数を 4 つに減らす編集も同じ理由で止まる(`overdeny`。一度に 3 つまで減らせば通る) |
| テストのファイルとみなす綴り | パスに `.test.` / `.spec.` を持つか `__tests__/` の下にあるファイルだけをテストとみなす(1 ファイル 1 関数の例外と同じ綴り)。外の形(`test/` の下で `.test.` を持たない mocha の既定・`_test.`・`.test-d.`)は見ない(`miss`)。綴りは絶対パスに当てるので、リポジトリの外のフォルダを含めてパスのどこかに `__tests__/` があればテストとみなす(1 ファイル 1 関数の例外と同じ見方) |
| テストの入れ子の数え方 | 1 段のグルーピングは意図して通す。`describe` を全面的に禁止すると、1 段の `describe` を使う既存のテストまで止まるので、止めるのは入れ子だけにする(規範の「ファイル直下にフラットに並べる」の側は rules/testing/testing.md を読む検証エージェントに任せる)。グルーピングとみなす呼び出しは検出器の定数(`GroupingCallees` / `GroupingChainMembers`)が持ち、外側のグルーピングに渡した関数(本体)の内側にあるものだけを入れ子と数える。`max-nested-describe` とは次の点で違う: eslint-plugin-jest(29.18.1)は `describe` / `fdescribe` / `xdescribe` と `each` / `only` / `skip` だけを数え、本体の関数を渡さない呼び出しも数え、import と scope を解決する / `@vitest/eslint-plugin`(1.6.28)は関数を渡した素の `describe(…)` だけを数える。フックは名前だけで見るので、テストの枠組み以外から読んだ同じ名前の関数の入れ子も止める(`overdeny`)。呼び出し先の関数は辿らないので、外の関数に置いたグルーピングをグルーピングの中から呼ぶ形は止めない(`miss`)。本体を名前で渡す入れ子(`describe('b', body)`)は本体の関数を引数に持たないので数えない(`miss`)。node:test の入れ子の subtest(`t.test(…)`)は見ない(`miss`) |
| テストの入れ子の突き合わせ | 違反は内側のグルーピングの名前の並びと名前の引数(第 1 引数)の綴りで突き合わせる。内側の名前を書き換える編集は新しい違反として止まり(`overdeny`)、外側の名前・`.each` の表・条件・オプション(`{ timeout }` / `{ tag }`)・本体を書き換える編集と、上に行を足す編集は通る。既存の入れ子を消して、同じ綴りの入れ子を別のグルーピングの中に足す編集(外側を移す編集を含む)は止めない(`miss`) |
| 連鎖の末尾に足す枝 | 既存の連鎖の末尾に枝(`else if` / `elif`)を足す編集は止めない(言語を問わない。`else { if … }` と `else:` の直下の `if` の形の連鎖に足すのも同じ)。連鎖は先頭の `if` の条件で突き合わせるので、枝を足しても違反の数が変わらない |
| 連鎖の先頭の条件の書き換え | 既存の連鎖の先頭の `if` の条件を書き換える編集は、新しい違反として止まる(突き合わせが先頭の条件のため。Python・Rust も同じ) |
| Rust で見ない形・止めすぎる形 | 検出器 `lib/rust-code-style-violations.py` の docstring「見ない形(取りこぼす)」「止めすぎる形」。字句に分けられない内容は見ない。条件に `let` を含む if の `&&` / `\|\|` と、ブロックの末尾の if を外側とする if の入れ子などは数えない(どちらも `else if` の連鎖は数える)。マクロの呼び出しの中と、match の腕・クロージャの本体に直接書いた else 付きの unit の if の中の if の入れ子は止めすぎる |
| clippy との関係 | `post-edit-rust.sh` の clippy の `collapsible_if` は、let でない if の入れ子(`if a { if b { … } }`)に出て、edition 2024 からは let の入れ子にも出て、`if a && b` / let chain へ畳ませる。`if a && b` へ畳むとこのフックが止めるので、`let both = a && b; if both { … }` と名前の付いた変数へ入れる(両方を通る)。let chain はパターンが束縛を作り条件を変数へ移せないので、このフックは数えない |

`block-lint-suppression.sh` の残る穴:

| 残る穴 | 内容 |
| --- | --- |
| 見る拡張子・見ない綴り・取りこぼす形・止めすぎる形 | 検出器 `lib/lint-suppression-violations.py` の docstring「見ない形(取りこぼす)」「止めすぎる形」 |
| 規範を書き出していないリポジトリ | スタックを選んでいない(`rules/typescript/typescript.md` などを書き出していない)リポジトリでも、拡張子が合えば止める。agent-harness 自身にも効く |

`post-edit-rust.sh` の残る穴:

| 残る穴 | 内容 |
| --- | --- |
| crate 全体の fmt | fmt は crate 全体にかけるので、fmt が通っていない crate では編集していないファイルも書き換わる |
| モジュール木の外の `.rs` | `mod` で辿れない `.rs` は cargo fmt の対象に入らず、整形されない(表の `miss`) |
| lock の無い crate | clippy が Cargo.lock を作る(実測)。取ってきていない依存があれば、`--offline` で解けなかった診断が返る |
| 見ない場所 | virtual manifest の直下の `.rs` と、`CLAUDE_PROJECT_DIR` より上にしか Cargo.toml が無い `.rs` は見ない |
| 入っていない toolchain | crate の `rust-toolchain.toml` が入っていない toolchain を指すと、最初の 1 回で rustup がそれを取ってくる(rustup は `rust-toolchain.toml` を作業ディレクトリから上へ探す。`--offline` は cargo の解決にしか効かない)。300 秒の打ち切りに掛かりうる |
| 300 秒の打ち切り | 冷えた最初の 1 回や依存の多い crate では打ち切られうる。打ち切られると出力は捨てられ、何も言わない。依存の無い crate は 1 回 0.3〜0.5 秒(実測)で、依存の多い crate は測っていない |
| 並べた Edit と fmt の競合(未測) | 同じ crate のファイルを並べて Edit すると、前の編集の fmt が書き換えたファイルを、次の Edit が読み直す必要が出うる。同じ crate でフックが 2 本同時に走る場合は、cargo のロックで順に走り、両方が診断を返した(実測) |

`block-git-add-all.sh` / `block-commit-md-heading.sh` / `block-protected-branch-edit.sh` の残る穴:

| 残る穴 | 内容 |
| --- | --- |
| 一括 add・行頭 `#` の取りこぼし | 判定表 `lib/git-add-all-cases.sh` / `lib/commit-md-heading-cases.sh` の `miss` の行。`bash -c` の中は、引用符の中を見ない引き換えに受け入れた |
| 行頭 `#` の止めすぎ | 引用符の外に `git commit` があれば、同じ入力の別のヒアドキュメント(`gh pr create` の本文など)やシェルのコメント行の行頭 `#` でも止める |
| 保護ブランチを見る場所 | 編集先ではなくフックの作業ディレクトリで見る(リポジトリの外を編集しても止める。作業ディレクトリが外なら、リポジトリの中を編集しても見ない) |
| detached HEAD | `git describe --contains --all HEAD` の名前で見る。保護ブランチの先端に作業ブランチも並んでいると、その名前が返って見ない |
| jq が無い環境 | `block-git-add-all.sh` と `block-commit-md-heading.sh` は jq でコマンドを取り出すので、jq が無いと素通りする |

### 「代替不能」が実際に不発だったとき、手動で肩代わりする

下の表のフックは、カナリア(次項)で不発が確定したら「記録のみ」で終わらせず、止めるはずだった操作を手動で確認する
(`分類: hook-environment-guard-miss`)。`block-code-style-violation.sh` と `block-lint-suppression.sh` で手動の確認が要るのは、
上の表で CI の代替が**無し**の分だけ(typescript を選んでいないリポジトリの TS / JS・TS / JSX と、コード規約の Python・Rust)。

| 不発したフック | 手動で確認すること |
| --- | --- |
| `block-git-during-verification-agent.sh` | 作業ツリーを書き換えるサブエージェントの実行中に作られたコミットの diff を、そのエージェントが返したはずの内容とだけ照合する(意図しない変更が紛れていないか) |
| `block-parent-session-edit.sh` | このセッションの親の Edit / Write の履歴を見直し、implementation-flow の中でリポジトリの中のファイルを編集していないか確認する |
| `wire-githooks.sh` | push するリポジトリのルートで `git config --show-origin --get core.hooksPath` と `git rev-parse --git-path hooks` を見る。前者が何も出さず、後者の示す置き場に動くフックも無ければ `bash harness/githooks/set-hooks-path.sh` を走らせる。別の値(空の値を含む)か動くフックがあれば、push の前に `bash harness/githooks/pre-push` を手で走らせる |
| `block-run-without-install.sh` | **セッションの Bash 実行履歴を遡る。** 実行した跡はリポジトリに残らないので、見られるのは履歴だけ。`npx` 等を実行していたら、それが持ち込んだファイルが作業ツリーに無いかを `git status` で確かめる |
| `block-issue-without-flow-kind.sh` | このセッションで作った Issue に、`flow:*` ラベル 1 つか、本文の提案の行・通さない行があるか確かめる。無ければ `implementation-flow` フェーズ 1「種類の確定」の 4 で決めて付ける |
| `block-issue-assign.sh` | このセッションで触った Issue の assignees に、自分で付けたものが無いか確かめる。あれば外す |
| `block-issue-comment-format.sh` | このセッションで自リポジトリの Issue に書いたコメントの先頭 2 行を、`implementation-flow` の `issue-comment-format.md` の書式と照合する |
| `block-git-add-all.sh` | このセッションで作ったコミットを `git show --stat <コミット>` で見て、意図しないファイル(`.env`・生成物など)が入っていないか確かめる |
| `block-commit-md-heading.sh` | `git log origin/main..HEAD --format=%B \| grep -n '^#'` が何も出さないこと |
| `block-protected-branch-edit.sh` | `git branch --show-current` が保護ブランチでなく、`git log origin/main..main` が何も出さないこと |
| `block-code-style-violation.sh` | `git diff origin/main...HEAD` で足した TS / JS・Python・Rust の行に、「何を置いているか」の表の同じフックの行が言語ごとに挙げた違反が無いか見る(形の細部はフックの冒頭。テストの入れ子は「テストのファイルとみなす綴り」のファイルだけ。判定表の入力の形でフックへ流してもよい)。typescript を選んだリポジトリの TS / JS は、`bash harness/githooks/typescript/pre-push-checks.sh` が、ファイルごとに違反の数が増えた分を出す(commit した分だけ。node か使える `typescript` が無ければ「飛ばします」と出るので、その場合は手で見る) |
| `block-lint-suppression.sh` | `git diff origin/main...HEAD -- '*.ts' '*.tsx' '*.mts' '*.cts' '*.jsx' \| grep -nP '^\+.*(biome-ignore(?!-end)\|(es\|ox)lint-disable)'` が何も出さないこと(範囲の終わりの `biome-ignore-end` は数えない。Rust は層 2 の `lint-level-attributes.sh` が見る)。この grep は足した `+` の行をすべて拾う。typescript を選んだリポジトリの `bash harness/githooks/typescript/pre-push-checks.sh` は、ファイルごとに抑制の数が増えた分だけを数え、同じ行のコードだけの書き換え・前後の空白だけの書き換え・同じファイルで消して別の箇所へ同じ綴りを足す変更は数えない(このフックと同じ) |

### 発火しているかを確かめる(カナリア)

`hook-canary.sh` は `echo hook-canary` を必ず deny する。push の前にこれを 1 度実行すると、
silent だったフックの不発が detected に変わる。

**通った = 不発、ではない。** カナリアは自分の取りこぼしと本当の不発を区別できないので、
通ったときは PreToolUse の痕跡を見て決める。

| カナリア | 実行中フラグのマーカー | 発火ログの見出し | 読み方 |
| --- | --- | --- | --- |
| deny された | — | — | **発火している** |
| 通った | ある | — | **カナリアの取りこぼし**。Task/Agent のフックは発火している(不発と書かない) |
| 通った | 無い | ある | SessionStart は発火している。PreToolUse は不明 |
| 通った | 無い | 無い | **本当に不発**(`分類: hook-environment`) |

```bash
ls -d "${TMPDIR:-/tmp}/agent-harness-verification-agents-${CLAUDE_CODE_SESSION_ID:-}"
grep -c $'\tsession\t' "${TMPDIR:-/tmp}/agent-harness-firings-${CLAUDE_CODE_SESSION_ID:-}.log"
```

**マーカーは作業ツリーを書き換えるサブエージェントを 1 度でも通した後にしか現れない。**
`track-verification-agent-activity.sh` がその Task/Agent でしか作らないため、着手直後に
カナリアを実行した回は 2 行目に当たらず、マーカー無しの枝へ落ちる。

マーカーが言えるのは **`Task|Agent` の PreToolUse か PostToolUse のどちらかが発火した**まで。
`mkdir -p` が `hook_event_name` の分岐より手前にあるので、PostToolUse だけでも作られる。

見出しのほうは `record-firings.sh` が **SessionStart** で書く。ログファイル自体は PostToolUse の
追記でも作られるので、**ファイルの有無ではなく見出し行を数える**。

`CLAUDE_CODE_SESSION_ID` が無い環境では、`…-*` の glob で出たものが**別セッションの残骸**で
ないかを見出しの時刻で確かめる(tmp はコンテナに残る)。

**同じ「リモート実行環境」でも発火する場合としない場合がある**ので、不発を前提に設計しつつ、
発火する側を捨てない(層 3 に置く価値はある)。起動時の作業ディレクトリ・並べたリポジトリの数で
発火が割れた対照は「実測したフックの入力と起動」の「起動の形で発火が割れた対照」。

**カナリアだけは外部コマンドに依存しない**(`jq` は在れば使う程度)。落ちると、配線が読まれていない場合とまったく同じ
見え方になるため(`hook-canary.sh` の冒頭)。

deny のメッセージは、`jq` / `python3` が欠けていればその名前も併せて出す。**カナリアが
通っても、これらを使う他のフックは同じフェイルオープンで黙って素通りする**ため。

検出そのものは指示ベースだが、**失敗しても穴は開かない**。ゲートは git hooks と CI にあり、
カナリアはそれが効いているかを知るためだけのもの。指示ベースに置いてよいのは、
失敗してもガードが破れない検出系だけ。

## 実測したフックの入力と起動

フックの設計が前提にしている、Claude Code と実行環境の振る舞い。計測用のフック(入力を tmp へ書き出すだけ。
測り終えて消した)で確かめた(2026-10-10、Claude Code on the web の 1 セッション。後の 2 つの表は別に測った版を添える)。
版や実行環境が変わったら測り直す。

### サブエージェントの起動とフックの入力

| 確かめたこと | 結果 |
|---|---|
| `planner` / `implementer` が定義どおり起動するか | implementer 3 回・planner 4 回、すべて起動した(`Agent type not found` は出ない)。`tools` は定義どおり(planner は Edit / Write を持たない) |
| implementer **自身**の `git add` | 前面で起動した implementer の中の `git add --dry-run` は deny された。そのとき実行中の印も在った |
| implementer の実行中に**親**の `git add` を挟めるか | 挟めなかった。同じメッセージに Agent(前面)と Bash を並べると、Bash の PreToolUse は Agent の PostToolUse の後に来た(1 回)。Agent を並べた場合は測っていない |
| Agent の PreToolUse の入力に `run_in_background` が載るか | `tool_input` に `true` / `false` で載る(Agent の PreToolUse 6 件すべて) |
| `run_in_background: false` を渡して前面で起動したか | 11 回とも、起動の直後には返らなかった(最初は前面)。起動から 120 秒以内に終わった 4 回(5.7〜49.6 秒)は前面のまま完了の結果が返った。120 秒を超えた 7 回(planner・plan-reviewer・implementer・実装検証のエージェント)は、すべて起動から 120.4〜120.6 秒で「Async agent launched」が返り、背景へ移された |
| `run_in_background` を省き、同じメッセージに複数の Agent を並べた起動 | 読み取り専用のレビュアー 9 件(2 メッセージ)は、すべて起動から 0.5〜16.8 秒で「Async agent launched」が返った(最初から背景)。作業ツリーを書き換えるエージェントをこの形で起動した場合は測っていない |
| 前面で起動したときの PostToolUse | 完了時に来る(`tool_response.status: "completed"`) |
| 背景で起動したときの PostToolUse | 起動の直後に来る(`"async_launched"` / `isAsync: true` / `agentId` 付き)。120 秒で背景へ移されたエージェントは、完了の時点で印のディレクトリが空だった。移された implementer では「Async agent launched」が返った時刻と印のディレクトリの mtime が一致したので、移された時点で PostToolUse が来て印が消えたと読める(その瞬間の入力は取れていない) |
| Agent の Pre と Post を結び付ける ID | 両方に同じ `tool_use_id` が載る(揃った 6 組すべて) |
| `SubagentStop` | 前面(1 回)・背景(1 回)とも完了時に届いた(`agent_id` / `agent_type` 付き)。背景で起動したものを `TaskStop` で止めたときは届かなかった |
| サブエージェントの中の呼び出しを PreToolUse で見分けられるか | 見分けられる。サブエージェントの中の Bash / Write / Edit には `agent_id` / `agent_type` が載り、親の呼び出しには無い。`session_id` は親と同じ。Agent 自身の PreToolUse には起動される側の `agent_id` が無く(`subagent_type` だけ)、PostToolUse の `tool_response.agentId` で分かる |
| セッションの途中で `.claude/settings.json` に足した配線 | 足した直後から効いた(`SubagentStop`) |
| セッションの途中でプラグインの `hooks/hooks.json` を書き換えた配線 | 次のセッションから効いた |
| セッションの途中でプラグインのフックのスクリプト本体を書き換えた | 次の発火から効いた |
| ディレクトリソースのマーケットプレイスから install したプラグインの `CLAUDE_PLUGIN_ROOT` | install 後もマーケットプレイスのフォルダを指した(キャッシュの写しは使われない)。github ソースはクローン先 |
| セッションの途中でプラグインのスキルを書き換えた | 次のセッションか、`/reload-plugins` の後から効いた |

未測: 前面で起動したサブエージェントを人が止めたとき(Esc / 停止ボタン)に、PostToolUse と
`SubagentStop` が来るか。

別のセッションで観察したこと(上の計測には入っていない):

- セッションの途中で `.claude/agents/` に足した定義が、同じセッションの途中から呼べた。
  `implementation-flow`「サブエージェントの使い方」の「呼べないことがある」とは別の結果で、どちらも起きる
- プラグインの `agents/` に足した定義を同じセッションの途中から呼べるか、`/reload-plugins` で呼べるかは未測
- `block-git-during-verification-agent.sh` はコマンドの文字列だけを見るので、git を実行しない
  コマンドも、ダブルクォートの外に `git add` の綴りを含むだけで止まる(形は「カバー範囲と残る穴」)

**判定の分かれ目:** git 操作の競合は、**誰の呼び出しか**と**いま前面か背景か**を分けて見る。前面の起動中に git を叩きうるのは
サブエージェント自身で、背景の起動中は親も動く。印が効くのは背景へ移される前までで、移された後は実行が続いていても印は無い。
前面だったかは渡した値ではなく返りで見る。完了の結果なら最後まで前面、起動の約 120 秒後に
「Async agent launched」が返ったら前面から移されたもの、起動の直後に返ったら最初から背景。

### 起動の形で発火が割れた対照

同じ日・同じ Issue の 2 つのセッションで、プロジェクトの `.claude/settings.json` に配線したフックの発火が割れた。

| | 1 つ目 | 2 つ目 |
|---|---|---|
| 起動 | Issue の assigned で起動した routine(3 リポジトリを `/home/user` 配下に並べる) | 前のセッションが別のセッションとして起動(対象のリポジトリだけ) |
| 起動時の作業ディレクトリ | `/home/user` | リポジトリルート |
| セッションの中で見た `CLAUDE_PROJECT_DIR` | 空 | 空 |
| `echo hook-canary` | 通った | deny された |
| 発火ログの見出し(SessionStart) | 無い | ある |
| 読み方(上の「発火しているかを確かめる(カナリア)」の表) | 本当に不発 | 発火している |

その `.claude/settings.json` のコマンドは `${CLAUDE_PROJECT_DIR:-.}` を基準にしていた。差は起動時の
作業ディレクトリとリポジトリの数だけだが、**どちらが効いたかは切り分けていない**。候補は 2 つで、
複数リポジトリの起動ではプロジェクトの settings が読まれないか、読まれても `.` が `/home/user` を
指してスクリプトが見つからないか。フックのプロセスから見た環境変数は測っていない。

**判定の分かれ目:** 不発を見たら、まず起動時の作業ディレクトリがリポジトリルートかを見る。違うなら、
その回の不発は実行環境の性質ではなく起動の形の結果かもしれない。切り分けるまでは両方を残す。

プラグインのフックから見た値は、`claude -p --plugin-dir`(2.1.332)で次のように測った。上の表の「空」は
セッションの Bash ツールの中で見た値で、プラグインのフックで空になる起動は観測していない。

| 値 | 単一リポジトリの起動 | `/home/user` に並べて `--add-dir` で開く起動 |
|---|---|---|
| `CLAUDE_PROJECT_DIR` | 起動時の作業ディレクトリ(そのリポジトリ) | 起動時の作業ディレクトリ(親ディレクトリ。並べた全リポジトリがその下に入る) |
| `$PWD` と入力の `cwd` | `cd` に従って動く | `cd` に従って動く |

## 例外(エスケープハッチ)

- `block-parent-session-edit.sh` が implementation-flow の外の作業でも拒否したら、その Edit / Write を
  `implementer` に渡す。正規の抜け方はこれだけ(残る穴は「カバー範囲と残る穴」)。
  拒否を外すためだけに `harness-record` / `harness-growth` を起動しない
- `post-merge-review.sh` はマージを**ブロックしない**(`additionalContext` を返すだけ)。マージは人の判断で行われるので、記録が無いことを理由に止めても記録の質は上がらないため
  - 検知対象は `mcp__github__merge_pull_request` と `gh pr merge` のみ。素の `git merge` は見ない(ベースブランチの取り込みで日常的に走るため、拾うと誤発火のほうが多くなる)
- `block-git-during-verification-agent.sh` は、種類ごとの有効期間(フックの本文)より古いマーカーを無視する。実行が異常終了してマーカーを消し損ねたときに、恒久的にブロックし続けないため(フェイルオープン側へ倒す)
  - 拒否されたのに該当するサブエージェントが動いていないなら、中断で PostToolUse が来ずに残った印。拒否文に出るディレクトリの `active.<種類>.*` がそれで、有効期間を過ぎれば無視される。**待たずに消すかは利用者に確認してから**、そのファイルを `rm` で消す。本当に実行中の印を消すと、そのサブエージェントが終わる前に git 操作が通る
- `track-verification-agent-activity.sh` が見るのは `plan-reviewer` / `test-reviewer` / `implementer` だけ。`planner` など道具か定義で作業ツリーを書き換えないサブエージェントは、対象にすると背景で起動できなくなるうえ、定義に反した書き換えは返った後の `git status` で見つかる。**誤検知で止まるフックは、エスケープハッチを足す運用を招いて全体が信用されなくなる**

## 動作確認

agent-harness のリポジトリルートから走らせる。

```bash
# 判定表を 1 本だけ走らせる(<名前> は「配線」の表)
bash plugins/harness-core/hooks/lib/<名前>-cases.sh

# まとまりごとに走らせる(まとまりの一覧はスクリプトの冒頭)
bash harness/githooks/run-case-tables.sh hooks

# 個々のフックへ JSON を直接流す
echo '{"tool_input":{"command":"echo hook-canary"}}' | bash plugins/harness-core/hooks/hook-canary.sh
echo '{"tool_input":{"command":"npx create-vite"}}' | bash plugins/harness-core/hooks/block-run-without-install.sh
echo '{"hook_event_name":"SessionStart","session_id":"x"}' | bash plugins/harness-core/hooks/session-url-notice.sh
echo '{"tool_name":"Bash","tool_input":{"command":"gh pr merge 1"}}' | bash plugins/harness-core/hooks/post-merge-review.sh
```

- `wire-githooks.sh` は `core.hooksPath` を書き換えるので、直接流して試すなら `CLAUDE_PROJECT_DIR` を一時リポジトリへ向ける
- Bash を見るフック（`block-git-add-all.sh`・`block-commit-md-heading.sh`・`block-run-without-install.sh` など）の deny の行を Bash で直接打つと、配線したあとのフック自身に止められる。確かめるときは判定表を走らせる

## 関連するスキル

- `../skills/implementation-flow/` — フェーズ 7 で push の前にカナリアを実行する。「役割の分担」の親の編集の禁止を `block-parent-session-edit.sh` が、「種類の確定」の 4 を `block-issue-without-flow-kind.sh` が、経過コメントの書式(`issue-comment-format.md`)を `block-issue-comment-format.sh` が強制する
- `../skills/commit/` — コミットメッセージの書き方と分割。`block-git-add-all.sh` / `block-commit-md-heading.sh` が対応する規範
- `../skills/pull-request/` — PR 本文の書き方(対象リポジトリの `.claude/.pr-template.yml` に従う)
- `../skills/harness-record/` — `record-firings.sh` のログを `scripts/firing-lines.sh` が読み、「発火」欄に貼る行へ変換する
- `../skills/harness-growth/` — どの層・どちらのリポジトリへ置くかを決める(層の序列は上の表)

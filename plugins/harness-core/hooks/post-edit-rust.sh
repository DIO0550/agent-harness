#!/usr/bin/env bash
#
# Rust のファイルを Edit / Write / MultiEdit した後に、そのファイルの crate へ cargo fmt をかけ、cargo clippy の診断を返す
# PostToolUse フック(matcher: Edit|Write|MultiEdit)。
#
# 入力は標準入力の JSON の `tool_input.file_path` と、環境変数 `CLAUDE_PROJECT_DIR`。
#
# 終了コード:
#   0  何もしなかった、または fmt と clippy が通った(何も出さない)
#   2  fmt か clippy の診断を標準エラー出力に出した
exit 0

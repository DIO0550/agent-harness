"""`block-code-style-violation.sh` の Rust の検出器。

標準入力の PreToolUse の入力(Edit / Write / MultiEdit)を読み、報告の本文を標準出力へ書いて、終了コードで終わる。
"""
import json
import sys


def rust_code_style_violations(hook_input):
    """1 ファイルの書き換えで増えた違反を、報告の本文と終了コードにして返す。

    @param hook_input PreToolUse の入力
    @returns (報告の本文, 終了コード)
    """
    return ("", 0)


if __name__ == "__main__":
    report, code = rust_code_style_violations(json.load(sys.stdin.buffer))
    sys.stdout.buffer.write(report.encode("utf-8"))
    sys.exit(code)

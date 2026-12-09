"""`block-code-style-violation.sh` の Python の検出器。

標準入力の PreToolUse の入力(Edit / Write / MultiEdit)から書き換え後の Python の内容を組み、その編集で増えた
`[else-if-chain]`(`elif` の連鎖と、`else:` の直下に `if` だけを置いた形。連鎖 1 本を先頭の `if` で 1 件と数える。
規範は rules/naming.md「条件を組んだ式に名前を付ける」)を 1 件 1 行で標準出力へ書く。

終了コード: 0 = 増えた違反が無い・対象外の拡張子・置き換え元が見つからない・書き換え前か後を構文解析できない / 1 = 違反を報告した。
それ以外(捕まえていない例外)はフックが「走り切れなかった」として止める。

書き換え前から在った違反は数えない。違反は規則と(空白を詰めた)先頭の `if` の条件の綴りで突き合わせる。
書き換え後の内容を組む規則(`content_after_edit` / `apply_edit`)は code-style-violations.cjs の
`contentAfterEdit` / `applyEdit` の写しで、片方を直したら両方を直す。書き換え前の内容は、cjs と同じく CRLF を LF に変えずに読む。
入力の JSON と報告は、ロケールで標準入出力が UTF-8 でなくても(LC_ALL=C で UTF-8 モードが無い等)UTF-8 で読み書きする。
"""
import ast
import collections
import json
import os
import re
import sys


def python_code_style_violations(hook_input):
    """1 ファイルの書き換えで増えた違反を、報告の本文と終了コードにして返す。

    @param hook_input PreToolUse の入力
    @returns (報告の本文, 終了コード)。違反が無い・対象外の拡張子・置き換え元が見つからない・構文解析できなければ ("", 0)
    """
    no_violation = ("", 0)
    tool_input = hook_input.get("tool_input") or {}
    file_path = os.path.abspath(os.path.join(hook_input.get("cwd") or os.getcwd(), str(tool_input.get("file_path", ""))))
    if os.path.splitext(file_path)[1] != ".py":
        return no_violation

    def read_current():
        """@returns 書き換え前の内容(CRLF も変えずに読む)。ファイルがまだ無ければ None"""
        try:
            with open(file_path, encoding="utf-8", errors="replace", newline="") as source:
                return source.read()
        except OSError:
            return None

    def content_after_edit(text):
        """@param text 書き換え前の内容
        @returns 書き換え後の内容。置き換え元が見つからない(ツールのほうが失敗する)なら None
        """
        if isinstance(tool_input.get("content"), str):
            return tool_input["content"]
        edits = tool_input["edits"] if isinstance(tool_input.get("edits"), list) else [tool_input]
        for edit in edits:
            text = apply_edit(text, edit)
        return text

    def apply_edit(text, edit):
        """@param text 適用前の内容(前の置き換えが失敗していれば None)
        @param edit `old_string` / `new_string` / `replace_all` を持つ置き換え 1 件
        @returns 適用後の内容。`text` が None か、`old_string` が見つからなければ None
        """
        if text is None:
            return None
        old_string = text_field(edit, "old_string")
        new_string = text_field(edit, "new_string")
        if old_string not in text:
            return None
        if edit.get("replace_all") is True:
            return text.replace(old_string, new_string)
        return text.replace(old_string, new_string, 1)

    def text_field(edit, name):
        """@returns `edit` の `name` を文字列にしたもの。無い・null なら空文字列"""
        value = edit.get(name)
        return "" if value is None else str(value)

    def violations_in(text):
        """@param text ファイルの内容
        @returns 違反の一覧(`rule` / `line` / `message` と、書き換え前後の突き合わせに使う `key`)。
            構文解析できない(構文エラー・孤立サロゲートなど `ValueError` になる内容)なら None
        """
        try:
            tree = ast.parse(text)
        except (SyntaxError, ValueError):
            return None
        chained = [node for node in ast.walk(tree) if is_chained(node)]
        continuations = {id(node.orelse[0]) for node in chained}
        heads = [node for node in chained if id(node) not in continuations]
        return [chain_violation(text, head) for head in heads]

    def is_chained(node):
        """@returns `node` が `if` で、`else` 側がちょうど `if` 1 文なら True"""
        if not isinstance(node, ast.If):
            return False
        return len(node.orelse) == 1 and isinstance(node.orelse[0], ast.If)

    def chain_violation(text, head):
        """@param head 連鎖の先頭の `if`
        @returns その連鎖 1 本の違反
        """
        condition = re.sub(r"\s+", " ", ast.get_source_segment(text, head.test) or "")
        message = f"if {condition}: … elif — elif を連ねない"
        return {"rule": "else-if-chain", "line": head.lineno, "message": message, "key": ("else-if-chain", message)}

    def added_violations(after, before):
        """@returns `after` のうち、同じ `key` の違反が `before` に残っていないもの"""
        remaining = collections.Counter(violation["key"] for violation in before)
        added = []
        for violation in after:
            remaining[violation["key"]] -= 1
            if remaining[violation["key"]] < 0:
                added.append(violation)
        return added

    current = read_current()
    edited = content_after_edit(current)
    if edited is None:
        return no_violation
    after = violations_in(edited)
    before = [] if current is None else violations_in(current)
    unparsable = after is None or before is None
    if unparsable:
        return no_violation
    added = added_violations(after, before)
    if not added:
        return no_violation
    lines = [f"[{violation['rule']}] {file_path}:{violation['line']}: {violation['message']}\n" for violation in added]
    return "".join(lines), 1


if __name__ == "__main__":
    report, code = python_code_style_violations(json.load(sys.stdin.buffer))
    sys.stdout.buffer.write(report.encode("utf-8"))
    sys.exit(code)

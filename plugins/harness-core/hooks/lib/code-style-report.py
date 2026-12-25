"""`block-code-style-violation.sh` の Python と Rust の検出器と `block-lint-suppression.sh` の検出器が共有する、報告の組み立て。

PreToolUse の入力(Edit / Write / MultiEdit)から書き換え前と書き換え後の内容を組み、検出器が渡す違反の一覧を両方に当てて、
書き換えで増えた違反だけを 1 件 1 行の報告にする。検出器は `-I` で走るのでこのファイルを import できず、`importlib` で読む。

書き換え後の内容を組む規則(`content_after_edit` / `apply_edit`)は code-style-violations.cjs の `contentAfterEdit` / `applyEdit` の
写しで、片方を直したら両方を直す。書き換え前の内容は、cjs と同じく CRLF を LF に変えずに読む。
"""
import collections
import os


def code_style_report(hook_input, extension, violations_in):
    """1 ファイルの書き換えで増えた違反を、報告の本文と終了コードにして返す。

    違反は検出器が決める `key`(行番号を含めない)で突き合わせ、書き換え前に同じ `key` の違反が残っていない分を増えたとみなす。

    @param hook_input PreToolUse の入力
    @param extension 検出器が見る拡張子(`.py` / `.rs` / `.ts` など)
    @param violations_in ファイルの内容を受け取り、違反の一覧(`rule` / `line` / `message` / `key` を持つ辞書)を返す関数。
        読めない内容なら None を返す
    @returns (報告の本文, 終了コード)。報告の行は `[<規則>] <ファイルの絶対パス>:<行>: <本文>`。増えた違反が無い・拡張子が
        `extension` でない・置き換え元が見つからない・書き換え前か後を `violations_in` が読めなければ ("", 0)、それ以外は 1
    """
    no_violation = ("", 0)
    tool_input = hook_input.get("tool_input") or {}
    file_path = os.path.abspath(os.path.join(hook_input.get("cwd") or os.getcwd(), str(tool_input.get("file_path", ""))))
    if os.path.splitext(file_path)[1] != extension:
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
    unreadable = after is None or before is None
    if unreadable:
        return no_violation
    added = added_violations(after, before)
    if not added:
        return no_violation
    lines = [f"[{violation['rule']}] {file_path}:{violation['line']}: {violation['message']}\n" for violation in added]
    return "".join(lines), 1

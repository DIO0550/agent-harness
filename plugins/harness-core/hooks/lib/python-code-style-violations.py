"""`block-code-style-violation.sh` の Python の検出器。

標準入力の PreToolUse の入力(Edit / Write / MultiEdit)から書き換え後の Python の内容を組み、その編集で増えた次の違反を
1 件 1 行で標準出力へ書く。

| 報告のタグ | 違反 | 規範 |
| --- | --- | --- |
| `[else-if-chain]` | `elif` の連鎖と、`else:` の直下に `if` だけを置いた形。連鎖 1 本を先頭の `if` で 1 件と数える | rules/naming/naming.md「条件を組んだ式に名前を付ける」 |
| `[nesting-depth]` | ブロックのネストが 4 段目に入る文を置いた(4 段目以上の文をそれぞれ 1 件) | rules/coding/coding.md「ルール」 |
| `[parameter-count]` | `def`・`async def`・`lambda` の引数が 4 つ以上(位置専用・キーワード専用も数え、`*args`・`**kwargs` は 1 つずつ。最も近い外側のスコープがクラスの `def` は `@staticmethod` を除き最初の引数を数えない) | rules/coding/coding.md「関数のシグネチャ」 |

終了コード: 0 = 増えた違反が無い・対象外の拡張子・置き換え元が見つからない・書き換え前か後を構文解析できない / 1 = 違反を報告した。
それ以外(捕まえていない例外)はフックが「走り切れなかった」として止める。

書き換え前から在った違反は数えない。違反は規則と報告の本文(先頭の `if` の条件・文の見出しを空白を詰めて書いたもの、関数名と数えた引数の
名前の並び。行番号・深さ・型注釈・既定値は入れない)で突き合わせる。
ネストの段に数える文は `NESTING_STATEMENTS`(`elif` は前の `if` と同じ段、`else:` の直下の `if` は 1 段深い)、数え直す境界は
`NESTING_RESTARTS` が持つ。ESLint の `max-depth` との違いは hooks/README.md「ネストの数え方」。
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

# `except`・`except*`・`finally` とループ・try の `else:` はその文の 1 段の中、`case` は段に数えない。
# `ast.TryStar`(3.11)・`ast.Match`(3.10)が無い python3 では、その構文を含む内容がそもそも構文解析できない。
NESTING_STATEMENTS = tuple(
    kind
    for kind in (
        ast.If, ast.For, ast.AsyncFor, ast.While, ast.With, ast.AsyncWith, ast.Try,
        getattr(ast, "TryStar", None), getattr(ast, "Match", None),
    )
    if kind is not None
)
# `class` の本体は定義時に 1 度走る文の並びで、JS の static ブロック(ESLint の `max-depth` が数え直す)に当たる。
# `lambda` は本体に文を置けないので境界にしない。
NESTING_RESTARTS = (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)
SCOPE_KINDS = (ast.FunctionDef, ast.AsyncFunctionDef, ast.Lambda, ast.ClassDef)
MAX_NESTING_DEPTH = 3
MAX_PARAMETERS = 3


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
        chain_violations = [chain_violation(text, head) for head in heads]
        parents = {id(child): node for node in ast.walk(tree) for child in ast.iter_child_nodes(node)}
        return chain_violations + nesting_depth_violations(text, tree, parents) + parameter_count_violations(tree, parents)

    def is_chained(node):
        """@returns `node` が `if` で、`else` 側がちょうど `if` 1 文なら True"""
        if not isinstance(node, ast.If):
            return False
        return len(node.orelse) == 1 and isinstance(node.orelse[0], ast.If)

    def chain_violation(text, head):
        """@param head 連鎖の先頭の `if`
        @returns その連鎖 1 本の違反
        """
        condition = flattened(ast.get_source_segment(text, head.test) or "")
        return violation_at(head, "else-if-chain", f"if {condition}: … elif — elif を連ねない")

    def nesting_depth_violations(text, tree, parents):
        """@param tree `text` の構文木
        @param parents `tree` の節の `id` から親の節への対応
        @returns 段を増やす文のうち、4 段目以上に入るものの違反(`elif` は前の `if` と同じ段なので報告しない)
        """
        statements = [node for node in ast.walk(tree) if adds_nesting_level(node, parents)]
        return [nesting_violation(text, node) for node in statements if nesting_depth_of(node, parents) > MAX_NESTING_DEPTH]

    def adds_nesting_level(node, parents):
        """@param parents 節の `id` から親の節への対応
        @returns `node` が段を増やす文か(`elif` は増やさない)
        """
        if not isinstance(node, NESTING_STATEMENTS):
            return False
        return not is_elif(node, parents)

    def is_elif(node, parents):
        """@returns `node` が `elif` か。`elif` と `else:` の直下の `if` は ast で同じ形なので、親の `if` と同じ列にあるかで見分ける"""
        parent = parents.get(id(node))
        continues_else = is_chained(parent) and parent.orelse[0] is node
        return continues_else and node.col_offset == parent.col_offset

    def nesting_depth_of(node, parents):
        """@returns `node` が入る段(数え直す境界の直下の文が 1 段目)"""
        levels = [ancestor for ancestor in ancestors_in_scope(node, parents) if adds_nesting_level(ancestor, parents)]
        return 1 + len(levels)

    def ancestors_in_scope(node, parents):
        """@returns `node` の祖先を近い順に、数え直す境界の手前まで並べたもの"""
        ancestor = parents.get(id(node))
        while ancestor is not None:
            if isinstance(ancestor, NESTING_RESTARTS):
                return
            yield ancestor
            ancestor = parents.get(id(ancestor))

    def nesting_violation(text, node):
        """@returns 段を増やす文 `node` の違反"""
        return violation_at(node, "nesting-depth", f"{nesting_heading_of(text, node)} — ブロックのネストは {MAX_NESTING_DEPTH} 段まで")

    def nesting_heading_of(text, node):
        """@returns 文の先頭から見出しの最後の式の終わりまでの綴り(空白を詰める。行末コメント・`:`・見出し全体を囲む括弧の閉じ括弧は
            含めない)。`try` と `try … except*` は `try`
        """
        if isinstance(node, (ast.Try, getattr(ast, "TryStar", ()))):
            return "try"
        last = last_heading_expression(node)
        span = ast.Pass(lineno=node.lineno, col_offset=node.col_offset, end_lineno=last.end_lineno, end_col_offset=last.end_col_offset)
        return flattened(ast.get_source_segment(text, span))

    def last_heading_expression(node):
        """@param node `try` を除く、段を増やす文
        @returns 見出しの最後の式(`with` は最後の項目の `as` の先か、`as` が無ければその式)
        @throws TypeError 見出しの取り方を決めていない種類の文なら
        """
        if isinstance(node, (ast.If, ast.While)):
            return node.test
        if isinstance(node, (ast.For, ast.AsyncFor)):
            return node.iter
        if isinstance(node, (ast.With, ast.AsyncWith)):
            last_item = node.items[-1]
            return last_item.optional_vars or last_item.context_expr
        if isinstance(node, getattr(ast, "Match", ())):
            return node.subject
        raise TypeError(f"見出しの取り方を決めていない文: {type(node).__name__}")

    def parameter_count_violations(tree, parents):
        """@param parents `tree` の節の `id` から親の節への対応
        @returns `def`・`async def`・`lambda` のうち、数える引数が `MAX_PARAMETERS` を超えるものの違反
        """
        functions = [node for node in ast.walk(tree) if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.Lambda))]
        counted = [(node, counted_parameter_names(node, is_method(node, parents))) for node in functions]
        return [parameter_count_violation(node, names) for node, names in counted if len(names) > MAX_PARAMETERS]

    def is_method(node, parents):
        """@returns `node` が `def` / `async def` で、最も近い外側のスコープ(`SCOPE_KINDS`)がクラスか。
            クラスの本体の `if`・`try`・`with` の下に置いた `def` もメソッドになる
        """
        if isinstance(node, ast.Lambda):
            return False
        return isinstance(enclosing_scope_of(node, parents), ast.ClassDef)

    def enclosing_scope_of(node, parents):
        """@returns `node` の祖先のうち、最も近い `SCOPE_KINDS` の節。モジュールの直下なら None"""
        ancestor = parents.get(id(node))
        while ancestor is not None and not isinstance(ancestor, SCOPE_KINDS):
            ancestor = parents.get(id(ancestor))
        return ancestor

    def counted_parameter_names(node, as_method):
        """@param as_method `node` をメソッドとして数えるか
        @returns 数える引数の名前を宣言の順に並べたもの(`*args` は `*`、`**kwargs` は `**` を付ける)。メソッドの最初の引数
            (self / cls)は、`@staticmethod` でなければ名前によらず除く
        """
        arguments = node.args
        positional = [argument.arg for argument in arguments.posonlyargs + arguments.args]
        receives_self = as_method and not is_static(node)
        variadic = [] if arguments.vararg is None else ["*" + arguments.vararg.arg]
        keyword_only = [argument.arg for argument in arguments.kwonlyargs]
        keywords = [] if arguments.kwarg is None else ["**" + arguments.kwarg.arg]
        return positional[1 if receives_self else 0:] + variadic + keyword_only + keywords

    def is_static(node):
        """@returns `node` に `@staticmethod`(`@builtins.staticmethod` のような属性の形も)が付いているか"""
        return any(decorator_name_of(decorator) == "staticmethod" for decorator in node.decorator_list)

    def decorator_name_of(decorator):
        """@returns デコレータの名前(`@a.b` は `b`)。名前でも属性でもない式なら None"""
        if isinstance(decorator, ast.Name):
            return decorator.id
        if isinstance(decorator, ast.Attribute):
            return decorator.attr
        return None

    def parameter_count_violation(node, names):
        """@param names `node` の数えた引数の名前
        @returns `node` の違反
        """
        return violation_at(node, "parameter-count", f"{parameter_list_of(node, names)} — 引数は {MAX_PARAMETERS} つまで")

    def parameter_list_of(node, names):
        """@param names `node` の数えた引数の名前
        @returns `<関数名>(<引数の並び>)`。`lambda` は `lambda <引数の並び>`
        """
        parameters = ", ".join(names)
        return f"lambda {parameters}" if isinstance(node, ast.Lambda) else f"{node.name}({parameters})"

    def flattened(source):
        """@returns `source` の空白の並び(改行を含む)を 1 つの空白に詰めたもの"""
        return re.sub(r"\s+", " ", source)

    def violation_at(node, rule, message):
        """@returns `node` の行で報告する違反(`key` は規則と報告の本文で、行番号を含めない)"""
        return {"rule": rule, "line": node.lineno, "message": message, "key": (rule, message)}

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

"""`block-code-style-violation.sh` の Rust の検出器。

標準入力の PreToolUse の入力(Edit / Write / MultiEdit)から書き換え後の Rust の内容を組み、その編集で増えた次の違反を
1 件 1 行で標準出力へ書く。書き換え前後の内容を組み、増えた違反を報告の行にするのは code-style-report.py(Python の検出器と共有する)。

| 報告のタグ | 違反 | 規範 |
| --- | --- | --- |
| `[combined-if-condition]` | `if` / `else if` の条件に二項の `&&` / `\\|\\|` をそのまま置いた形。報告の行は `if` の条件が始まる行 | rules/naming/naming.md「条件を組んだ式に名前を付ける」 |
| `[else-if-chain]` | `else if` と、`if` の連鎖 1 本だけを包んだ `else { if … }`。連鎖 1 本を先頭の `if` で 1 件と数える | rules/naming/naming.md「条件を組んだ式に名前を付ける」 |
| `[combined-ternary]` | 値として使う if(三項演算子に当たる式)の範囲の中に置いた、別の値として使う if(内側の if の行で 1 件) | rules/naming/naming.md「条件を組んだ式に名前を付ける」 |

終了コード: 0 = 増えた違反が無い・対象外の拡張子・置き換え元が見つからない・書き換え前か後を字句に分けられない / 1 = 違反を報告した。
それ以外(捕まえていない例外)はフックが「走り切れなかった」として止める。
違反は規則と報告の本文(`if` の条件を、最初の字句の先頭から最後の字句の終わりまでソースから切り出し、下の rustc が空白とみなす字の
並びを 1 つの空白に詰めたもの。行番号は入れない)で突き合わせる。
入力の JSON と報告は、ロケールで標準入出力が UTF-8 でなくても(LC_ALL=C で UTF-8 モードが無い等)UTF-8 で読み書きする。

字句の分け方は tightrope の harness/githooks/lib/rust-tokens.sh(c4f157b)と rust-lexical.sh(5c0efc1)を写したもの。
rustc が空白とみなす字(ASCII の空白と U+0085・U+200E・U+200F・U+2028・U+2029)で区切り、`//` から行末までと入れ子の `/* */`、
文字列・raw 文字列・バイト文字列・C 文字列・文字・バイト文字・ライフタイムを 1 字句に読む。生の識別子 `r#<語>` は、語がキーワード
なら `r#` を残す(`r#if` はキーワードの `if` と読まない)。記号は `::` `->` `&&` `||` だけを 2 字で 1 字句にし、それ以外は 1 字で
1 字句(`=>` は `=` と `>` の 2 字句)。閉じない文字列・コメント、文字にもライフタイムにも読めない `'`、対にならない括弧を含む
内容は、その手前の違反も含めて見ない。

数え方
- match のガード: `if` から本体の `{` までのあいだ(`(` `[` の中は飛ばす)に、括弧の深さ 0 の `=` とそれに隙間なく続く `>` が
  あれば、match のガードの if と読み、3 つの規則のどれにも数えない。本体の `{` より前に括弧の閉じか `;` が来る `if`
  (`matches!(x, P if c)` のガード・マクロの字句 `Token![if]`)も if と読まない
- 組んだ条件: 条件は `if` から括弧の深さ 0 で最初の `{` の手前まで(`if let` のパターンの括弧は `=` まで飛ばす)。単項の `&&` /
  `||`(参照の `&&x`・引数の無いクロージャ)とクロージャの本体の中は数えず、呼び出しの引数の中は数える。条件に `let` を含む
  if(let chain と `if let`)は、条件のどこにある `&&` / `||` も数えない(`if let Some(x) = f(a && b) {}` も通す)
- 連鎖の続き: `else` の直後の `if` と、`else { … }` のブロックを `if` の連鎖 1 本だけで満たした `if`。続きの if は自分を先頭に
  した連鎖を数えない
- 値として使う if: else を持つ if のうち、(a) `else` の直後でなく、直前の字句が `SEPARATORS` に無いもの(ファイルの先頭を含む)と、
  (b) 値として使う if の枝のブロックの末尾に置いたもの(枝の値は外側の if の値そのもの)。値として使う if の範囲(if から連鎖の
  最後のブロックの閉じまで)の中にある値として使う if を、同じ連鎖の if の範囲の中のものを除いて報告する

単項の `&&` / `||` の直前に置ける記号とキーワードの一覧(`SYMBOLS_BEFORE_UNARY` / `KEYWORDS_BEFORE_UNARY`)は tightrope の
harness/githooks/lib/chained-conditions.sh(d3a0259)の `symbol_before_unary` / `keyword_before_unary`(同じく直前がライフタイム
なら単項と読む。`break 'a &&x` の `&&` は参照)、文の区切りの一覧
(`SEPARATORS`)は同じく nested-value-if.sh(5c0efc1)の `statement_separator` の写し。

漏れの倒れる向き(2 つの一覧は倒れ方が違うので使い回さない)
- 単項の直前の一覧: 漏れると単項を二項と読み、止めすぎる。逆向きの漏れもあり、一覧の `<` `>` は比較と型引数の閉じにも来るので、
  `>` の直後の二項の `&&`(`if v == Foo::<A> && y {}`)を単項と読んで取りこぼす。クロージャの頭(単項の位置の `|` / `||`)も
  同じ一覧で読み、漏れると本体の `&&` を数えて止めすぎる
- 文の区切りの一覧: 漏れると文の if を値として使う if と読み、止めすぎる
- match のガードの印: 見落とすとガードの `&&` を数えて止めすぎる。if の条件の深さ 0 に `=>` は書けないので、ガードでない if を
  ガードと読む向きの漏れは無い

見ない形(取りこぼす)
- 字句に分けられない内容・`while` の条件・条件に `let` を含む if と match のガード・型引数の閉じの直後の `&&`
- 条件の括弧の深さ 0 にブロック式(`match x { … }`・`unsafe { … }`・`{ … }`)を置いた if は、その `{` を本体と読むので、
  その後ろの条件(`if unsafe { g() } && h {}` の `&& h`)と本当の本体の後ろの `else`(連鎖・値として使う if)を見ない。
  ブロック式を `( … )` で包めば見る
- ブロックの末尾の if(関数の本体・ブロック式・`=> {`・`|x| {` の末尾)は直前が文の区切りなので値として使う if と読まない。
  値として使う if の入れ子をそこへ移しても、直したことにはならない

止めすぎる形
- マクロの呼び出しの中(`quote! { … }` など)も同じ規則で数える
- 条件の中の `matches!(x, A if c && d)` のガードの `&&` も、呼び出しの引数の中として外側の if の条件に数える
- match の腕の `=>` の後ろとクロージャの本体に直接書いた else 付きの if は、値を返さない unit の if でも値として使う if と読む
  (unit かどうかは match が値か・クロージャを渡す先の型で決まり、字句では分からない)。unit の if なら本体を `{ … }` で包むと
  ブロックの末尾の if になって見なくなる。値を返す if を包んでも直したことにはならない(変数か関数へ出す)
"""
import bisect
import importlib.util
import json
import os
import re
import sys
from typing import NamedTuple

sys.dont_write_bytecode = True
_spec = importlib.util.spec_from_file_location(
    "code_style_report", os.path.join(os.path.dirname(os.path.abspath(__file__)), "code-style-report.py")
)
_report_module = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_report_module)
code_style_report = _report_module.code_style_report

WHITESPACE = re.compile("[ \t\n\v\f\r\u0085\u200e\u200f\u2028\u2029]+")
IDENTIFIER_CHARACTERS = "A-Za-z0-9_\u0080-\u0084\u0086-\u200d\u2010-\u2027\u202a-\U0010ffff"
IDENTIFIER = re.compile(f"[{IDENTIFIER_CHARACTERS}]+")
STRING_REST = re.compile(r'[^"\\]*(?:\\.[^"\\]*)*"', re.S)
RAW_STRING_HEAD = re.compile(r'(#*)"')
JOINED_PUNCTUATION = ("::", "->", "&&", "||")
STRING_PREFIXES = ("b", "c")
RAW_STRING_PREFIXES = ("r", "br", "cr")
KEYWORDS = frozenset(
    "as break const continue else enum extern false fn for if impl in let loop match mod move mut pub ref return static struct "
    "trait true type unsafe use where while async await dyn abstract become box do final macro override priv typeof unsized "
    "virtual yield try gen crate self super Self".split()
)
SYMBOLS_BEFORE_UNARY = frozenset("( [ { , ; : = ! & | < > + - * / % ^ @ . # $ ~ :: -> && ||".split())
KEYWORDS_BEFORE_UNARY = frozenset("as async become box break const for if in let match move mut return static where while yield".split())
SEPARATORS = frozenset("; { } ]".split())
OPENERS = {"(": ")", "[": "]", "{": "}"}
CLOSERS = frozenset(OPENERS.values())
CONDITION_STOPS = CLOSERS | {";"}
EXPRESSION_STOPS = CLOSERS | {",", ";"}


class Token(NamedTuple):
    """字句 1 つ。`kind` は I(識別子・キーワード)/ P(記号)/ S(文字列・文字)/ N(数)/ L(ライフタイム)。`start` / `end` は内容の中の位置"""
    text: str
    kind: str
    start: int
    end: int


class RustSource(NamedTuple):
    """字句に分けた内容。`closers` は開き括弧の位置から対の閉じ括弧の位置、`bodies` はガードでなく本体を持つ `if` の位置から本体の `{` の位置"""
    text: str
    tokens: list
    closers: dict
    bodies: dict


class UnreadableSource(Exception):
    """字句に分けられない内容(閉じない文字列・コメント、読めない `'`、対にならない括弧)"""


def rust_code_style_violations(hook_input):
    """1 ファイルの書き換えで増えた違反を、報告の本文と終了コードにして返す。

    @param hook_input PreToolUse の入力
    @returns (報告の本文, 終了コード)。違反が無い・対象外の拡張子・置き換え元が見つからない・字句に分けられなければ ("", 0)
    """

    def violations_in(text):
        """@param text ファイルの内容
        @returns 違反の一覧(`rule` / `line` / `message` と、書き換え前後の突き合わせに使う `key`)。字句に分けられなければ None
        """
        try:
            tokens = tokens_of(text)
            lexed = RustSource(text, tokens, closers_of(tokens), {})
        except UnreadableSource:
            return None
        source = lexed._replace(bodies=bodies_of(lexed))
        line_starts = [match.end() for match in re.finditer("\n", text)]

        ends = chain_ends_of(source)
        heads = chain_heads_of(source, ends)
        combined = combined_condition_violations(source)
        chains = chain_violations(source, ends, heads)
        nested = nested_value_if_violations(source, ends, heads)
        found = combined + chains + nested
        return [violation_of(found_violation, line_starts) for found_violation in sorted(found)]

    def violation_of(found_violation, line_starts):
        """@param found_violation (内容の中の位置, 規則, 報告の本文)
        @param line_starts 2 行目以降の各行が始まる位置
        @returns 報告する違反(`key` は規則と報告の本文で、行番号を含めない)
        """
        position, rule, message = found_violation
        line = bisect.bisect_right(line_starts, position) + 1
        return {"rule": rule, "line": line, "message": message, "key": (rule, message)}

    def tokens_of(text):
        """@returns `text` の字句の並び
        @throws UnreadableSource 字句に分けられなければ
        """
        tokens = []
        position = 0
        while position < len(text):
            token, position = token_at(text, position)
            if token is not None:
                tokens.append(token)
        return tokens

    def token_at(text, position):
        """@param position 読み始める位置
        @returns (その位置の字句。空白・コメントなら None, 次に読む位置)
        """
        whitespace = WHITESPACE.match(text, position)
        if whitespace:
            return None, whitespace.end()
        if text.startswith("//", position):
            line_end = text.find("\n", position)
            return None, len(text) if line_end < 0 else line_end
        if text.startswith("/*", position):
            return None, block_comment_end(text, position)
        if text[position] == '"':
            return string_token(text, position, position + 1)
        if text[position] == "'":
            return quote_token(text, position)
        if IDENTIFIER.match(text, position):
            return word_token(text, position)
        return punctuation_token(text, position)

    def block_comment_end(text, position):
        """@param position `/*` の位置
        @returns 入れ子の `/* */` を数えて閉じた後ろの位置
        @throws UnreadableSource 閉じなければ
        """
        depth = 0
        while position < len(text):
            pair = text[position:position + 2]
            depth += {"/*": 1, "*/": -1}.get(pair, 0)
            position += 2 if pair in ("/*", "*/") else 1
            if depth == 0:
                return position
        raise UnreadableSource("閉じないコメント")

    def string_token(text, start, quote_end):
        """@param start 字句の始まり(前置きの `b` / `c` を含む)
        @param quote_end 開きの `"` の後ろの位置
        @returns (文字列の字句, 閉じの `"` の後ろの位置)
        @throws UnreadableSource 閉じなければ
        """
        rest = STRING_REST.match(text, quote_end)
        if rest is None:
            raise UnreadableSource("閉じない文字列")
        return Token("STR", "S", start, rest.end()), rest.end()

    def raw_string_token(text, start, head):
        """@param start 字句の始まり(`r` / `br` / `cr`)
        @param head 前置きの後ろの `#…"` に当てた一致
        @returns (raw 文字列の字句, 閉じの後ろの位置)
        @throws UnreadableSource 閉じなければ
        """
        closing = '"' + head.group(1)
        closing_start = text.find(closing, head.end())
        if closing_start < 0:
            raise UnreadableSource("閉じない raw 文字列")
        end = closing_start + len(closing)
        return Token("STR", "S", start, end), end

    def quote_token(text, position):
        """@param position `'` の位置
        @returns (文字かライフタイムの字句, その後ろの位置)
        @throws UnreadableSource 文字にもライフタイムにも読めなければ
        """
        following = text[position + 1:position + 2]
        if following == "\\":
            return escaped_char_token(text, position)
        starts_word = bool(following) and IDENTIFIER.match(following) is not None
        if starts_word:
            return quoted_word_token(text, position)
        if text[position + 2:position + 3] == "'":
            return Token("CHAR", "S", position, position + 3), position + 3
        raise UnreadableSource("読めない '")

    def escaped_char_token(text, position):
        """@param position `'\\` で始まる文字の `'` の位置
        @returns (文字の字句, 閉じの `'` の後ろの位置)
        @throws UnreadableSource 同じ行に閉じの `'` が無ければ
        """
        line_end = text.find("\n", position)
        closing = text.find("'", position + 3, len(text) if line_end < 0 else line_end)
        if closing < 0:
            raise UnreadableSource("読めない '")
        return Token("CHAR", "S", position, closing + 1), closing + 1

    def quoted_word_token(text, position):
        """@param position 後ろに識別子の字が続く `'` の位置
        @returns (文字かライフタイムの字句, その後ろの位置)
        """
        word_end = IDENTIFIER.match(text, position + 1).end()
        if text[word_end:word_end + 1] == "'":
            return Token("CHAR", "S", position, word_end + 1), word_end + 1
        raw_end = raw_identifier_end(text, position + 1, word_end)
        end = word_end if raw_end is None else raw_end
        return Token(text[position + 1:end], "L", position, end), end

    def raw_identifier_end(text, start, word_end):
        """@param start 語の始まり
        @param word_end 語の後ろの位置
        @returns 語が生の識別子 `r#<語>` の `r` なら、`<語>` の後ろの位置。そうでなければ None
        """
        opens_raw_identifier = text[start:word_end] == "r" and text[word_end:word_end + 1] == "#"
        if not opens_raw_identifier:
            return None
        name = IDENTIFIER.match(text, word_end + 1)
        return None if name is None else name.end()

    def word_token(text, position):
        """@param position 識別子の字の位置
        @returns (語・数・前置きの付いた文字列か文字の字句, その後ろの位置)
        """
        word_end = IDENTIFIER.match(text, position).end()
        word = text[position:word_end]
        if word[0].isdigit():
            return Token(word, "N", position, word_end), word_end
        raw_string_head = RAW_STRING_HEAD.match(text, word_end) if word in RAW_STRING_PREFIXES else None
        if raw_string_head:
            return raw_string_token(text, position, raw_string_head)
        opens_prefixed_string = word in STRING_PREFIXES and text[word_end:word_end + 1] == '"'
        if opens_prefixed_string:
            return string_token(text, position, word_end + 1)
        opens_byte_char = word == "b" and text[word_end:word_end + 1] == "'"
        if opens_byte_char:
            return quote_token(text, word_end)
        raw_end = raw_identifier_end(text, position, word_end)
        if raw_end is None:
            return Token(word, "I", position, word_end), word_end
        name = text[word_end + 1:raw_end]
        return Token(f"r#{name}" if name in KEYWORDS else name, "I", position, raw_end), raw_end

    def punctuation_token(text, position):
        """@returns (記号の字句, その後ろの位置)。`JOINED_PUNCTUATION` は 2 字で 1 字句"""
        pair = text[position:position + 2]
        width = 2 if pair in JOINED_PUNCTUATION else 1
        return Token(text[position:position + width], "P", position, position + width), position + width

    def closers_of(tokens):
        """@returns 開き括弧の位置から対の閉じ括弧の位置への対応(括弧の種類の食い違いは、一番内側の開き括弧を閉じたと読む)
        @throws UnreadableSource 対にならない括弧があれば
        """
        opened = []
        closers = {}
        for index, token in enumerate(tokens):
            if is_punctuation(token, OPENERS):
                opened.append(index)
            if not is_punctuation(token, CLOSERS):
                continue
            if not opened:
                raise UnreadableSource("余分な閉じ括弧")
            closers[opened.pop()] = index
        if opened:
            raise UnreadableSource("閉じない括弧")
        return closers

    def is_punctuation(token, texts):
        """@returns `token` が記号で、綴りが `texts` にあるか"""
        return token.kind == "P" and token.text in texts

    def is_word(token, word):
        """@returns `token` がキーワードか識別子の `word` か(生の識別子 `r#<word>` は違う)"""
        return token.kind == "I" and token.text == word

    def bodies_of(source):
        """@returns ガードでなく本体を持つ `if` の位置から、本体の `{` の位置への対応"""
        ifs = [index for index, token in enumerate(source.tokens) if is_word(token, "if")]
        bodies = {index: body_of(source, index) for index in ifs}
        return {index: body for index, body in bodies.items() if body is not None}

    def body_of(source, if_index):
        """@returns `if` の本体の `{` の位置。match のガードの if か、本体の前に括弧の閉じ・`;` が来たら None"""
        tokens = source.tokens
        index = if_index + 1
        while index < len(tokens):
            token = tokens[index]
            if is_word(token, "let"):
                index = pattern_end(source, index)
                continue
            if is_punctuation(token, ("{",)):
                return index
            has_no_body = is_guard_arrow(source, index) or is_punctuation(token, CONDITION_STOPS)
            if has_no_body:
                return None
            index = source.closers[index] + 1 if is_punctuation(token, ("(", "[")) else index + 1
        return None

    def pattern_end(source, let_index):
        """@returns `let` のパターンの後ろ(括弧の深さ 0 の `=` の後ろ)の位置。`=` の前に括弧の閉じ・`;` が来たらその位置"""
        tokens = source.tokens
        index = let_index + 1
        while index < len(tokens):
            token = tokens[index]
            if is_punctuation(token, ("=",)):
                return index + 1
            if is_punctuation(token, CONDITION_STOPS):
                return index
            index = source.closers[index] + 1 if is_punctuation(token, OPENERS) else index + 1
        return index

    def is_guard_arrow(source, index):
        """@returns `index` の字句が `=` で、隙間なく `>` が続くか(match の腕の `=>`)"""
        tokens = source.tokens
        if index + 1 >= len(tokens):
            return False
        arrow = is_punctuation(tokens[index], ("=",)) and is_punctuation(tokens[index + 1], (">",))
        return arrow and tokens[index + 1].start == tokens[index].end

    def is_unary(source, index):
        """@returns `index` の字句が単項の位置にあるか(直前がライフタイムか `SYMBOLS_BEFORE_UNARY` の記号か `KEYWORDS_BEFORE_UNARY` の語か、先頭)"""
        if index == 0:
            return True
        previous = source.tokens[index - 1]
        if previous.kind == "L":
            return True
        if previous.kind == "I":
            return previous.text in KEYWORDS_BEFORE_UNARY
        return is_punctuation(previous, SYMBOLS_BEFORE_UNARY)

    def condition_text(source, if_index):
        """@returns `if` の条件を、最初の字句の先頭から最後の字句の終わりまでソースから切り出し、空白の並びを 1 つの空白に詰めたもの"""
        tokens = source.tokens
        body = source.bodies[if_index]
        if body == if_index + 1:
            return ""
        return WHITESPACE.sub(" ", source.text[tokens[if_index + 1].start:tokens[body - 1].end])

    def combined_condition_violations(source):
        """@returns 条件に二項の `&&` / `||` を置いた `if` の違反(let chain を除く)"""
        found = []
        for if_index in source.bodies:
            positions = list(outside_closures(source, if_index + 1, source.bodies[if_index]))
            binds_pattern = any(is_word(source.tokens[index], "let") for index in positions)
            combined = any(is_binary_logical(source, index) for index in positions)

            needs_named_condition = combined and not binds_pattern
            if needs_named_condition:
                message = f"if {condition_text(source, if_index)} — 条件を名前の付いた変数へ入れる"
                found.append((source.tokens[if_index + 1].start, "combined-if-condition", message))
        return found

    def is_binary_logical(source, index):
        """@returns `index` の字句が二項の `&&` / `||` か"""
        return is_punctuation(source.tokens[index], ("&&", "||")) and not is_unary(source, index)

    def outside_closures(source, start, end):
        """@param start 見る範囲の始まり
        @param end 見る範囲の終わり(含めない)
        @returns 範囲の字句の位置のうち、クロージャの引数と本体の外のもの(クロージャの頭の `|` / `||` は含める)
        """
        index = start
        while index < end:
            yield index
            body_end = closure_end(source, index, end)
            index = index + 1 if body_end is None else body_end

    def closure_end(source, index, end):
        """@param end 見る範囲の終わり
        @returns `index` の字句がクロージャの頭(単項の位置の `|` / `||`)なら、本体の後ろの位置。そうでなければ None
        """
        token = source.tokens[index]
        is_head = is_punctuation(token, ("|", "||")) and is_unary(source, index)
        if not is_head:
            return None
        body = index + 1 if token.text == "||" else parameters_end(source, index, end)
        has_no_body_in_range = body is None or body >= end
        if has_no_body_in_range:
            return body
        if is_punctuation(source.tokens[body], ("{",)):
            return source.closers[body] + 1
        return expression_end(source, body, end)

    def parameters_end(source, head, end):
        """@param head クロージャの頭の `|` の位置
        @param end 見る範囲の終わり
        @returns 引数の並びを閉じる `|` の後ろの位置。範囲の中に無ければ None
        """
        index = head + 1
        while index < end:
            token = source.tokens[index]
            if is_punctuation(token, ("|",)):
                return index + 1
            index = source.closers[index] + 1 if is_punctuation(token, OPENERS) else index + 1
        return None

    def expression_end(source, start, end):
        """@param start 式の始まり
        @param end 見る範囲の終わり
        @returns 式の後ろ(括弧の深さ 0 の `,` `;` か閉じ括弧の位置。無ければ `end`)
        """
        index = start
        while index < end:
            token = source.tokens[index]
            if is_punctuation(token, EXPRESSION_STOPS):
                return index
            index = source.closers[index] + 1 if is_punctuation(token, OPENERS) else index + 1
        return end

    def else_target(source, if_index):
        """@returns `if` の本体の後ろの `else` に続く `if`(本体を持つもの)か `{` の位置。`else` が無ければ None"""
        tokens = source.tokens
        body_end = source.closers[source.bodies[if_index]]
        has_else = body_end + 2 < len(tokens) and is_word(tokens[body_end + 1], "else")
        if not has_else:
            return None
        target = body_end + 2
        is_target = target in source.bodies or is_punctuation(tokens[target], ("{",))
        return target if is_target else None

    def chain_ends_of(source):
        """@returns 本体を持つ `if` の位置から、その if から続く連鎖の最後のブロックの閉じの位置への対応"""
        ends = {}
        for if_index in sorted(source.bodies, reverse=True):
            ends[if_index] = chain_end_of(source, if_index, ends)
        return ends

    def chain_end_of(source, if_index, ends):
        """@param ends 後ろの `if` の連鎖の終わり(`chain_ends_of` が作りかけの対応)
        @returns `if_index` から続く連鎖の最後のブロックの閉じの位置
        """
        target = else_target(source, if_index)
        if target is None:
            return source.closers[source.bodies[if_index]]
        if target in source.bodies:
            return ends[target]
        return source.closers[target]

    def continuation_of(source, if_index, ends):
        """@param ends `chain_ends_of` の対応
        @returns `if` の連鎖の続きの `if`(`else if` か、`else { … }` を連鎖 1 本だけで満たした `if`)の位置。無ければ None
        """
        target = else_target(source, if_index)
        lacks_else_block = target is None or target in source.bodies
        if lacks_else_block:
            return target
        inner = target + 1
        fills_block = inner in source.bodies and ends[inner] + 1 == source.closers[target]
        return inner if fills_block else None

    def chain_heads_of(source, ends):
        """@returns 本体を持つ `if` の位置から、その if が属する連鎖の先頭の `if` の位置への対応"""
        heads = {}
        for if_index in sorted(source.bodies):
            if if_index in heads:
                continue
            member = if_index
            while member is not None:
                heads[member] = if_index
                member = continuation_of(source, member, ends)
        return heads

    def chain_violations(source, ends, heads):
        """@param ends `chain_ends_of` の対応
        @param heads `chain_heads_of` の対応
        @returns 連鎖 1 本につき 1 件の、先頭の `if` の違反
        """
        chained = [head for head in source.bodies if heads[head] == head and continuation_of(source, head, ends) is not None]
        return [chain_violation(source, head) for head in chained]

    def chain_violation(source, head):
        """@returns 先頭の `if` が `head` の連鎖の違反"""
        message = f"if {condition_text(source, head)} … else if — else if を連ねない"
        return source.tokens[head].start, "else-if-chain", message

    def branch_blocks_of(source, if_index):
        """@returns `if` から続く連鎖の枝のブロックの(開きの位置, 閉じの位置)の並び"""
        blocks = []
        member = if_index
        while member is not None:
            body = source.bodies[member]
            blocks.append((body, source.closers[body]))
            target = else_target(source, member)
            member = target if target in source.bodies else None
            ends_with_else_block = target is not None and member is None
            if ends_with_else_block:
                blocks.append((target, source.closers[target]))
        return blocks

    def value_ifs_of(source, ends):
        """@param ends `chain_ends_of` の対応
        @returns 値として使う if の位置の集合(上の「数え方」の (a) から始め、(b) を 1 回の走査で足す)
        """
        tokens = source.tokens
        with_else = [index for index in source.bodies if else_target(source, index) is not None]
        follows_else = {index for index in with_else if index > 0 and is_word(tokens[index - 1], "else")}
        at_statement = {index for index in with_else if index > 0 and is_punctuation(tokens[index - 1], SEPARATORS)}
        value_ifs = {index for index in with_else if index not in follows_else and index not in at_statement}

        statement_if_ending_at = {ends[index]: index for index in at_statement}
        pending = list(value_ifs)
        while pending:
            for opener, closer in branch_blocks_of(source, pending.pop()):
                tail = statement_if_ending_at.get(closer - 1)
                is_new_tail = tail is not None and tail > opener and tail not in value_ifs
                if is_new_tail:
                    value_ifs.add(tail)
                    pending.append(tail)
        return value_ifs

    def nested_value_if_violations(source, ends, heads):
        """@param ends `chain_ends_of` の対応
        @param heads `chain_heads_of` の対応
        @returns 別の連鎖の値として使う if の範囲の中にある、値として使う if の違反
        """
        enclosing = []
        found = []
        for value_if in sorted(value_ifs_of(source, ends)):
            while enclosing and enclosing[-1]["end"] < value_if:
                enclosing.pop()

            head = heads[value_if]
            other_chain_encloses = bool(enclosing) and (enclosing[-1]["mixed"] or enclosing[0]["head"] != head)
            if other_chain_encloses:
                message = f"if {condition_text(source, value_if)} … else — 値として使う if の中に値として使う if を置かない"
                found.append((source.tokens[value_if].start, "combined-ternary", message))
            enclosing.append({"end": ends[value_if], "head": head, "mixed": other_chain_encloses})
        return found

    return code_style_report(hook_input, ".rs", violations_in)


if __name__ == "__main__":
    report, code = rust_code_style_violations(json.load(sys.stdin.buffer))
    sys.stdout.buffer.write(report.encode("utf-8"))
    sys.exit(code)

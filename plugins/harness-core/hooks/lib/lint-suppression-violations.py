"""`block-lint-suppression.sh` の検出器。

標準入力の PreToolUse の入力(Edit / Write / MultiEdit)から書き換え後の内容を組み、その編集で増えた lint の抑制を 1 件 1 行で
標準出力へ書く。書き換え前後の内容を組み、増えた抑制を報告の行にするのは code-style-report.py(`block-code-style-violation.sh` の
検出器と共有する)。報告のタグは `[lint-suppression]`、報告の本文は抑制を拾った行の中身(前後の空白を落とす)。

| 拡張子 | 抑制とみなす綴り | 規範 |
| --- | --- | --- |
| `.ts` `.tsx` `.mts` `.cts` `.jsx` | `biome-ignore`(`-all` / `-start` を含み、範囲の終わりの `biome-ignore-end` は除く)・`eslint-disable`・`oxlint-disable`(`-line` / `-next-line` を含む)。行のどこに出ても拾う | rules/typescript.md「書き方」・rules/react.md「effect」 |
| `.rs` | 語 `allow` / `expect` / `warn` の後に、rustc の空白(下の `WHITESPACE`)を挟んでよいとして `(`・`//`・`/*`・行末のどれかが続くもの。語の直前が `.` / `:` / ASCII の識別子の文字なら拾わない。外側の `#[..]`・内側の `#![..]`・`cfg_attr` の中・生の識別子 `r#allow` を区別しない | rules/rust.md「禁止事項」 |

終了コード: 0 = 増えた抑制が無い・対象外の拡張子・置き換え元が見つからない / 1 = 抑制を報告した。それ以外(捕まえていない例外)は
フックが「走り切れなかった」として止める。行は `"\n"` だけで割る(`str.splitlines()` は U+0085 でも割り、層 2 と行番号がずれる)。
入力の JSON と報告は、ロケールで標準入出力が UTF-8 でなくても(LC_ALL=C で UTF-8 モードが無い等)UTF-8 で読み書きする。

突き合わせの `key`(書き換え前に同じ `key` の抑制が残っていない分を増えたとみなす)は、照合 1 件ごとに抑制そのものの綴り。
行全体にしないのは、抑制と同じ行のコードだけを書き換える編集を通すため。1 行に抑制が 2 つあれば 2 件と数える。
- TS / JSX: 照合した位置から、同じ行の最初の `*/` の手前まで(無ければ行末まで)。規則の一覧と `--` 以降の理由を含む
- Rust: 語の直前に `#[` / `#![`(間に rustc の空白を挟んでよい)があればそこから、無ければ語から。語の後ろに `(` が続けば対応する
  `)` まで(属性の始まりから取ったときは続く `]` まで)、`(` が続かないか同じ行で閉じなければ行末まで。属性の始まりから取ったのに
  対応する `)` の後に `]` が続かない(文字列の中の `)` を対応する `)` と読んだ)ときも行末まで

漏れの倒れる向き
- 綴りの一覧(TS / JSX の語・Rust の `allow` / `expect` / `warn`): 漏れると取りこぼす
- Rust の語の直前で除く字(`.` / `:` / 識別子の字): 漏れると止めすぎる
- `key` の切り出し: 狭めると(規則の一覧や `#[` を落とす)変えた抑制を既存と読んで取りこぼし、広げると(行全体を取る)同じ行のコードの
  書き換えを止めすぎる。取り出せない形(同じ行で閉じない括弧・属性の `)` の後に `]` が続かない形)は行末まで取り、止めすぎの側に倒す

見ない形(取りこぼす)
- 対象外の拡張子(`.js` `.mjs` `.cjs`・Python・シェルなど)と、上の一覧に無い綴り(インラインの設定 `/* eslint x: "off" */`・
  `@ts-ignore` / `@ts-expect-error` / `@ts-nocheck`・`tslint:disable`・`deno-lint-ignore`)、属性の名前をマクロの変数で渡す形
  (`#[$l(dead_code)]`)、設定ファイルで lint を切る形(`Cargo.toml` の `[lints]` など)
- 既存の抑制を消して、同じ綴りの抑制を別のコードへ足す編集(同じ `key` の数が変わらない)
- 複数行に割った属性の 2 行目以降の lint を書き換える編集(2 行目以降は拾う行に入らず、1 行目の `key`(`#[allow(`)も変わらない)
- 文字列の中に `)]` を持つ属性の、その文字列より後ろを書き換える編集(`#[allow(dead_code, reason = "a)]b")]` に `, unused` を足す形。
  文字列の中の `)]` を属性の終わりと読み、`key` は `#[allow(dead_code, reason = "a)]` のまま変わらない)
- `#[cfg_attr(<条件>, allow(x))]` の条件を書き換える編集(`key` は `allow(x)` のまま)。条件ごと外して `#[allow(x)]` にすると
  `key` が変わるので止める
- TS / JSX の複数行に割ったブロックコメント(`/* eslint-disable` の次の行に `no-console` を書く形)の 2 行目以降に規則を足す編集
  (2 行目以降は拾う行に入らず、1 行目の `key` も変わらない)
- 範囲の終わりの印(`eslint-enable` / `oxlint-enable` / `biome-ignore-end`)を消す・動かして範囲を広げる編集(終わりの印は数えない)

止めすぎる形
- 文字列・コメント・doc の中の綴りも拾う(Rust は層 2 と同じく `allow` などの名前の関数の定義と修飾しない呼び出しも拾う)
- 既存の抑制の理由(`--` 以降)だけを書き換える編集も、`key` が変わるので止める

TS / JSX の綴りは design-composer(4e4680a)の `.claude/hooks/lib/lint-suppressions.py` の `SUPPRESSION` の写しで、
`biome-ignore-end` を除いた点だけが違う(許可する例外と `@lint-suppress-ok` は持ってこない)。
`library/typescript/githooks/added-lint-suppressions.sh`(層 2)は同じ綴りと `key`(前後から落とす字も `str.strip()` と同じ)を
awk で持ち、片方を直したら両方を直す。lint-suppression-cases.sh の照合が見るのは、サンプルの行で拾う行の集合と、列挙した
書き換え前→後の組で報告する行の集合だけで、組に無い書き換えの `key` の一致は見ない。Rust の式は
`library/rust/githooks/lint-level-attributes.sh`(層 2)の `lint_level_pattern` の写しで、拾う行を層 2 とずらさない。
層 2 とこの式は、片方を直したら両方を直す。一致は lint-suppression-cases.sh の照合の行が見る。
"""
import importlib.util
import json
import os
import re
import sys

sys.dont_write_bytecode = True
_spec = importlib.util.spec_from_file_location(
    "code_style_report", os.path.join(os.path.dirname(os.path.abspath(__file__)), "code-style-report.py")
)
_report_module = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_report_module)
code_style_report = _report_module.code_style_report

RULE = "lint-suppression"
SCRIPT_EXTENSIONS = frozenset({".ts", ".tsx", ".mts", ".cts", ".jsx"})
RUST_EXTENSIONS = frozenset({".rs"})
WHITESPACE = "[ \t\n\v\f\r\u0085\u200e\u200f\u2028\u2029]"
WHITESPACE_RUN = re.compile(f"{WHITESPACE}*")
SCRIPT_SUPPRESSION = re.compile(r"biome-ignore(?!-end)|(?:es|ox)lint-disable")
RUST_SUPPRESSION = re.compile(rf"(?<![.:A-Za-z0-9_])(?:allow|expect|warn)(?={WHITESPACE}*(?:\(|/[*/]|$))")
ATTRIBUTE_OPEN = re.compile(rf"#!?\[{WHITESPACE}*$")


def lint_suppression_violations(hook_input):
    """1 ファイルの書き換えで増えた lint の抑制を、報告の本文と終了コードにして返す。

    @param hook_input PreToolUse の入力
    @returns (報告の本文, 終了コード)。増えた抑制が無い・対象外の拡張子・置き換え元が見つからなければ ("", 0)、それ以外は 1
    """
    tool_input = hook_input.get("tool_input") or {}
    extension = os.path.splitext(str(tool_input.get("file_path", "")))[1]

    def violations_with(pattern, key_of):
        """@returns ファイルの内容を受け取り、`pattern` の照合 1 件ごとに違反を返す関数。`key` は `key_of(行, 照合)`"""

        def violations_in(text):
            return [
                {"rule": RULE, "line": number, "message": line.strip(), "key": key_of(line, found)}
                for number, line in enumerate(text.split("\n"), 1)
                for found in pattern.finditer(line)
            ]

        return violations_in

    def script_key(line, found):
        """@returns 照合した位置から、同じ行の最初の `*/` の手前(無ければ行末)までの綴り"""
        rest = line[found.start():]
        comment_end = rest.find("*/")
        return (rest if comment_end < 0 else rest[:comment_end]).strip()

    def rust_key(line, found):
        """@returns 属性の始まり(無ければ語)から、語に続く `(` に対応する `)`(属性なら続く `]`)まで。閉じない・属性なのに
        `)` の後に `]` が続かなければ行末まで"""
        attribute_open = ATTRIBUTE_OPEN.search(line, 0, found.start())
        start = found.start() if attribute_open is None else attribute_open.start()
        paren = WHITESPACE_RUN.match(line, found.end()).end()
        if line[paren:paren + 1] != "(":
            return line[start:].strip()

        end = closing_paren_end(line, paren)
        if end is None:
            return line[start:].strip()

        if attribute_open is None:
            return line[start:end].strip()

        bracket_end = attribute_end(line, end)
        if bracket_end is None:
            return line[start:].strip()
        return line[start:bracket_end].strip()

    def closing_paren_end(line, open_index):
        """@returns `open_index` の `(` に対応する `)` の直後の位置。同じ行で閉じなければ None"""
        depth = 0
        for index in range(open_index, len(line)):
            depth += {"(": 1, ")": -1}.get(line[index], 0)
            if depth == 0:
                return index + 1
        return None

    def attribute_end(line, paren_end):
        """@returns `paren_end` の後に(rustc の空白を挟んで)`]` が続けばその直後の位置、続かなければ None"""
        bracket = WHITESPACE_RUN.match(line, paren_end).end()
        return bracket + 1 if line[bracket:bracket + 1] == "]" else None

    if extension in SCRIPT_EXTENSIONS:
        return code_style_report(hook_input, extension, violations_with(SCRIPT_SUPPRESSION, script_key))
    if extension in RUST_EXTENSIONS:
        return code_style_report(hook_input, extension, violations_with(RUST_SUPPRESSION, rust_key))
    return ("", 0)


if __name__ == "__main__":
    report, code = lint_suppression_violations(json.load(sys.stdin.buffer))
    sys.stdout.buffer.write(report.encode("utf-8"))
    sys.exit(code)

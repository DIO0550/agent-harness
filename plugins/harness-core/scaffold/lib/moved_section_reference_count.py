"""規約の節への名指しのうち、名指した規約にその見出しが無く、別の規約にある件数を数える。"""

import os
import re
import sys

# 隣の `documents_under.py` を読み込んでも `__pycache__` を作業ツリーに作らない。
sys.dont_write_bytecode = True
from documents_under import documents_under

REFERENCE = re.compile(r"rules/([A-Za-z0-9_/-]+\.md)`?(?:[ \t]*の[ \t]*)?((?:「[^」]+」)+)")
SECTION_NAME = re.compile(r"「([^」]+)」")
HEADING = re.compile(r"#{2,3} (.+)")
# 名指しが行をまたぐ形。drift-cases.sh の `named_frame_headings` と同じ繋ぎ方。
LINE_BREAK = re.compile(r"\n[ \t]*(#[ \t]*)?")


def normalized(text: str) -> str:
    """『』を「」に揃えた文字列を返す。

    @param text 見出し、または名指した節の名前
    """
    return text.replace("『", "「").replace("』", "」")


def headings_by_rule(rules_dir: str) -> dict[str, set[str]]:
    """rules のディレクトリの下（観点フォルダの中を含む）の各規約が持つ `##` と `###` の見出しを、規約の
    rules のディレクトリからの相対パスごとに返す。

    @param rules_dir 見出しを引く規約のディレクトリ
    """
    headings = {}
    for directory, _, files in sorted(os.walk(rules_dir)):
        for name in sorted(files):
            if not name.endswith(".md"):
                continue

            path = os.path.join(directory, name)
            lines = open(path, encoding="utf-8").read().split("\n")
            rule = os.path.relpath(path, rules_dir).replace(os.sep, "/")
            headings[rule] = {normalized(match.group(1).strip()) for match in map(HEADING.fullmatch, lines) if match}

    return headings


def moved_section_reference_count(rules_dir: str, scan_root: str) -> int:
    """走査の根の下の文書が `rules/<パス>.md` の後ろに「…」で名指した節のうち、名指した規約に見出しが無く、
    rules のディレクトリの別の規約にある件数を返す。

    @param rules_dir 見出しを引く規約のディレクトリ
    @param scan_root 名指しを探す文書の根
    @returns 移った先を指していない名指しの件数
    """
    headings = headings_by_rule(rules_dir)

    count = 0
    for _, text in documents_under(scan_root):
        for reference in REFERENCE.finditer(LINE_BREAK.sub("", text)):
            named_rule = reference.group(1)
            for section in map(normalized, SECTION_NAME.findall(reference.group(2))):
                in_named_rule = section in headings.get(named_rule, set())
                in_other_rule = any(section in found for rule, found in headings.items() if rule != named_rule)
                count += int(in_other_rule and not in_named_rule)

    return count


if __name__ == "__main__":
    print(moved_section_reference_count(sys.argv[1], sys.argv[2]))

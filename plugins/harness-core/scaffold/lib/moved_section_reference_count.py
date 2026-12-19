"""規約の節への名指しのうち、名指した規約にその見出しが無く、別の規約にある件数を数える。"""

import os
import re
import sys

# `harness/records/pr-*.md` は過去の回の記録で、その時点の節の名前を書き残すものなので書き換えない。
RECORD_NAME = re.compile(r"pr-.*\.md")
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


def is_excluded(directory: str, name: str, scan_root: str) -> bool:
    """symlink と `harness/records/pr-*.md` なら真を返す。

    @param directory ファイルのあるディレクトリ
    @param name ファイル名
    @param scan_root 走査の根
    """
    path = os.path.join(directory, name)
    is_record = os.path.relpath(directory, scan_root) == os.path.join("harness", "records") and RECORD_NAME.fullmatch(name)

    return os.path.islink(path) or bool(is_record)


def documents_under(scan_root: str) -> list[str]:
    """走査の根の下で UTF-8 として読める文書の中身を、行をまたぐ名指しを繋いだ形で返す。`.git` と symlink と
    `harness/records/pr-*.md` は除く。

    @param scan_root 名指しを探す文書の根
    """
    texts = []
    for directory, subdirectories, files in os.walk(scan_root):
        subdirectories[:] = [name for name in subdirectories if name != ".git"]
        for name in files:
            if is_excluded(directory, name, scan_root):
                continue
            try:
                texts.append(LINE_BREAK.sub("", open(os.path.join(directory, name), encoding="utf-8").read()))
            except UnicodeDecodeError:
                continue

    return texts


def moved_section_reference_count(rules_dir: str, scan_root: str) -> int:
    """走査の根の下の文書が `rules/<パス>.md` の後ろに「…」で名指した節のうち、名指した規約に見出しが無く、
    rules のディレクトリの別の規約にある件数を返す。

    @param rules_dir 見出しを引く規約のディレクトリ
    @param scan_root 名指しを探す文書の根
    @returns 移った先を指していない名指しの件数
    """
    headings = headings_by_rule(rules_dir)

    count = 0
    for text in documents_under(scan_root):
        for reference in REFERENCE.finditer(text):
            named_rule = reference.group(1)
            for section in map(normalized, SECTION_NAME.findall(reference.group(2))):
                in_named_rule = section in headings.get(named_rule, set())
                in_other_rule = any(section in found for rule, found in headings.items() if rule != named_rule)
                count += int(in_other_rule and not in_named_rule)

    return count


if __name__ == "__main__":
    print(moved_section_reference_count(sys.argv[1], sys.argv[2]))

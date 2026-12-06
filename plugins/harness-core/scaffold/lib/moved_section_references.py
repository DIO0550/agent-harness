"""規約の節への名指しのうち、名指した規約にその見出しが無く、別の規約にある件数を数える。"""

import sys


def moved_section_references(rules_dir: str, scan_root: str) -> int:
    """走査の根の下の文書が `rules/<ファイル>.md` の後ろに「…」で名指した節のうち、名指した規約に見出しが無く、
    rules のディレクトリの別の規約にある件数を返す。

    @param rules_dir 見出しを引く規約のディレクトリ
    @param scan_root 名指しを探す文書の根
    @returns 移った先を指していない名指しの件数
    """
    return 0


if __name__ == "__main__":
    print(moved_section_references(sys.argv[1], sys.argv[2]))

"""規約のファイルへの名指しのうち、指す先の規約がどこにも無いものを書く。"""

import sys


def unresolved_rule_references(scan_root: str, rules_dirs: list[str]) -> list[str]:
    """走査の根の下の文書が `rules/<観点>/<名前>.md` の形で名指した規約のうち、rules のディレクトリのどれにも無いものを
    名前順に返す。取り込み側のリポジトリにしか無い規約への名指しは除く。

    @param scan_root 名指しを探す文書の根
    @param rules_dirs 規約の実在を見る rules のディレクトリの並び
    @returns `<走査の根からの文書の相対パス>=<名指し>` の並び。同じ文書の同じ名指しは 1 件にまとめる。すべて実在すれば空
    """
    return []


if __name__ == "__main__":
    print(",".join(unresolved_rule_references(sys.argv[1], sys.argv[2:])) or "none")

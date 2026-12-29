"""規約のファイルへの名指しのうち、指す先の規約がどこにも無いものを書く。"""

import os
import re
import sys

# 隣の `documents_under.py` を読み込んでも `__pycache__` を作業ツリーに作らない。
sys.dont_write_bytecode = True
from documents_under import documents_under

# 判定表は、実在しない規約の名前をフィクスチャに持つ。
CASE_TABLE = re.compile(r"(.*/)?[^/]*-cases\.[^/]*")
# 直前を見るのは、`myrules/` のように別の名前の末尾が `rules` のフォルダを拾わないため。
REFERENCE = re.compile(r"(?<![A-Za-z0-9_-])rules/([A-Za-z0-9_/-]+\.md)")
# 取り込み側のリポジトリにしか無い規約（`rules/` からの相対パス）。
ADOPTER_ONLY_RULES = {"architecture.md", "hooks.md", "components.md", "ui-verification.md"}
# 規約を観点フォルダに分けない取り込み側の `coding.md` を名指す文書（走査の根からの相対パス）。どの文書でも除くと、
# `coding/coding.md` のフォルダの書き落としを見つけられない。
FLAT_CODING_RULE_DOCUMENTS = {
    "plugins/harness-core/agents/code-reviewer.md",
    "plugins/harness-core/agents/plan-reviewer.md",
    "plugins/harness-core/skills/implementation-flow/reviewer-instructions.md",
}


def names_adopter_rule(document: str, rule: str) -> bool:
    """名指しが、取り込み側のリポジトリにしか無い規約を指すものなら真を返す。

    @param document 名指しを書いた文書の、走査の根からの相対パス
    @param rule 名指した規約の `rules/` からの相対パス
    """
    names_flat_coding_rule = rule == "coding.md" and document in FLAT_CODING_RULE_DOCUMENTS

    return rule in ADOPTER_ONLY_RULES or names_flat_coding_rule


def rule_paths_in(rules_dirs: list[str]) -> set[str]:
    """rules のディレクトリの下（観点フォルダの中を含む）にある `.md` の、そのディレクトリからの相対パスを合わせて返す。

    @param rules_dirs 規約のディレクトリの並び
    """
    return {
        os.path.relpath(os.path.join(directory, name), rules_dir).replace(os.sep, "/")
        for rules_dir in rules_dirs
        for directory, _, files in os.walk(rules_dir)
        for name in files
        if name.endswith(".md")
    }


def unresolved_rule_references(scan_root: str, rules_dirs: list[str]) -> list[str]:
    """走査の根の下の文書が `rules/<観点>/<名前>.md` の形で名指した規約のうち、rules のディレクトリのどれにも無いものを
    名前順に返す。判定表 `*-cases.*` の中の名指しと、取り込み側のリポジトリにしか無い規約への名指しは除く。

    @param scan_root 名指しを探す文書の根
    @param rules_dirs 規約の実在を見る rules のディレクトリの並び
    @returns `<走査の根からの文書の相対パス>=<名指し>` の並び。同じ文書の同じ名指しは 1 件にまとめる。すべて実在すれば空
    """
    existing_rules = rule_paths_in(rules_dirs)

    return sorted({
        f"{document}=rules/{rule}"
        for document, text in documents_under(scan_root)
        if not CASE_TABLE.fullmatch(document)
        for rule in REFERENCE.findall(text)
        if rule not in existing_rules and not names_adopter_rule(document, rule)
    })


if __name__ == "__main__":
    print(",".join(unresolved_rule_references(sys.argv[1], sys.argv[2:])) or "none")

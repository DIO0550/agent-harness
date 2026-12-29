"""規約のディレクトリにある規約のファイルを集める。"""

import os


def rule_paths_under(rules_dir: str) -> list[str]:
    """rules のディレクトリの下（観点フォルダの中を含む）にある `.md` の、そのディレクトリからの相対パスを名前順に返す。

    @param rules_dir 規約のディレクトリ
    """
    return sorted(
        os.path.relpath(os.path.join(directory, name), rules_dir).replace(os.sep, "/")
        for directory, _, files in os.walk(rules_dir)
        for name in files
        if name.endswith(".md")
    )

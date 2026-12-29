"""規約への名指しを照合するスクリプトが走査する文書を集める。"""

import os
import re

# `harness/records/pr-*.md` は過去の回の記録で、その時点の規約と節の名前を書き残すものなので書き換えない。
RECORD_NAME = re.compile(r"pr-.*\.md")
# git worktree の置き場（走査の根からの相対パス）。別のブランチの文書の写しを持つ。
WORKTREES = os.path.join(".claude", "worktrees")


def is_unscanned_directory(directory: str, name: str, scan_root: str) -> bool:
    """`.git` と、走査の根の `.claude/worktrees` なら真を返す。

    @param directory フォルダのあるディレクトリ
    @param name フォルダ名
    @param scan_root 走査の根
    """
    return name == ".git" or os.path.relpath(os.path.join(directory, name), scan_root) == WORKTREES


def is_excluded(directory: str, name: str, scan_root: str) -> bool:
    """symlink と `harness/records/pr-*.md` なら真を返す。

    @param directory ファイルのあるディレクトリ
    @param name ファイル名
    @param scan_root 走査の根
    """
    path = os.path.join(directory, name)
    is_record = os.path.relpath(directory, scan_root) == os.path.join("harness", "records") and RECORD_NAME.fullmatch(name)

    return os.path.islink(path) or bool(is_record)


def documents_under(scan_root: str) -> list[tuple[str, str]]:
    """走査の根の下で UTF-8 として読める文書を返す。`.git`、走査の根の `.claude/worktrees`、symlink、
    `harness/records/pr-*.md` は除く。

    @param scan_root 名指しを探す文書の根
    @returns `(走査の根からの相対パス, 改行を残した中身)` の並び
    """
    documents = []
    for directory, subdirectories, files in os.walk(scan_root):
        subdirectories[:] = [name for name in subdirectories if not is_unscanned_directory(directory, name, scan_root)]
        for name in files:
            if is_excluded(directory, name, scan_root):
                continue
            path = os.path.join(directory, name)
            try:
                text = open(path, encoding="utf-8").read()
            except UnicodeDecodeError:
                continue
            documents.append((os.path.relpath(path, scan_root).replace(os.sep, "/"), text))

    return documents

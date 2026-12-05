"""規約が frontmatter の `paths:` で読み込みを絞っているかを判定する。"""

FrontmatterFence = "---"
PathsKey = "paths:"


def is_path_scoped(content: bytes) -> bool:
    """先頭行が `---` で、閉じる `---` より前の小文字の `paths:` が、同じ行に空でも `[]` でもない値か `-` で始まる続きの行を
    持つか（行末の CR は見ない）。対象リポジトリの harness/records/count.sh と同じ判定。

    @param content 規約のファイルの中身
    @returns 閉じた frontmatter の `paths:` が値を持てば True。frontmatter が無い・閉じていない・`paths:` が空なら False
    """
    lines = [line.rstrip("\r") for line in content.decode("utf-8", errors="replace").split("\n")]
    if not lines or lines[0] != FrontmatterFence:
        return False
    valued = False
    listing = False
    for line in lines[1:]:
        if line == FrontmatterFence:
            return valued
        if line.startswith(PathsKey):
            value = line[len(PathsKey) :].strip(" \t")
            valued = valued or value not in ("", "[]")
            listing = value == ""
            continue
        stripped = line.lstrip(" \t")
        is_list_item = stripped == "-" or stripped.startswith(("- ", "-\t"))
        if listing and is_list_item:
            valued = True
            continue
        if line[:1] not in ("", " ", "\t"):
            listing = False
    return False

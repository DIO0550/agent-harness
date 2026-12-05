"""規約が frontmatter の `paths:` で読み込みを絞っているかを判定する。"""

FrontmatterFence = "---"
PathsKey = "paths:"


def is_path_scoped(content: bytes) -> bool:
    """規約が frontmatter の `paths:` で読み込みを絞っているかを返す。規則は対象リポジトリの
    harness/records/count.sh の `loaded_lines` と同じで、frontmatter-cases.txt が両方を揃える。

    @param content 規約のファイルの中身
    @returns `paths:` で絞っていれば True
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
        continues_paths_list = listing and is_list_item
        if continues_paths_list:
            valued = True
            continue

        if line[:1] not in ("", " ", "\t"):
            listing = False
    return False

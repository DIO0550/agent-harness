"""対象リポジトリのスタック・パッケージマネージャ・検査コマンド・曖昧な点・GitHub のリポジトリを調べ、JSON 1 つを標準出力へ書く。

使い方: python3 detect.py <root>
"""

import json
import sys


def main(argv):
    """<root> を調べた結果を JSON で書き、終了コードを返す。"""
    if len(argv) != 2:
        print("usage: detect.py <root>", file=sys.stderr)
        return 2
    result = {
        "stacks": [],
        "package_manager": None,
        "check_commands": [],
        "ambiguous": [],
        "github": None,
    }
    print(json.dumps(result, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

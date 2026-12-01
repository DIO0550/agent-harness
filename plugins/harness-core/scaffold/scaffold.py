"""harness-init が対象リポジトリへ書き出すハーネスの骨組みを、計画・書き出し・差分・ライブラリの検査の 4 つで扱う。

使い方:
  python3 scaffold.py plan  <root> --detect <detect.json> --answers <answers.json> [--library <dir>]
  python3 scaffold.py apply <root> --detect <detect.json> --answers <answers.json> [--library <dir>]
  python3 scaffold.py diff  <root> --detect <detect.json> --answers <answers.json> [--library <dir>]
  python3 scaffold.py check-library [<dir>]
"""

import argparse
import json
import sys


def parse_args(argv):
    """サブコマンドと引数を読む。"""
    parser = argparse.ArgumentParser(prog="scaffold.py")
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ("plan", "apply", "diff"):
        command = commands.add_parser(name)
        command.add_argument("root")
        command.add_argument("--detect", required=True)
        command.add_argument("--answers", required=True)
        command.add_argument("--library")
    check = commands.add_parser("check-library")
    check.add_argument("library", nargs="?")
    return parser.parse_args(argv)


def main(argv):
    """サブコマンドを実行し、終了コードを返す。"""
    args = parse_args(argv)
    if args.command in ("plan", "apply"):
        print(json.dumps({"actions": []}, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

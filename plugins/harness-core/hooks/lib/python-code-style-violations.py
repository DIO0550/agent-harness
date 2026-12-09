"""骨組み: 何も出さず exit 0。"""


def python_code_style_violations(hook_input):
    return "", 0


if __name__ == "__main__":
    import json
    import sys

    report, code = python_code_style_violations(json.load(sys.stdin))
    sys.stdout.write(report)
    sys.exit(code)

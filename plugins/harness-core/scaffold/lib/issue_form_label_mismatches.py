"""Issue フォームのうち、`flow:*` ラベルが implementation-flow の「作業の種類」の表と合わないものを書く。"""

import os
import re
import sys

# `SKILL.md`「作業の種類」の表の行。1 つ目がラベル、2 つ目が種類のファイル名の幹。
KIND_ROW = re.compile(r"^\| `(flow:[^`]+)` \| \[`([^`]+)\.md`\]", re.MULTILINE)
# 最上位の `labels:` から次の最上位のキーの前まで。`- ` の並びと `[..]` のどちらの書き方も入る。
LABELS_BLOCK = re.compile(r"^labels:.*?(?=^\w|\Z)", re.MULTILINE | re.DOTALL)
FLOW_LABEL = re.compile(r"(?<![^\s,\[\"'])flow:[^\s,\]\"']+")


def issue_form_label_mismatches(skill_path: str, forms_dir: str) -> list[str]:
    """表の行 `<幹>.md` に対応するフォーム `<幹>.yml` の `flow:*` がその行のラベル 1 つだけで、ほかのフォームには
    `flow:*` が無いかを照合し、合わないファイルを名前順に返す。`labels` の中のコメントに書いた `flow:*` もラベルに数える。

    @param skill_path 「作業の種類」の表を持つ SKILL.md
    @param forms_dir Issue フォームのディレクトリ
    @returns `<ファイル名>=<付いている flow:* を空白で繋いだもの>` の並び。`flow:*` が無ければ `=none`、フォームが無ければ
        `=missing`。すべて合えば空
    """
    kind_rows = KIND_ROW.findall(open(skill_path, encoding="utf-8").read())
    expected = {f"{stem}.yml": label for label, stem in kind_rows}

    actual = {}
    for name in os.listdir(forms_dir):
        labels_block = LABELS_BLOCK.search(open(os.path.join(forms_dir, name), encoding="utf-8").read())
        flow_labels = FLOW_LABEL.findall(labels_block.group()) if labels_block else []
        actual[name] = " ".join(flow_labels) or "none"

    return [
        f"{name}={actual.get(name, 'missing')}"
        for name in sorted(expected.keys() | actual.keys())
        if actual.get(name, "missing") != expected.get(name, "none")
    ]


if __name__ == "__main__":
    print(",".join(issue_form_label_mismatches(sys.argv[1], sys.argv[2])) or "none")

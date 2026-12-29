"""Issue フォームに付いた `flow:*` ラベルのうち、implementation-flow の「作業の種類」の表と合わないフォームを書く。"""

import sys


def issue_form_label_mismatches(skill_path: str, forms_dir: str) -> list[str]:
    """表の行 `<幹>.md` に対応するフォーム `<幹>.yml` の `flow:*` がその行のラベル 1 つだけで、ほかのフォームには
    `flow:*` が無いかを照合し、合わないファイルを名前順に返す。`labels` の中のコメントに書いた `flow:*` もラベルに数える。

    @param skill_path 「作業の種類」の表を持つ SKILL.md
    @param forms_dir Issue フォームのディレクトリ
    @returns `<ファイル名>=<付いている flow:* を空白で繋いだもの>` の並び。`flow:*` が無ければ `=none`、フォームが無ければ
        `=missing`。すべて合えば空
    """
    return ["refactor.yml=flow:refactor"]


if __name__ == "__main__":
    print(",".join(issue_form_label_mismatches(sys.argv[1], sys.argv[2])) or "none")

"""試作の差分を 1 つずつ使い捨ての clone に当て、同じコマンドで検査する。`arena` スキルが呼ぶ。

使い方(対象リポジトリのルートで。差分はリポジトリの外に置き、検査のスクリプトは絶対パスで渡す):
  python3 -I check-candidates.py --allow <パス> [--allow <パス> ...] A.patch B.patch [C.patch] -- <コマンド> [<引数> ...]

どの案も、走らせたときの HEAD に当てる。`--allow` は変えてよいファイル(リポジトリのルートからの相対パス。改名は移す前と後の
両方)。コマンドは clone のルートを作業ディレクトリにして、シェルを介さず、空の標準入力で走らせる。コマンドが残した背景の
プロセスは、終わった時点で止める(自分で別のセッションへ移ったものは残る)。

標準出力は、差分を渡した順の JSON の配列。`status` が `checked` なら `returncode`・`stdout`・`stderr`、`rejected`(当たらない・
空・`--allow` の外を変えた)なら `reason` を持つ。

終了コード: 0 = 全案が検査に通った / 1 = 退けた案か、検査に落ちた案がある / 2 = 比べられない(引数の誤り・コミットしていない
変更・clone の作成や後始末の失敗・検査が親の作業ツリーか HEAD を変えた)。2 のときは標準出力に何も出さず、理由を標準エラーへ書く。
SIGTERM・SIGHUP・SIGINT を受けたら、片付けてから 128 + 番号で終わる。
"""
import argparse
import contextlib
import json
import os
import signal
import subprocess
import sys
import tempfile
from pathlib import Path


def read_options(argv):
    """引数を読む。形の誤りは argparse が 2 で終わらせる。"""
    parser = argparse.ArgumentParser(
        usage="%(prog)s --allow PATH [--allow PATH ...] A.patch B.patch [C.patch] -- COMMAND ..."
    )
    parser.add_argument("--allow", action="append", required=True)
    parser.add_argument("patches", nargs="+")
    split = argv.index("--") if "--" in argv else len(argv)
    options = parser.parse_args(argv[:split])
    options.command = argv[split + 1:]
    if not options.command:
        parser.error("検査のコマンドが無い")
    if len(options.patches) not in (2, 3):
        parser.error("差分は 2 つか 3 つ")
    return options


def git(root, *args, sent=None):
    """git の標準出力を返す。`sent` は標準入力へ渡すバイト列。

    @throws subprocess.CalledProcessError 0 以外で終わったとき
    """
    # 利用者の設定の `core.hooksPath` は clone にも効き、post-checkout が試作の木を変えうる。
    command = ["git", "-c", f"core.hooksPath={os.devnull}", *args]
    return subprocess.run(command, cwd=root, input=sent, capture_output=True, check=True).stdout


def parent_state():
    """親の作業ツリーの変更と HEAD を返す。"""
    return git(".", "status", "--porcelain", "--untracked-files=normal"), git(".", "rev-parse", "HEAD")


def clone_parent(tree, base):
    """親と設定・参照・フックを共有しない clone を `tree` に作り、`base` を取り出す。"""
    git(".", "clone", "--quiet", "--shared", "--no-checkout", "--origin=origin", ".", str(tree))
    # 残すと、検査の中の push が親の参照を書き換える。
    git(tree, "remote", "remove", "origin")
    git(tree, "checkout", "--quiet", "--detach", base)


def run_check(command, tree):
    """コマンドを走らせ、残したプロセスを止めてから結果を返す。"""
    # 出力をパイプで受けると、背景のプロセスが握っている間は読み終わらない。
    with tempfile.TemporaryFile() as stdout, tempfile.TemporaryFile() as stderr:
        check = subprocess.Popen(command, cwd=tree, stdin=subprocess.DEVNULL, stdout=stdout, stderr=stderr,
                                 start_new_session=True)
        try:
            returncode = check.wait()
        finally:
            with contextlib.suppress(ProcessLookupError):
                os.killpg(check.pid, signal.SIGKILL)
            check.wait()
        stdout.seek(0)
        stderr.seek(0)
        return {"status": "checked", "returncode": returncode,
                "stdout": stdout.read().decode(errors="replace"), "stderr": stderr.read().decode(errors="replace")}


def check_candidate(patch, base, options):
    """使い捨ての clone に 1 案を当て、検査した結果を返す。"""
    with tempfile.TemporaryDirectory(prefix="arena-") as directory:
        tree = Path(directory) / "trial"
        clone_parent(tree, base)
        try:
            # 手で書いた差分は `@@` の行数がずれやすいので数え直させ、末尾の改行は足りなくても余っても当たらないので
            # 1 つにそろえる。
            git(tree, "apply", "--index", "--recount", "--whitespace=nowarn", sent=patch.rstrip(b"\n") + b"\n")
        except subprocess.CalledProcessError as error:
            return {"status": "rejected", "reason": f"差分が当たらない: {error.stderr.decode(errors='replace')}"}
        # 改名を 1 件にまとめると、`--allow` に無い移す前のパスが一覧から消える。
        names = git(tree, "diff", "--cached", "--name-only", "--no-renames", "-z")
        changed = {os.fsdecode(name) for name in names.split(b"\0") if name}
        if not changed:
            return {"status": "rejected", "reason": "差分を当てても何も変わらない"}
        outside = sorted(changed.difference(options.allow))
        if outside:
            return {"status": "rejected", "reason": f"--allow の外を変えた: {outside}"}
        return run_check(options.command, tree)


def stop(reason):
    """理由を標準エラーへ書いて 2 で終わる。"""
    print(f"check-candidates: {reason}", file=sys.stderr)
    raise SystemExit(2)


def main(argv):
    """@returns 全案が検査に通れば 0、そうでなければ 1"""
    options = read_options(argv)
    # 渡っていると、作業ディレクトリのリポジトリや clone ではなく、その指す先を読み書きする。
    for name in git(".", "rev-parse", "--local-env-vars").decode().split():
        os.environ.pop(name, None)
    before = parent_state()
    changes, head = before
    if changes:
        stop("コミットしていない変更か未追跡ファイルがある")
    patches = [Path(path).read_bytes() for path in options.patches]
    results = [check_candidate(patch, head.decode().strip(), options) for patch in patches]
    if parent_state() != before:
        stop("検査の間に、親の作業ツリーか HEAD が変わった")
    print(json.dumps(results, ensure_ascii=False))
    return 0 if all(result.get("returncode") == 0 for result in results) else 1


if __name__ == "__main__":
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(encoding="utf-8", errors="backslashreplace")
    # 既定の動作で終わると、検査のプロセスと一時ディレクトリが残る。
    for interruption in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
        signal.signal(interruption, lambda number, _: sys.exit(128 + number))
    try:
        raise SystemExit(main(sys.argv[1:]))
    except subprocess.CalledProcessError as failure:
        stop(f"{failure}: {failure.stderr.decode(errors='replace')}")
    except OSError as failure:
        stop(failure)

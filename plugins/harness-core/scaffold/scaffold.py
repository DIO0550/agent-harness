"""harness-init が対象リポジトリへ書き出すハーネスの骨組みを、計画・書き出し・差分・ライブラリの検査の 4 つで扱う。

使い方:
  python3 scaffold.py plan  <root> --detect <detect.json> --answers <answers.json> [--library <dir>]
  python3 scaffold.py apply <root> --detect <detect.json> --answers <answers.json> [--library <dir>]
  python3 scaffold.py diff  <root> --detect <detect.json> --answers <answers.json> [--library <dir>]
  python3 scaffold.py check-library [<dir>]

plan / apply は `{"actions": [{"path", "action", "reason"}]}` を書く（action は create / same / conflict /
merge / unsupported-stack / ci-unprepared）。apply が書くのは create と merge だけで、既存のファイルを上書きしない。
`.claude/rules` は `rules/` への symlink として書き、`paths:` を持つ規約は AGENTS.md の `@rules/` に並べずここから読み込ませる。
diff は conflict の各パスについて、既存（a/）と生成したもの（b/）の unified diff を書く。
check-library はライブラリの誤りを `<種別>: <場所>` で 1 行ずつ書いて exit 1、無ければ何も書かず exit 0。
answers の誤り・detect の ambiguous を answers が解いていない（`unresolved: <kind>`）・ライブラリの誤り・
検査コマンドが Actions の式 `${{` を含むときは exit 2。
"""

import argparse
import difflib
import hashlib
import json
import os
import shlex
import sys
from typing import NamedTuple
from pathlib import Path

# 下の import がプラグインの作業ツリーに __pycache__ を書き、git status に出るのを止める
sys.dont_write_bytecode = True

from is_path_scoped import is_path_scoped

PluginRoot = Path(__file__).resolve().parent.parent
DefaultLibrary = PluginRoot / "library"
Templates = PluginRoot / "scaffold" / "templates"
TemplateSuffix = ".tmpl"
EntryFile = "AGENTS.md"
ScopedRulesLink = ".claude/rules"
ScopedRulesTarget = "../rules"
ExecutableMode = 0o755
PrePushPath = "harness/githooks/pre-push"
StackChecksPath = ".github/workflows/stack-checks.yml"
CiStepKeys = {"name", "run"}
ActionsExpressionOpener = "${{"
NoCheckCommands = "# 検査コマンドは無い（harness-init で検出・指定されなかった）"
MarketplaceName = "agent-harness"
PluginKey = "harness-core@agent-harness"
MarketplaceSource = {"source": "github", "repo": "DIO0550/agent-harness"}
AnswerKeys = ("summary", "stacks", "check_commands")
StringListAnswerKeys = ("stacks", "check_commands")
# detect の ambiguous の kind ごとに、それを解く answers のキー（ここに無い kind は answers では解けず、unresolved のまま）
ResolvingAnswer = {
    "package-manager": "check_commands",
    "test-script": "check_commands",
    "nested-manifest": "check_commands",
    "pnpm-workspace": "check_commands",
}


def parse_args(argv):
    """サブコマンドと引数を読む。"""
    parser = argparse.ArgumentParser(prog="scaffold.py")
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ("plan", "apply", "diff"):
        command = commands.add_parser(name)
        command.add_argument("root")
        command.add_argument("--detect", required=True)
        command.add_argument("--answers", required=True)
        command.add_argument("--library", type=Path, default=DefaultLibrary)
    check = commands.add_parser("check-library")
    check.add_argument("library", nargs="?", type=Path, default=DefaultLibrary)
    sync_plan = commands.add_parser("sync-plan")
    sync_plan.add_argument("root")
    sync_plan.add_argument("--library", type=Path, default=DefaultLibrary)
    sync_diff = commands.add_parser("sync-diff")
    sync_diff.add_argument("root")
    sync_diff.add_argument("--library", type=Path, default=DefaultLibrary)
    sync_diff.add_argument("--base-plugin", type=Path)
    sync_diff.add_argument("--choices")
    sync_apply = commands.add_parser("sync-apply")
    sync_apply.add_argument("root")
    sync_apply.add_argument("--choices", required=True)
    sync_apply.add_argument("--library", type=Path, default=DefaultLibrary)
    return parser.parse_args(argv)


def read_stack(stack_dir):
    """スタックの stack.json を読む。

    @returns 読んだ object。stack.json が無ければ空の dict、あるのに読めない・object でなければ None
    """
    path = stack_dir / "stack.json"
    if not path.is_file():
        return {}
    try:
        stack = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    return stack if isinstance(stack, dict) else None


def library_problems(library):
    """ライブラリの誤りを `<種別>: <場所>` の文字列で返す。"""
    problems = []
    owners = {}
    if not (library / "common").is_dir():
        problems.append(f"missing-common: {library}/common")
    for stack_dir in sorted(path for path in library.iterdir() if path.is_dir()):
        rules_dir = stack_dir / "rules"
        present = sorted(rule.relative_to(rules_dir).as_posix() for rule in rules_dir.rglob("*.md")) if rules_dir.is_dir() else []
        for name in present:
            owners.setdefault(name, []).append(stack_dir.name)
        stack = read_stack(stack_dir)
        if stack is None:
            problems.append(f"unreadable-stack-json: {stack_dir.name}/stack.json")
            continue
        if not is_ci_setup(stack.get("ci_setup", {})):
            problems.append(f"invalid-ci-setup: {stack_dir.name}/stack.json")
        listed = sorted(stack.get("rules", []))
        if present != listed:
            problems.append(f"rules-list-mismatch: {stack_dir.name}/stack.json の rules {listed} と rules/ の {present}")
    for name, stacks in sorted(owners.items()):
        if len(stacks) > 1:
            problems.append(f"duplicate-rule-file: rules/{name}（{', '.join(stacks)}）")
    return problems


def has_actions_expression(text):
    """GitHub Actions が式として展開する `${{` を含むか。"""
    return ActionsExpressionOpener in text


def is_ci_run(run):
    """準備手順の `run`（空でなく、1 文字目が空白・改行でなく、`${{` を含まない文字列）か。

    1 文字目の字下げは `run: |` のブロックの字下げとして読まれ、ワークフローが YAML として読めなくなる。
    """
    return isinstance(run, str) and run != "" and not run[0].isspace() and not has_actions_expression(run)


def is_ci_step(step):
    """CI の準備手順の 1 歩（`${{` を含まない 1 行の `name` と、`is_ci_run` を満たす `run` の 2 つだけを持つ object）か。"""
    has_keys = isinstance(step, dict) and set(step) == CiStepKeys
    return has_keys and is_one_line(step["name"]) and not has_actions_expression(step["name"]) and is_ci_run(step["run"])


def is_ci_setup(value):
    """stack.json の ci_setup（ツールの名前から準備手順の 1 歩のリストへの object）か。"""
    if not isinstance(value, dict):
        return False
    tools_are_words = all(tool.split() == [tool] for tool in value)
    return tools_are_words and all(isinstance(steps, list) and all(is_ci_step(step) for step in steps) for steps in value.values())


def is_string_list(value):
    """文字列のリストか。"""
    return isinstance(value, list) and all(isinstance(item, str) for item in value)


def is_one_line(value):
    """空白だけでない 1 行の文字列か（前後の空白・改行は数えない）。"""
    if not isinstance(value, str):
        return False
    return len(value.strip().splitlines()) == 1


def answer_errors(answers):
    """人の答えの誤りを返す（object でない・summary が空白だけでない 1 行でない・stacks / check_commands が
    文字列のリストでない・知らないキーがある）。"""
    if not isinstance(answers, dict):
        return ["answers: object ではない"]
    errors = []
    if not is_one_line(answers.get("summary")):
        errors.append("answers: summary が空白だけでない 1 行ではない")
    errors.extend(
        f"answers: {key} が文字列のリストではない"
        for key in StringListAnswerKeys
        if key in answers and not is_string_list(answers[key])
    )
    errors.extend(f"answers: 知らないキー {key}" for key in sorted(set(answers) - set(AnswerKeys)))
    return errors


def unresolved_kinds(detected, answers):
    """detect の ambiguous のうち、answers が解いていない kind を返す。"""
    return [item["kind"] for item in detected["ambiguous"] if ResolvingAnswer.get(item["kind"]) not in answers]


def effective_values(detected, answers):
    """detect の結果を answers で上書きした、書き出しに使う値を返す。answers そのもの（scaffold.json に残す）も持つ。"""
    return {
        "summary": answers["summary"].strip(),
        "stacks": answers.get("stacks", detected["stacks"]),
        "check_commands": answers.get("check_commands", detected["check_commands"]),
        "answers": answers,
    }


def selected_stacks(library, stacks):
    """common と、stacks のうち library にあるスタックのディレクトリを返す。"""
    return [library / "common", *(library / stack for stack in stacks if (library / stack).is_dir())]


def tool_of(command):
    """検査コマンドの先頭の語（pre-push の run_check が有無を確かめるのと同じ切り方）を返す。"""
    return command.split(" ", 1)[0]


class CiChecks(NamedTuple):
    """stack-checks.yml に置く準備手順と検査コマンド、CI に入れなかった検査コマンド。"""

    setup_steps: list
    commands: list
    unprepared: dict


def ci_checks(library, values):
    """CI で走らせる準備手順と検査コマンド、準備手順が無いツールを返す（ライブラリは library_problems を通ったもの）。"""
    setups = [read_stack(stack_dir).get("ci_setup", {}) for stack_dir in selected_stacks(library, values["stacks"])]
    steps, prepared, unprepared = [], [], {}
    for command in values["check_commands"]:
        tool = tool_of(command)
        has_setup = any(tool in setup for setup in setups)
        if not has_setup:
            unprepared.setdefault(tool, []).append(command)
            continue
        prepared.append(command)
        for setup in setups:
            steps.extend(step for step in setup.get(tool, []) if step not in steps)
    return CiChecks(steps, prepared, unprepared)


def workflow_step(name, run):
    """GitHub Actions の `run:` だけの step を、steps の下の字下げで返す。"""
    body = "\n".join(f"          {line}" if line else "" for line in run.splitlines())
    return f"      - name: {json.dumps(name, ensure_ascii=False)}\n        run: |\n{body}"


def stack_check_steps(steps, commands):
    """stack-checks.yml の checkout の後に置く step を返す。"""
    setup = [workflow_step(step["name"], step["run"]) for step in steps]
    checks = [workflow_step(command, command) for command in commands]
    return "\n\n".join(setup + checks)


def placeholder_values(values, imported_rule_names):
    """テンプレートの `{{…}}` に入れる文字列を返す。"""
    return {
        "summary": values["summary"],
        "stacks": "、".join(values["stacks"]) or "（検出したスタックは無い）",
        "rules_imports": "\n".join(f"- @rules/{name}" for name in imported_rule_names),
        "check_commands": "\n".join(values["check_commands"]) or NoCheckCommands,
    }


def pre_push_checks(check_commands):
    """pre-push の末尾に置く、検査コマンドを 1 つずつ走らせる行を返す。"""
    if not check_commands:
        return NoCheckCommands
    return "\n".join(f"run_check {shlex.quote(command)}" for command in check_commands)


def render(text, values):
    """`{{名前}}` を値で置き換える。"""
    for name, value in values.items():
        text = text.replace("{{" + name + "}}", value)
    return text


def generated_files(library, values):
    """書き出すファイルを {パス: 中身(bytes)} で返す（CLAUDE.md・.claude/rules・settings.json・always-loaded-cap・scaffold.json を除く）。"""
    files = {}
    imported_rule_names = []
    for stack_dir in selected_stacks(library, values["stacks"]):
        rules_dir = stack_dir / "rules"
        for rule in sorted(rules_dir.rglob("*.md")):
            name = rule.relative_to(rules_dir).as_posix()
            content = rule.read_bytes()
            files[f"rules/{name}"] = content
            if not is_path_scoped(content):
                imported_rule_names.append(name)
    for case in sorted((library / "common" / "case-law").glob("*.md")):
        files[f"harness/case-law/{case.name}"] = case.read_bytes()
    placeholders = placeholder_values(values, imported_rule_names)
    ci = ci_checks(library, values)
    for template in sorted(path for path in Templates.rglob("*") if path.is_file()):
        relative = template.relative_to(Templates).as_posix()
        if not relative.endswith(TemplateSuffix):
            files[relative] = template.read_bytes()
            continue
        path = relative[: -len(TemplateSuffix)]
        own = placeholders
        if path == PrePushPath:
            own = {**placeholders, "check_commands": pre_push_checks(values["check_commands"])}
        if path == StackChecksPath:
            if not ci.commands:
                continue
            own = {**placeholders, "stack_check_steps": stack_check_steps(ci.setup_steps, ci.commands)}
        files[path] = render(template.read_text(encoding="utf-8"), own).encode("utf-8")
    return files


def mode_of(path):
    """書き出すファイルの mode を返す。テンプレートの mode に従い、pre-push は実行できるようにする。"""
    if path == PrePushPath:
        return ExecutableMode
    template = Templates / path
    return template.stat().st_mode & 0o777 if template.is_file() else None


def is_absent(path):
    """そのパスに何も無いか（壊れた symlink は有ると数える）。"""
    return not path.exists() and not path.is_symlink()


def file_action(root, path, content):
    """1 つのファイルを書き出すときの action を返す。"""
    target = root / path
    if is_absent(target):
        return "create", ""
    is_same_file = target.is_file() and not target.is_symlink() and target.read_bytes() == content
    if is_same_file:
        return "same", ""
    return "conflict", "differs"


def symlink_action(root, path, target):
    """symlink を書き出すときの action を返す。"""
    link = root / path
    if is_absent(link):
        return "create", ""
    if not link.is_symlink():
        return "conflict", "not-symlink"
    if str(link.readlink()) == target:
        return "same", ""
    return "conflict", "differs"


def settings_bytes(settings):
    """settings.json の中身を、書き出す綴り（2 字下げ・末尾の改行）で返す。"""
    return (json.dumps(settings, ensure_ascii=False, indent=2) + "\n").encode("utf-8")


def settings_entry(root):
    """harness-core を有効にする .claude/settings.json の entry を返す。既存のキーは残して 2 つを足す。"""
    path = ".claude/settings.json"
    target = root / path
    if not target.is_file():
        settings = {
            "extraKnownMarketplaces": {MarketplaceName: {"source": MarketplaceSource}},
            "enabledPlugins": {PluginKey: True},
        }
        return {"path": path, "action": "create", "reason": "", "content": settings_bytes(settings)}

    try:
        existing = json.loads(target.read_text(encoding="utf-8"))
    except ValueError:
        existing = None
    if not isinstance(existing, dict):
        return {"path": path, "action": "conflict", "reason": "invalid-json", "content": b""}

    marketplaces = existing.get("extraKnownMarketplaces", {})
    plugins = existing.get("enabledPlugins", {})
    merged = {
        **existing,
        "extraKnownMarketplaces": {**marketplaces, MarketplaceName: {"source": MarketplaceSource}},
        "enabledPlugins": {**plugins, PluginKey: True},
    }

    disabled = plugins.get(PluginKey, True) is not True
    if disabled:
        return {"path": path, "action": "conflict", "reason": "plugin-disabled", "content": settings_bytes(merged)}

    other_source = marketplaces.get(MarketplaceName, {"source": MarketplaceSource}) != {"source": MarketplaceSource}
    if other_source:
        return {"path": path, "action": "conflict", "reason": "other-marketplace-source", "content": settings_bytes(merged)}

    action = "same" if merged == existing else "merge"
    return {"path": path, "action": action, "reason": "", "content": settings_bytes(merged)}


def resulting_bytes(root, entry):
    """apply の後にそのパスにある中身を返す（conflict なら既存のまま、無ければ None）。"""
    if entry["action"] in ("create", "merge"):
        return entry["content"]
    target = root / entry["path"]
    return target.read_bytes() if target.is_file() else None


def always_loaded_lines(root, entries):
    """apply の後の AGENTS.md と、paths: の無い rules/**/*.md の行数を返す。"""
    resulting = {entry["path"]: resulting_bytes(root, entry) for entry in entries if "target" not in entry}
    rules_dir = root / "rules"
    existing_rules = [f"rules/{path.relative_to(rules_dir).as_posix()}" for path in rules_dir.rglob("*.md") if path.is_file()]
    paths = {EntryFile, *existing_rules, *(path for path in resulting if path.startswith("rules/"))}
    total = 0
    for path in paths:
        content = (resulting[path] if path in resulting else (root / path).read_bytes()) or b""
        if path != EntryFile and is_path_scoped(content):
            continue
        total += content.count(b"\n")
    return total


def scaffold_record(root, entries, values):
    """harness/scaffold.json の中身を返す。files は apply の後に生成物と同じ中身になるパスの sha256。"""
    files = {}
    for entry in entries:
        if entry["action"] in ("conflict", "unsupported-stack"):
            continue
        content = entry["target"].encode("utf-8") if "target" in entry else resulting_bytes(root, entry)
        files[entry["path"]] = hashlib.sha256(content).hexdigest()
    plugin = json.loads((PluginRoot / ".claude-plugin" / "plugin.json").read_text(encoding="utf-8"))
    record = {"plugin_version": plugin["version"], "answers": values["answers"], "stacks": values["stacks"], "files": files}
    return (json.dumps(record, ensure_ascii=False, indent=2, sort_keys=True) + "\n").encode("utf-8")


def planned_entries(root, library, values):
    """書き出すパスごとの action と、書き出す中身を返す。"""
    entries = []
    for path, content in generated_files(library, values).items():
        action, reason = file_action(root, path, content)
        entries.append({"path": path, "action": action, "reason": reason, "content": content})

    action, reason = symlink_action(root, "CLAUDE.md", EntryFile)
    entries.append({"path": "CLAUDE.md", "action": action, "reason": reason, "target": EntryFile})
    action, reason = symlink_action(root, ScopedRulesLink, ScopedRulesTarget)
    entries.append({"path": ScopedRulesLink, "action": action, "reason": reason, "target": ScopedRulesTarget})
    entries.append(settings_entry(root))

    cap_path = "harness/records/always-loaded-cap"
    content = f"{always_loaded_lines(root, entries)}\n".encode("utf-8")
    action, reason = file_action(root, cap_path, content)
    entries.append({"path": cap_path, "action": action, "reason": reason, "content": content})

    record_path = "harness/scaffold.json"
    content = scaffold_record(root, entries, values)
    action, reason = file_action(root, record_path, content)
    entries.append({"path": record_path, "action": action, "reason": reason, "content": content})

    unsupported = [
        {"path": f"library/{stack}", "action": "unsupported-stack", "reason": f"harness-core の library に {stack} が無い"}
        for stack in values["stacks"]
        if not (library / stack).is_dir()
    ]
    unprepared = ci_checks(library, values).unprepared
    ci_unprepared = [
        {"path": f"ci_setup/{tool}", "action": "ci-unprepared", "reason": f"library に {tool} の CI の準備手順が無い（pre-push だけで走らせる）: {', '.join(commands)}"}
        for tool, commands in unprepared.items()
    ]
    return sorted(entries, key=lambda entry: entry["path"]) + unsupported + ci_unprepared


def write_entries(root, entries):
    """create と merge の entry を書き出す。"""
    for entry in entries:
        if entry["action"] not in ("create", "merge"):
            continue
        target = root / entry["path"]
        target.parent.mkdir(parents=True, exist_ok=True)
        if "target" in entry:
            target.symlink_to(entry["target"])
            continue
        target.write_bytes(entry["content"])
        mode = mode_of(entry["path"])
        if mode is not None:
            os.chmod(target, mode)


def conflict_diff(root, entry):
    """conflict の entry について、既存（a/）と生成したもの（b/）の unified diff を返す。"""
    path = entry["path"]
    existing = root / path
    if "target" in entry:
        return f"# {path}: {entry['reason']}（生成するのは {entry['target']} への symlink）\n"
    before = existing.read_text(encoding="utf-8").splitlines(keepends=True) if existing.is_file() else []
    after = entry["content"].decode("utf-8").splitlines(keepends=True)
    return "".join(difflib.unified_diff(before, after, fromfile=f"a/{path}", tofile=f"b/{path}"))


def main(argv):
    """サブコマンドを実行し、終了コードを返す。"""
    args = parse_args(argv)
    if args.command == "check-library":
        problems = library_problems(args.library)
        for problem in problems:
            print(problem)
        return 1 if problems else 0
    if args.command == "sync-plan":
        print(json.dumps({"recorded_commit": None, "current_commit": None, "source_url": None, "actions": [], "choices_template": {}}))
        return 0
    if args.command in ("sync-diff", "sync-apply"):
        return 0

    try:
        answers = json.loads(Path(args.answers).read_text(encoding="utf-8"))
        detected = json.loads(Path(args.detect).read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        print(f"answers / detect を読めない: {error}", file=sys.stderr)
        return 2

    errors = answer_errors(answers) or [f"unresolved: {kind}" for kind in unresolved_kinds(detected, answers)]
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 2

    problems = library_problems(args.library)
    if problems:
        print("\n".join(problems), file=sys.stderr)
        return 2

    values = effective_values(detected, answers)
    expressions = [f"check_commands: Actions の式 ${{{{ を含む: {command}" for command in values["check_commands"] if has_actions_expression(command)]
    if expressions:
        print("\n".join(expressions), file=sys.stderr)
        return 2
    root = Path(args.root)
    entries = planned_entries(root, args.library, values)
    if args.command == "apply":
        write_entries(root, entries)
    if args.command == "diff":
        for entry in entries:
            if entry["action"] == "conflict":
                sys.stdout.write(conflict_diff(root, entry))
        return 0
    if args.command in ("plan", "apply"):
        actions = [{key: entry[key] for key in ("path", "action", "reason")} for entry in entries]
        print(json.dumps({"actions": actions}, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

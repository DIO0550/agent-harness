"""harness-init が対象リポジトリへ書き出すハーネスの骨組みを、計画・書き出し・差分・ライブラリの検査の 4 つで扱い、
harness-sync が書き出した後のライブラリとテンプレートの変更を取り込むための区分・差分・取り込みの 3 つを持つ。

使い方:
  python3 scaffold.py plan  <root> --detect <detect.json> --answers <answers.json> [--library <dir>]
  python3 scaffold.py apply <root> --detect <detect.json> --answers <answers.json> [--library <dir>]
  python3 scaffold.py diff  <root> --detect <detect.json> --answers <answers.json> [--library <dir>]
  python3 scaffold.py check-library [<dir>]
  python3 scaffold.py sync-plan  <root> [--library <dir>]
  python3 scaffold.py sync-diff  <root> [--library <dir>] [--choices <choices.json>] [--base-plugin <dir>]
  python3 scaffold.py sync-apply <root> --choices <choices.json> [--library <dir>]

plan / apply は `{"actions": [{"path", "action", "reason"}]}` を書く（action は create / same / conflict /
merge / unsupported-stack / ci-unprepared）。apply が書くのは create と merge だけで、既存のファイルを上書きしない。
`.claude/rules` は `rules/` への symlink として書き、`paths:` を持つ規約は AGENTS.md の `@rules/` に並べずここから読み込ませる。
選んだスタックが `githooks/` を持てば、その中身を `harness/githooks/<スタック>/` へ写し、pre-push からその入口 `pre-push-checks.sh` を呼ぶ。
CI でも `.github/workflows/stack-githooks.yml` から同じ入口を呼ぶ（入口を持つスタックが無ければ書き出さない）。
stack.json の `githooks_setup` があれば、その準備手順をそのスタックの入口の直前に走らせる。
diff は conflict の各パスについて、既存（a/）と生成したもの（b/）の unified diff を書く。
check-library はライブラリの誤りを `<種別>: <場所>` で 1 行ずつ書いて exit 1、無ければ何も書かず exit 0。
answers の誤り・detect の ambiguous を answers が解いていない（`unresolved: <kind>`）・ライブラリの誤り・
検査コマンドが Actions の式 `${{` を含むときは exit 2。

sync-plan は harness/scaffold.json の記録の入力で生成をやり直し、記録・今の生成物・今の対象の sha256 でパスを区分して
`{"recorded_commit", "current_commit", "source_url", "actions": [{"path", "action", "reason", "choices"}], "choices_template"}`
を書く（action は upstream-changed / both-changed / converged / added / removed）。
sync-diff は区分の付いた各パスの差分を書く。both-changed は --base-plugin（init の時点のプラグイン）から作り直した生成物が
記録と合えば base/ → new/、そうでなければ a/（対象）→ b/（今の生成物）。
sync-apply は choices の take を書き、scaffold.json の記録を今の生成物へ進めて `{"applied": [{"path", "action", "choice"}]}` を書く。
sync の 3 つは、scaffold.json が無い・形が違う・ライブラリの誤り・choices の generated が今の生成物と違うときに exit 2。
sync-apply は選択の欠け・余り・その区分で選べない選択と、書き出しの途中の OSError でも exit 2。
"""

import argparse
import contextlib
import difflib
import hashlib
import json
import os
import re
import shlex
import subprocess
import sys
from typing import NamedTuple, Optional
from pathlib import Path, PurePosixPath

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
MacosStackChecksPath = ".github/workflows/stack-checks-macos.yml"
# macOS にしか無いツール。検査コマンドは MacosStackChecksPath で走らせる
MacosTools = frozenset({"xcodebuild"})
StackGithooksWorkflowPath = ".github/workflows/stack-githooks.yml"
CiRunStepKeys = {"name", "run"}
CiActionStepKeys = {"name", "uses", "version"}
OfficialActionOwners = frozenset({"actions", "github"})
# 例外として認めた、公式以外の action。足す条件は rules/process/github-actions.md
ExceptionActions = frozenset({"pnpm/action-setup", "oven-sh/setup-bun"})
PinnedActionPattern = re.compile(r"(?P<action>(?P<owner>[A-Za-z0-9-]+)/[A-Za-z0-9._-]+)@[0-9a-f]{40}")
ActionVersionPattern = re.compile(r"v[0-9]+\.[0-9]+\.[0-9]+")
ActionInputNamePattern = re.compile(r"[A-Za-z0-9_-]+")
ActionsExpressionOpener = "${{"
NoCheckCommands = "# 検査コマンドは無い（harness-init で検出・指定されなかった）"
StackGithooksDir = "githooks"
StackGithooksEntry = "pre-push-checks.sh"
NoStackGithooks = "# library のスタックの検査は無い（選んだスタックのうち、library が検査を持つものが無い）"
MarketplaceName = "agent-harness"
PluginKey = "harness-core@agent-harness"
MarketplaceSource = {"source": "github", "repo": "DIO0550/agent-harness"}
SourceUrl = f"https://github.com/{MarketplaceSource['repo']}.git"
SymlinkPaths = {"CLAUDE.md": EntryFile, ScopedRulesLink: ScopedRulesTarget}
SettingsPath = ".claude/settings.json"
CapPath = "harness/records/always-loaded-cap"
RecordPath = "harness/scaffold.json"
# settings の invalid-json の conflict は中身が空で人が見た生成物ではなく、cap はリポジトリが持つ上限なので、conflict を記録しない
UnrecordedConflictPaths = (SettingsPath, CapPath)
# sync が区分しないパス。settings はプラグインの 2 キーが版で変わらないのに利用者の設定が混ざり、cap は上げない決まりで、scaffold.json は sync が書く
SyncExcludedPaths = (SettingsPath, CapPath, RecordPath)
SyncChoices = ("take", "keep")
NotRegular = "not-regular"
TempSuffix = ".harness-sync"
CommitShaPattern = re.compile(r"[0-9a-f]{40}|[0-9a-f]{64}")
Sha256Pattern = re.compile(r"[0-9a-f]{64}")
# 呼び出し元（git の hook など）が渡したこれらは `git -C` の作業ツリーより優先されるので、git を引くときは外す
GitLocationVariables = ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR")
AnswerKeys = ("summary", "stacks", "check_commands")
StringListAnswerKeys = ("stacks", "check_commands")
# detect の ambiguous の kind ごとに、それを解く answers のキー（ここに無い kind は answers では解けず、unresolved のまま）
ResolvingAnswer = {
    "package-manager": "check_commands",
    "test-script": "check_commands",
    "nested-manifest": "check_commands",
    "nested-xcode-project": "stacks",
    "pnpm-workspace": "check_commands",
    "unreadable-directory": "check_commands",
    "gradle-wrapper": "check_commands",
    "unexecutable-wrapper": "check_commands",
    "xcode-scheme": "check_commands",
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
        githooks_dir = stack_dir / StackGithooksDir
        if githooks_dir.is_dir() and not (githooks_dir / StackGithooksEntry).is_file():
            problems.append(f"missing-githooks-entry: {stack_dir.name}/{StackGithooksDir}/{StackGithooksEntry}")
        has_setup_without_githooks = "githooks_setup" in stack and not githooks_dir.is_dir()
        has_invalid_githooks_setup = has_setup_without_githooks or not is_githooks_setup(stack.get("githooks_setup", []))
        if has_invalid_githooks_setup:
            problems.append(f"invalid-githooks-setup: {stack_dir.name}/stack.json")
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


def is_allowed_ci_action(uses):
    """準備手順の `uses`（`<owner>/<repo>@<40 桁の commit SHA>` の、公式か `ExceptionActions` の action）か。"""
    pinned = PinnedActionPattern.fullmatch(uses) if isinstance(uses, str) else None
    if pinned is None:
        return False
    is_official = pinned["owner"] in OfficialActionOwners
    is_exception = pinned["action"] in ExceptionActions
    return is_official or is_exception


def is_ci_action_inputs(value):
    """action に渡す `with`（入力の名前から 1 行の文字列への、空でない object）か。

    値の `${{` は弾かない（理由は library/README.md「形式」）。
    """
    has_inputs = isinstance(value, dict) and len(value) > 0
    if not has_inputs:
        return False
    has_input_names = all(ActionInputNamePattern.fullmatch(name) for name in value)
    return has_input_names and all(is_one_line(text) for text in value.values())


def is_ci_action_step(step):
    """action を呼ぶ 1 歩（`uses`・その版の `version`・任意の `with`）の、`name` 以外が正しいか。"""
    if set(step) - {"with"} != CiActionStepKeys:
        return False
    version = step["version"]
    has_version = isinstance(version, str) and ActionVersionPattern.fullmatch(version) is not None
    has_valid_inputs = "with" not in step or is_ci_action_inputs(step["with"])
    return has_version and has_valid_inputs and is_allowed_ci_action(step["uses"])


def is_ci_step(step):
    """CI の準備手順の 1 歩（`${{` を含まない 1 行の `name` と、`is_ci_run` を満たす `run` か action の呼び出しのどちらか一方だけを持つ object）か。"""
    name = step.get("name") if isinstance(step, dict) else None
    has_name = is_one_line(name) and not has_actions_expression(name)
    if not has_name:
        return False
    if set(step) == CiRunStepKeys:
        return is_ci_run(step["run"])
    return is_ci_action_step(step)


def is_ci_setup(value):
    """stack.json の ci_setup（ツールの名前から準備手順の 1 歩のリストへの object）か。"""
    if not isinstance(value, dict):
        return False
    tools_are_words = all(tool.split() == [tool] for tool in value)
    return tools_are_words and all(isinstance(steps, list) and all(is_ci_step(step) for step in steps) for steps in value.values())


def is_githooks_setup(value):
    """stack.json の githooks_setup（準備手順の 1 歩のリスト）か。"""
    return isinstance(value, list) and all(is_ci_step(step) for step in value)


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
    """1 つのワークフローに置く準備手順と検査コマンド、CI に入れなかった検査コマンド。"""

    setup_steps: list
    commands: list
    unprepared: dict


def ci_checks_by_workflow(library, values):
    """検査コマンドを走らせるワークフローのパスごとに `CiChecks` を返す（ライブラリは library_problems を通ったもの）。"""
    setups = [read_stack(stack_dir).get("ci_setup", {}) for stack_dir in selected_stacks(library, values["stacks"])]
    commands = {StackChecksPath: [], MacosStackChecksPath: []}
    for command in values["check_commands"]:
        path = MacosStackChecksPath if tool_of(command) in MacosTools else StackChecksPath
        commands[path].append(command)
    return {path: ci_checks(setups, own) for path, own in commands.items()}


def ci_checks(setups, commands):
    """commands のうち準備手順のあるものとその準備手順、準備手順が無いツールを返す。

    @param setups 選んだスタックの `ci_setup`（スタックの順）
    """
    steps, prepared, unprepared = [], [], {}
    for command in commands:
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


def workflow_action_step(step):
    """action を呼ぶ準備手順の 1 歩を、`version` を `uses:` の隣のコメントにした step にして、steps の下の字下げで返す。"""
    lines = [
        f"      - name: {json.dumps(step['name'], ensure_ascii=False)}",
        f"        uses: {step['uses']} # {step['version']}",
    ]
    if "with" in step:
        lines.append("        with:")
        lines.extend(f"          {name}: {json.dumps(text, ensure_ascii=False)}" for name, text in step["with"].items())
    return "\n".join(lines)


def workflow_setup_step(step):
    """準備手順の 1 歩を、GitHub Actions の step にして返す。"""
    return workflow_action_step(step) if "uses" in step else workflow_step(step["name"], step["run"])


def stack_check_steps(steps, commands):
    """検査コマンドを走らせるワークフローの、checkout の後に置く step を返す。"""
    setup = [workflow_setup_step(step) for step in steps]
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


def pre_push_check_command_lines(check_commands):
    """pre-push の末尾に置く、検査コマンドを 1 つずつ走らせる行を返す。"""
    if not check_commands:
        return NoCheckCommands
    return "\n".join(f"run_check {shlex.quote(command)}" for command in check_commands)


def stack_githooks_files(library, stacks):
    """選んだスタックの `githooks/` の下のファイルを、書き出し先 `harness/githooks/<スタック>/<相対パス>` → 中身(bytes) で返す。"""
    files = {}
    for stack_dir in selected_stacks(library, stacks):
        githooks_dir = stack_dir / StackGithooksDir
        if not githooks_dir.is_dir():
            continue
        for path in sorted(item for item in githooks_dir.rglob("*") if item.is_file()):
            files[f"harness/githooks/{stack_dir.name}/{path.relative_to(githooks_dir).as_posix()}"] = path.read_bytes()
    return files


class SelectedStackGithooks(NamedTuple):
    """選んだスタックのうち `githooks/` の入口を持つもの 1 つと、その入口の書き出し先と、CI で入口の前に走らせる準備手順。"""

    stack: str
    path: str
    setup: list


def stack_githooks_entries(library, stacks):
    """選んだスタックのうち `githooks/` の入口を持つものを、スタックの順に `SelectedStackGithooks` で返す。"""
    return [
        SelectedStackGithooks(
            stack=stack_dir.name,
            path=f"harness/githooks/{stack_dir.name}/{StackGithooksEntry}",
            setup=read_stack(stack_dir).get("githooks_setup", []),
        )
        for stack_dir in selected_stacks(library, stacks)
        if (stack_dir / StackGithooksDir / StackGithooksEntry).is_file()
    ]


def pre_push_stack_githooks(entries):
    """pre-push に置く、入口ごとにその入口を呼ぶ行を返す（entries の順。無ければ `NoStackGithooks`）。

    @param entries `stack_githooks_entries` が返す入口
    """
    lines = []
    for entry in entries:
        lines.append(f'echo "pre-push: {entry.stack} の検査（{entry.path}）"')
        lines.append(f"bash {shlex.quote(entry.path)} </dev/null")
    return "\n".join(lines) or NoStackGithooks


def stack_githooks_steps(entries):
    """stack-githooks.yml の checkout の後に置く、入口ごとにその準備手順と入口を呼ぶ step を返す（entries の順）。

    @param entries `stack_githooks_entries` が返す入口
    """
    steps = []
    for entry in entries:
        steps.extend(workflow_step(step["name"], step["run"]) for step in entry.setup)
        steps.append(workflow_step(f"{entry.stack} の検査（{entry.path}）", f"bash {shlex.quote(entry.path)} </dev/null"))

    return "\n\n".join(steps)


def render(text, values):
    """`{{名前}}` を値で置き換える。"""
    for name, value in values.items():
        text = text.replace("{{" + name + "}}", value)
    return text


def generated_files(library, values, templates=Templates):
    """書き出すファイルを {パス: 中身(bytes)} で返す（CLAUDE.md・.claude/rules・settings.json・always-loaded-cap・scaffold.json を除く）。

    @param templates テンプレートのディレクトリ（harness-sync が init の時点の生成物を作り直すときは、その時点のもの）
    """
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
    files.update(stack_githooks_files(library, values["stacks"]))
    placeholders = placeholder_values(values, imported_rule_names)
    ci_by_workflow = ci_checks_by_workflow(library, values)
    githooks_entries = stack_githooks_entries(library, values["stacks"])
    for template in sorted(path for path in templates.rglob("*") if path.is_file()):
        relative = template.relative_to(templates).as_posix()
        if not relative.endswith(TemplateSuffix):
            files[relative] = template.read_bytes()
            continue
        path = relative[: -len(TemplateSuffix)]
        own = placeholders
        if path == PrePushPath:
            own = {
                **placeholders,
                "check_commands": pre_push_check_command_lines(values["check_commands"]),
                "stack_githooks": pre_push_stack_githooks(githooks_entries),
            }
        if path == StackGithooksWorkflowPath:
            if not githooks_entries:
                continue
            own = {**placeholders, "stack_githooks_steps": stack_githooks_steps(githooks_entries)}
        if path in ci_by_workflow:
            ci = ci_by_workflow[path]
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
    path = SettingsPath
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


def sha256_of(content):
    """中身(bytes)の sha256 を 16 進で返す。"""
    return hashlib.sha256(content).hexdigest()


def recorded_bytes(root, entry):
    """scaffold.json の files に sha256 を残す中身を返す。

    symlink は向き先、conflict は人が見たそのときの生成物、それ以外は apply の後にそのパスにある中身。
    @returns 記録しないパス（settings・always-loaded-cap の conflict）なら None
    """
    if "target" in entry:
        return entry["target"].encode("utf-8")
    if entry["action"] != "conflict":
        return resulting_bytes(root, entry)
    if entry["path"] in UnrecordedConflictPaths:
        return None
    return entry["content"]


def plugin_version():
    """このプラグインの plugin.json の version を返す。"""
    plugin = json.loads((PluginRoot / ".claude-plugin" / "plugin.json").read_text(encoding="utf-8"))
    return plugin["version"]


def record_bytes(record):
    """scaffold.json の記録を、書き出す綴り（2 字下げ・キーの整列・末尾の改行）で返す。"""
    return (json.dumps(record, ensure_ascii=False, indent=2, sort_keys=True) + "\n").encode("utf-8")


def scaffold_record(root, entries, values):
    """harness/scaffold.json の中身を返す。

    files は最後に人が見た生成物の sha256（conflict を残したパスはそのとき生成した中身、symlink は向き先）。
    check_commands は answers で上書きした後の値、source_commit は書き出しに使ったプラグインの commit（決まらなければ null）。
    """
    recorded = {entry["path"]: recorded_bytes(root, entry) for entry in entries}
    files = {path: sha256_of(content) for path, content in recorded.items() if content is not None}
    record = {
        "plugin_version": plugin_version(),
        "answers": values["answers"],
        "stacks": values["stacks"],
        "check_commands": values["check_commands"],
        "source_commit": source_commit(),
        "files": files,
    }
    return record_bytes(record)


def planned_entries(root, library, values):
    """書き出すパスごとの action と、書き出す中身を返す。"""
    entries = []
    for path, content in generated_files(library, values).items():
        action, reason = file_action(root, path, content)
        entries.append({"path": path, "action": action, "reason": reason, "content": content})

    for path, target in SymlinkPaths.items():
        action, reason = symlink_action(root, path, target)
        entries.append({"path": path, "action": action, "reason": reason, "target": target})
    entries.append(settings_entry(root))

    content = f"{always_loaded_lines(root, entries)}\n".encode("utf-8")
    action, reason = file_action(root, CapPath, content)
    entries.append({"path": CapPath, "action": action, "reason": reason, "content": content})

    content = scaffold_record(root, entries, values)
    action, reason = file_action(root, RecordPath, content)
    entries.append({"path": RecordPath, "action": action, "reason": reason, "content": content})

    unsupported = [
        {"path": f"library/{stack}", "action": "unsupported-stack", "reason": f"harness-core の library に {stack} が無い"}
        for stack in values["stacks"]
        if not (library / stack).is_dir()
    ]
    ci_unprepared = [
        {"path": f"ci_setup/{tool}", "action": "ci-unprepared", "reason": f"library に {tool} の CI の準備手順が無い（pre-push だけで走らせる）: {', '.join(commands)}"}
        for ci in ci_checks_by_workflow(library, values).values()
        for tool, commands in ci.unprepared.items()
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


def is_commit_sha(value):
    """git の commit の名前（40 桁か、SHA-256 の作業ツリーの 64 桁の、小文字の 16 進）か。"""
    return isinstance(value, str) and CommitShaPattern.fullmatch(value) is not None


def is_sha256(value):
    """64 桁の小文字の 16 進の文字列か。"""
    return isinstance(value, str) and Sha256Pattern.fullmatch(value) is not None


def claude_config_dir():
    """Claude Code の設定ディレクトリ（`CLAUDE_CONFIG_DIR`、無ければ `~/.claude`）を返す。"""
    configured = os.environ.get("CLAUDE_CONFIG_DIR")
    return Path(configured) if configured else Path.home() / ".claude"


def points_to_plugin_root(installation):
    """installed_plugins.json の entry の installPath が、symlink を解いてこのプラグインのディレクトリを指すか。"""
    install_path = installation.get("installPath") if isinstance(installation, dict) else None
    is_path_text = isinstance(install_path, str) and install_path != ""
    if not is_path_text:
        return False
    try:
        return Path(install_path).resolve() == PluginRoot
    except (OSError, RuntimeError, ValueError):
        return False


def installed_commit():
    """installed_plugins.json のうち、installPath がこのプラグインを指す entry の gitCommitSha を返す。

    @returns ファイルが無い・読めない・形が違う・指す entry が無い・gitCommitSha が 1 種類の commit の名前に決まらないなら None
    """
    path = claude_config_dir() / "plugins" / "installed_plugins.json"
    try:
        installed = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    plugins = installed.get("plugins") if isinstance(installed, dict) else None
    if not isinstance(plugins, dict):
        return None
    shas = [
        installation.get("gitCommitSha")
        for installations in plugins.values()
        if isinstance(installations, list)
        for installation in installations
        if points_to_plugin_root(installation)
    ]
    has_only_commits = len(shas) > 0 and all(is_commit_sha(sha) for sha in shas)
    if not has_only_commits:
        return None
    distinct = set(shas)
    return distinct.pop() if len(distinct) == 1 else None


def git_output(directory, arguments):
    """directory で git を走らせ、標準出力を前後の空白を除いて返す。

    @returns git が無い・0 以外で終わったなら None
    """
    environment = {key: value for key, value in os.environ.items() if key not in GitLocationVariables}
    try:
        completed = subprocess.run(
            ["git", "-C", str(directory), *arguments], capture_output=True, text=True, env=environment, check=False
        )
    except OSError:
        return None
    return completed.stdout.strip() if completed.returncode == 0 else None


def marketplace_head():
    """このプラグインを含む git 作業ツリーの HEAD を返す。

    @returns 作業ツリーに無い・その toplevel に `.claude-plugin/marketplace.json` が無い（ドットファイルを git で持つ
    `~/.claude` の下のキャッシュなど、別のリポジトリの作業ツリー）・HEAD が commit の名前でないなら None
    """
    toplevel = git_output(PluginRoot, ["rev-parse", "--show-toplevel"])
    if toplevel is None:
        return None
    if not (Path(toplevel) / ".claude-plugin" / "marketplace.json").is_file():
        return None
    head = git_output(Path(toplevel), ["rev-parse", "HEAD"])
    return head if is_commit_sha(head) else None


def source_commit():
    """書き出しに使うプラグインの commit を、installed_plugins.json・marketplace.json を持つ作業ツリーの HEAD の順に探して返す。

    @returns どちらからも決まらなければ None
    """
    installed = installed_commit()
    return installed if installed is not None else marketplace_head()


def is_record_path(key):
    """scaffold.json の files のキーとして読んでよいパス（`/` 区切りの正規形の相対パスで、`..` を持たず `.git` の下でない）か。

    キーは removed の take（unlink）と対象の読み込みにそのまま使うので、リポジトリの外と `.git/` の下を指せないようにする。
    """
    pure = PurePosixPath(key)
    is_canonical = pure.as_posix() == key and len(pure.parts) > 0 and not pure.is_absolute()
    if not is_canonical:
        return False
    return ".." not in pure.parts and pure.parts[0].casefold() != ".git"


def is_recorded_commit(value):
    """scaffold.json の source_commit（null か commit の名前）か。"""
    return value is None or is_commit_sha(value)


def is_recorded_check_commands(value):
    """scaffold.json の check_commands（Actions の式 `${{` を含まない文字列のリスト）か。"""
    return is_string_list(value) and not any(has_actions_expression(command) for command in value)


def is_recorded_answers(value):
    """scaffold.json の answers（harness-init の answers.json の形）か。"""
    return answer_errors(value) == []


def is_recorded_files(value):
    """scaffold.json の files（`is_record_path` を満たすパスから sha256 への object）か。"""
    return isinstance(value, dict) and all(is_record_path(path) and is_sha256(digest) for path, digest in value.items())


def record_errors(record):
    """scaffold.json の記録の誤りを `scaffold.json: <キー>: <理由>` で返す（plugin_version は照合に使わないので見ない）。"""
    if not isinstance(record, dict):
        return ["scaffold.json: object ではない"]
    shapes = (
        ("source_commit", is_recorded_commit, "null か commit の名前（40 桁・64 桁の小文字の 16 進）ではない"),
        ("check_commands", is_recorded_check_commands, "Actions の式 ${{ を含まない文字列のリストではない"),
        ("stacks", is_string_list, "文字列のリストではない"),
        ("answers", is_recorded_answers, "harness-init の answers の形ではない"),
        ("files", is_recorded_files, "相対パス（.. と .git の下を含まない）から 64 桁の 16 進への object ではない"),
    )
    errors = []
    for key, is_valid, reason in shapes:
        if key not in record:
            errors.append(f"scaffold.json: {key}: 無い（harness-sync より前の harness-init が書いた記録）")
            continue
        if not is_valid(record[key]):
            errors.append(f"scaffold.json: {key}: {reason}")
    return errors


def read_record(root):
    """対象リポジトリの harness/scaffold.json を読んで検査する。

    @returns (記録, 誤り)。親が symlink・無い・読めない・形が違うなら記録は None で、誤りに理由が入る
    """
    if has_symlinked_parent(root, RecordPath):
        return None, [f"scaffold.json: {RecordPath} の親が symlink（読み書きするとリポジトリの外を指しうる）"]
    try:
        record = json.loads((root / RecordPath).read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        return None, [f"scaffold.json: 読めない: {error}"]
    errors = record_errors(record)
    return (None, errors) if errors else (record, [])


def recorded_values(record):
    """記録から、書き出しに使った値（`effective_values` と同じ形）を作り直す。

    記録の stacks・check_commands は answers で上書きした後の値なので、detect の結果の代わりに記録を渡す。
    """
    return effective_values(record, record["answers"])


def generated_contents(library, values, templates):
    """sync が区分する生成物を {パス: 中身(bytes)} で返す。symlink のパスは向き先の文字列を中身にする。"""
    links = {path: target.encode("utf-8") for path, target in SymlinkPaths.items()}
    return {**generated_files(library, values, templates), **links}


def has_symlinked_parent(root, path):
    """root から path までの親（root 自身は除く）のどれかが symlink か（書くと symlink の先＝リポジトリの外へ書ける）。"""
    parents = list(PurePosixPath(path).parents)[:-1]
    return any((root / parent).is_symlink() for parent in parents)


def current_digest(root, path):
    """対象リポジトリのそのパスの sha256 を、生成物と同じ空間で返す。

    symlink のパスは向き先の文字列、それ以外は通常ファイルの中身の sha256。パスの種類が生成物と違う、または
    `has_symlinked_parent` なら NotRegular。
    @returns 何も無ければ None（壊れた symlink は有ると数える）
    """
    if has_symlinked_parent(root, path):
        return NotRegular
    target = root / path
    if is_absent(target):
        return None
    if path in SymlinkPaths:
        return sha256_of(os.readlink(target).encode("utf-8")) if target.is_symlink() else NotRegular
    is_regular = target.is_file() and not target.is_symlink()
    return sha256_of(target.read_bytes()) if is_regular else NotRegular


def unrecorded_action(generated, current):
    """記録に無く、今の生成物にあるパスの (action, reason) を返す。"""
    if current is None:
        return "added", ""
    if current == generated:
        return "converged", ""
    return "both-changed", "unrecorded"


def removed_action(recorded, current):
    """記録にあり、今の生成物に無いパスの (action, reason) を返す。"""
    if current == recorded:
        return "removed", ""
    if current is None:
        return "converged", ""
    return "removed", "local-changed"


def both_changed_reason(current):
    """ライブラリと対象の両方が変えたパスの reason を返す。"""
    if current is None:
        return "deleted-locally"
    if current == NotRegular:
        return NotRegular
    return ""


def classify(recorded, generated, current):
    """記録・今の生成物・今の対象の sha256（無ければ None）から、そのパスの (action, reason) を返す。

    @returns ライブラリとテンプレートがそのパスを変えていない（今の生成物が記録と同じ）なら None
    """
    if recorded is None:
        return unrecorded_action(generated, current)
    if generated == recorded:
        return None
    if generated is None:
        return removed_action(recorded, current)
    if current == recorded:
        return "upstream-changed", ""
    if current == generated:
        return "converged", ""
    return "both-changed", both_changed_reason(current)


class SyncAction(NamedTuple):
    """sync が区分した 1 つのパス。generated は今の生成物の sha256（無ければ None）。"""

    path: str
    action: str
    reason: str
    generated: Optional[str]

    def choices(self):
        """このパスで選べるものを返す。converged は選ばない。

        both-changed と local-changed の removed で take を出さないのは、対象の変更を上書きしない・消さないため。
        """
        if self.action == "converged":
            return ()
        if self.action == "both-changed":
            return ("keep",)
        if self.reason == "local-changed":
            return ("keep",)
        return SyncChoices

    def is_taken(self, chosen):
        """このパスに take が選ばれ、書くものがあるか（converged は選択があっても書かない）。"""
        has_take = chosen is not None and chosen["choice"] == "take"
        return has_take and self.action != "converged"

    def choice_errors(self, chosen):
        """このパスへの選択（choices.json の値。無ければ None）の誤りを返す。converged への選択は数えない。"""
        options = self.choices()
        if not options:
            return []
        if chosen is None:
            return [f"{self.path}: 選択が無い（{self.action}）"]
        errors = []
        if chosen["choice"] not in options:
            errors.append(f"{self.path}: {self.action} では {json.dumps(chosen['choice'])} を選べない（選べるもの: {', '.join(options)}）")
        if chosen["generated"] != self.generated:
            errors.append(f"{self.path}: plan の後に生成物が変わった")
        return errors


class SyncState(NamedTuple):
    """sync の 3 つのサブコマンドが共有する、読んだ記録・今の生成物（{パス: 中身}）とその sha256・区分。"""

    record: dict
    generated: dict
    digests: dict
    actions: list


def sync_actions(root, recorded, digests):
    """記録と今の生成物の全パス（sync が区分しないパスを除く）を区分し、区分の付いたものをパスの順に返す。"""
    paths = sorted((set(recorded) | set(digests)) - set(SyncExcludedPaths))
    actions = []
    for path in paths:
        sorted_into = classify(recorded.get(path), digests.get(path), current_digest(root, path))
        if sorted_into is None:
            continue
        action, reason = sorted_into
        actions.append(SyncAction(path, action, reason, digests.get(path)))
    return actions


def load_sync_state(root, library):
    """scaffold.json を読み、記録の入力と今のライブラリ・テンプレートで生成をやり直して区分する。

    @returns (状態, 誤り)。scaffold.json が無い・読めない・形が違う、ライブラリに誤りがあるなら状態は None
    """
    record, errors = read_record(root)
    if record is None:
        return None, errors
    problems = library_problems(library)
    if problems:
        return None, problems
    generated = generated_contents(library, recorded_values(record), Templates)
    digests = {path: sha256_of(content) for path, content in generated.items()}
    return SyncState(record, generated, digests, sync_actions(root, record["files"], digests)), []


def sync_plan_output(state):
    """sync-plan が書く object を返す。choices_template は選択の要るパスだけを持ち、generated に今の生成物の sha256 を置く。"""
    actions = [
        {"path": action.path, "action": action.action, "reason": action.reason, "choices": list(action.choices())}
        for action in state.actions
    ]
    template = {action.path: {"choice": None, "generated": action.generated} for action in state.actions if action.choices()}
    return {
        "recorded_commit": state.record["source_commit"],
        "current_commit": source_commit(),
        "source_url": SourceUrl,
        "actions": actions,
        "choices_template": template,
    }


def is_choice_value(value):
    """choices.json の値（`choice` が null / take / keep、`generated` が null か sha256 の 2 キーの object）か。"""
    has_keys = isinstance(value, dict) and set(value) == {"choice", "generated"}
    if not has_keys:
        return False
    return value["choice"] in (None, *SyncChoices) and (value["generated"] is None or is_sha256(value["generated"]))


def read_choices(path):
    """choices.json（{パス: {"choice", "generated"}}）を読む。

    @returns (選択, 誤り)。読めない・形が違うなら選択は None で、誤りに理由が入る
    """
    try:
        choices = json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        return None, [f"choices: 読めない: {error}"]
    if not isinstance(choices, dict):
        return None, ["choices: object ではない"]
    errors = [
        f'choices: {key}: {{"choice": null / "take" / "keep", "generated": null / 64 桁の 16 進}} ではない'
        for key, value in sorted(choices.items())
        if not is_choice_value(value)
    ]
    return (None, errors) if errors else (choices, [])


def generated_mismatches(state, choices):
    """choices の generated のうち、今の生成物の sha256（無ければ null）と違うパスを誤りの文で返す。"""
    return [
        f"{path}: plan の後に生成物が変わった"
        for path, chosen in sorted(choices.items())
        if chosen["generated"] != state.digests.get(path)
    ]


def choice_errors(state, choices):
    """sync-apply に渡された選択の誤り（欠け・余り・その区分で選べない・人が見た生成物と今の生成物の食い違い）を返す。"""
    classified = {action.path for action in state.actions}
    errors = [f"{path}: 区分の付いていないパスへの選択" for path in sorted(set(choices) - classified)]
    for action in state.actions:
        errors.extend(action.choice_errors(choices.get(action.path)))
    return errors


class DiffSide(NamedTuple):
    """差分の片側。text が None なら、その側には何も無い（/dev/null）。"""

    label: str
    text: Optional[str]


def text_diff(before, after):
    """2 つの側の unified diff を、1 行ずつ改行で終わる形で返す。"""
    lines = difflib.unified_diff(
        (before.text or "").splitlines(),
        (after.text or "").splitlines(),
        fromfile=before.label if before.text is not None else "/dev/null",
        tofile=after.label if after.text is not None else "/dev/null",
        lineterm="",
    )
    return "".join(f"{line}\n" for line in lines)


def shown_text(path, content):
    """生成物の中身を差分に出す文字列にする（symlink のパスは向き先）。"""
    if path in SymlinkPaths:
        return f"symlink: {content.decode('utf-8')}\n"
    return content.decode("utf-8", errors="replace")


def current_text(root, path):
    """対象のそのパスを差分に出す文字列にする。

    @returns 何も無ければ None
    """
    target = root / path
    if is_absent(target):
        return None
    if target.is_symlink():
        return f"symlink: {os.readlink(target)}\n"
    if target.is_file():
        return target.read_bytes().decode("utf-8", errors="replace")
    return "（通常ファイルでも symlink でもない）\n"


class BaseGeneration(NamedTuple):
    """init の時点のプラグインで作り直した生成物（{パス: 中身}）。作れなかったなら contents は None で、unavailable に理由。"""

    contents: Optional[dict]
    unavailable: str


def base_generation(record, base_plugin):
    """--base-plugin の library と templates で、記録の入力から init の時点の生成物を作り直す。

    古い scaffold.py は走らせない。今のコードで作り直し、パスごとに記録の sha256 と照合して使う。
    """
    if base_plugin is None:
        return BaseGeneration(None, "base-unavailable: not-given")
    library = base_plugin / "library"
    templates = base_plugin / "scaffold" / "templates"
    is_complete = library.is_dir() and templates.is_dir()
    if not is_complete:
        return BaseGeneration(None, "base-unavailable: incomplete-plugin")
    if library_problems(library):
        return BaseGeneration(None, "base-unverified: base-library-invalid")
    # 古いライブラリ・テンプレートが今のコードで読めないのはありうる。差分を出せないことを理由として出し、例外で止めない
    try:
        return BaseGeneration(generated_contents(library, recorded_values(record), templates), "")
    except (OSError, ValueError):
        return BaseGeneration(None, "base-unverified: base-generation-failed")


def base_diff(state, action, base):
    """both-changed のパスについて、init の時点の生成物（base/）から今の生成物（new/）への差分を返す。

    @returns 記録に無いパス・base が作れない・base が記録の sha256 と合わないなら None と理由
    """
    recorded = state.record["files"].get(action.path)
    if recorded is None:
        return None, "base-unavailable: unrecorded"
    if base.contents is None:
        return None, base.unavailable
    content = base.contents.get(action.path)
    matches_record = content is not None and sha256_of(content) == recorded
    if not matches_record:
        return None, "base-unverified: recorded-mismatch"
    before = DiffSide(f"base/{action.path}", shown_text(action.path, content))
    after = DiffSide(f"new/{action.path}", shown_text(action.path, state.generated[action.path]))
    return text_diff(before, after), ""


class SyncDiffSources(NamedTuple):
    """sync-diff が差分の両側を取り出す先: 対象リポジトリ・今の区分と生成物・init の時点の生成物。"""

    root: Path
    state: SyncState
    base: BaseGeneration


def path_diff_text(sources, action):
    """区分の付いた 1 パスの見出しと差分を返す。

    both-changed は base/ → new/ を出し、出せないときだけ理由を書いて a/（対象）→ b/（今の生成物）に落とす。
    """
    reason = f": {action.reason}" if action.reason else ""
    heading = f"# {action.path}: {action.action}{reason}\n"
    if action.action == "converged":
        return heading
    if action.action == "both-changed":
        diff, unavailable = base_diff(sources.state, action, sources.base)
        if diff is not None:
            return heading + diff
        heading += f"# {action.path}: {unavailable}\n"
    produced = sources.state.generated.get(action.path)
    before = DiffSide(f"a/{action.path}", current_text(sources.root, action.path))
    after = DiffSide(f"b/{action.path}", shown_text(action.path, produced) if produced is not None else None)
    return heading + text_diff(before, after)


def run_sync_diff(root, state, args):
    """sync-diff を実行し、終了コードを返す。choices が渡れば、差分を書く前に generated を今の生成物と照合する。"""
    if args.choices is not None:
        choices, errors = read_choices(args.choices)
        mismatches = errors or generated_mismatches(state, choices)
        if mismatches:
            print("\n".join(mismatches), file=sys.stderr)
            return 2
    sources = SyncDiffSources(root, state, base_generation(state.record, args.base_plugin))
    sys.stdout.write("".join(path_diff_text(sources, action) for action in state.actions))
    return 0


def discard(path):
    """自分が作った一時名を消す。消せなくても、呼び出し側が元の失敗を書くので黙る。"""
    with contextlib.suppress(OSError):
        if not is_absent(path):
            path.unlink()


def write_replacing(target, fill):
    """target の隣の一時名へ fill で書いてから os.replace で入れ替え、書きかけの中身を target に残さない。

    os.replace は一時名を入れ替えるので、前のファイルの mode は引き継がず、fill が chmod しなければ umask の既定になる。
    @returns 書けなかった理由（親を作れない・一時名が既にある・書けない）。書けたら None
    """
    temp = target.parent / f".{target.name}{TempSuffix}"
    try:
        target.parent.mkdir(parents=True, exist_ok=True)
    except OSError as error:
        return str(error)
    if not is_absent(temp):
        return f"一時名 {temp} が既にある（前の sync-apply の残りなら、確かめて消してから走らせ直す）"
    try:
        fill(temp)
        os.replace(temp, target)
    except OSError as error:
        discard(temp)
        return str(error)
    return None


def file_filler(content, mode):
    """一時名へ中身を書き、mode があれば chmod する関数を返す。"""

    def fill(temp):
        temp.write_bytes(content)
        if mode is not None:
            os.chmod(temp, mode)

    return fill


def generated_filler(path, content):
    """生成物を一時名へ書く関数を返す（symlink のパスは向き先へ張る）。"""
    if path in SymlinkPaths:
        return lambda temp: temp.symlink_to(content.decode("utf-8"))
    return file_filler(content, mode_of(path))


def remove_path(target):
    """対象のファイルを消す。

    @returns 消せなかった理由。消せたら None
    """
    try:
        target.unlink()
    except OSError as error:
        return str(error)
    return None


def apply_take(root, state, action):
    """take が選ばれたパスへ、今の生成物を書く（removed なら消す）。

    @returns 書けなかった理由。書けたら None
    """
    if action.action == "removed":
        return remove_path(root / action.path)
    return write_replacing(root / action.path, generated_filler(action.path, state.generated[action.path]))


def advanced_record(state):
    """sync-apply の後の scaffold.json の記録を返す。

    files は今の生成物の全パスの sha256（keep も、その版を見たうえで残したとして記録する）に、sync が区分しないパスの記録をそのまま足す。
    source_commit・plugin_version は今のもの、answers・stacks・check_commands は記録のまま。
    """
    unsynced = {path: digest for path, digest in state.record["files"].items() if path in SyncExcludedPaths}
    return {
        **state.record,
        "files": {**unsynced, **state.digests},
        "source_commit": source_commit(),
        "plugin_version": plugin_version(),
    }


def record_write_failure(root, state):
    """sync-apply の後の記録を scaffold.json へ書く。

    @returns 書けなかった理由（親が symlink・書けない）。書けたら None
    """
    if has_symlinked_parent(root, RecordPath):
        return "親が symlink"
    return write_replacing(root / RecordPath, file_filler(record_bytes(advanced_record(state)), None))


def run_sync_apply(root, state, choices_path):
    """sync-apply を実行し、終了コードを返す。選択をすべて確かめてから書き、scaffold.json は最後に 1 回だけ書く。"""
    choices, errors = read_choices(choices_path)
    errors = errors or choice_errors(state, choices)
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 2
    taken = [action for action in state.actions if action.is_taken(choices.get(action.path))]
    for action in taken:
        failure = apply_take(root, state, action)
        if failure is not None:
            print(f"書き出しの途中で失敗: {action.path}: {failure}", file=sys.stderr)
            return 2
    failure = record_write_failure(root, state)
    if failure is not None:
        print(f"書き出しの途中で失敗: {RecordPath}: {failure}", file=sys.stderr)
        return 2
    applied = [
        {"path": action.path, "action": action.action, "choice": choices[action.path]["choice"] if action.choices() else None}
        for action in state.actions
    ]
    print(json.dumps({"applied": applied}, ensure_ascii=False))
    return 0


def run_sync(args):
    """sync-plan / sync-diff / sync-apply を実行し、終了コードを返す。"""
    root = Path(args.root)
    state, errors = load_sync_state(root, args.library)
    if state is None:
        print("\n".join(errors), file=sys.stderr)
        return 2
    if args.command == "sync-plan":
        print(json.dumps(sync_plan_output(state), ensure_ascii=False))
        return 0
    if args.command == "sync-diff":
        return run_sync_diff(root, state, args)
    return run_sync_apply(root, state, args.choices)


def main(argv):
    """サブコマンドを実行し、終了コードを返す。"""
    args = parse_args(argv)
    if args.command == "check-library":
        problems = library_problems(args.library)
        for problem in problems:
            print(problem)
        return 1 if problems else 0
    if args.command.startswith("sync-"):
        return run_sync(args)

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

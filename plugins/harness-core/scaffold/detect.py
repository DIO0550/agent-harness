"""対象リポジトリのスタック・パッケージマネージャ・検査コマンド・曖昧な点・GitHub のリポジトリを調べ、JSON 1 つを標準出力へ書く。

使い方: python3 detect.py <root>
"""

import json
import os
import re
import subprocess
import sys
from pathlib import Path
from typing import NamedTuple

try:
    import tomllib
except ImportError:
    tomllib = None

ManifestNames = ("package.json", "Cargo.toml")
Lockfiles = {
    "pnpm-lock.yaml": "pnpm",
    "package-lock.json": "npm",
    "yarn.lock": "yarn",
    "bun.lockb": "bun",
    "bun.lock": "bun",
}
CheckScripts = ("typecheck", "lint", "test:run")
UnscannedDirectories = {"node_modules", "target", ".git", "dist", "build", ".swiftpm", ".build"}
XcodeProjectSuffixes = (".xcodeproj", ".xcworkspace")
JavaRootBuildFiles = ("pom.xml", "build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts")
JavaBuildFileNames = ("pom.xml", "build.gradle", "build.gradle.kts", "libs.versions.toml")
ScannedNames = frozenset(ManifestNames + JavaBuildFileNames)
SpringBootMarker = b"org.springframework.boot"


def read_json(path):
    """JSON のマニフェストを読む。

    @returns 読んだ object。ファイルが無ければ空の dict、あるのに読めない・object でなければ None
    """
    if not os.path.isfile(path):
        return {}
    try:
        manifest = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    return manifest if isinstance(manifest, dict) else None


def pnpm_workspace_globs(root):
    """pnpm-workspace.yaml の `packages:` のブロック形式（`  - '<glob>'`）の glob を返す。"""
    path = root / "pnpm-workspace.yaml"
    if not os.path.isfile(path):
        return []
    globs = []
    inside = False
    for line in path.read_text(encoding="utf-8").splitlines():
        if line.startswith("packages:"):
            inside = True
            continue
        if not inside:
            continue
        if line.strip().startswith("- "):
            globs.append(line.strip()[2:].strip().strip("'\""))
            continue
        if line.strip():
            inside = False
    return globs


def member_candidates(root, globs):
    """workspace の glob に当たるパスを返す。glob の `.` はルート自身。glob の綴りを root につないだパスも含む。

    `Path.glob` は読めない親を黙って飛ばすので、当たったパスだけでは `blocking_directory` がその親を見つけられない。
    それで見つかる親は、glob の最初の `*` より前のものまで。`build/*/packages/*` の 1 つ目の `*` に当たる読めないディレクトリは、候補に出ない。
    """
    candidates = []
    for pattern in globs:
        candidates.extend([root] if pattern in (".", "./") else [root / pattern, *root.glob(pattern)])
    return candidates


def is_entry_denied(directory):
    """directory に入るのを権限で拒まれれば True を返す。途中のディレクトリに拒まれたときも True で、無いときは False。"""
    try:
        os.stat(os.path.join(directory, "."))
    except PermissionError:
        return True
    except OSError:
        return False
    return False


def blocking_directory(root, directory):
    """root から directory までのうち、入るのを最初に拒んだディレクトリを返す。拒まれなければ、途中か directory 自身が無いときも含めて None。

    上から順に辿るのは directory に入れないと分かってからにする。候補は数万になりうるので、すべてを辿ると遅い。
    """
    if not is_entry_denied(directory):
        return None
    steps = directory.relative_to(root).parts
    descending = (root.joinpath(*steps[:depth]) for depth in range(len(steps) + 1))
    return next((passed for passed in descending if is_entry_denied(passed)), None)


def existing_manifests(directories, manifest_name):
    """directories の直下の manifest_name のうち、ファイルとして在るもののパスを返す。リンク切れは含まない。"""
    return [directory / manifest_name for directory in directories if os.path.isfile(directory / manifest_name)]


def read_toml(path):
    """TOML のマニフェストを読む。

    @returns 読んだ table。ファイルが無ければ空の dict、あるのに読めなければ None
    """
    if not os.path.isfile(path):
        return {}
    try:
        return tomllib.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, tomllib.TOMLDecodeError):
        return None


def cargo_member_candidates(cargo_manifests):
    """読んだ Cargo.toml（{パス: 中身}）の `workspace.members` の glob ごとの `member_candidates` をまとめて返す。"""
    candidates = []
    for path, manifest in cargo_manifests.items():
        globs = manifest.get("workspace", {}).get("members", [])
        candidates.extend(member_candidates(path.parent, globs))
    return candidates


class ScannedTree(NamedTuple):
    """root の下を node_modules などの下を除いて歩いた結果。`named_files` は名前が `ManifestNames` か `JavaBuildFileNames` に合うファイルのパス、`has_java_source` は *.java が 1 つでもあるか、`xcode_projects` は *.xcodeproj / *.xcworkspace のディレクトリのパス、`unreadable_directories` は中を読めず、下を数えていないディレクトリのパス。"""

    named_files: list
    has_java_source: bool
    xcode_projects: list
    unreadable_directories: list


def scanned_tree_of(root):
    """node_modules などの下を除いて root の下を 1 度だけ歩いた結果を返す。見つけた Xcode プロジェクトの中へは降りない。"""
    named_files = []
    has_java_source = False
    xcode_projects = []
    walk_errors = []
    for directory, subdirectories, files in os.walk(root, onerror=walk_errors.append):
        candidate_directories = [name for name in subdirectories if name not in UnscannedDirectories]
        xcode_projects.extend(Path(directory) / name for name in candidate_directories if name.endswith(XcodeProjectSuffixes))
        subdirectories[:] = [name for name in candidate_directories if not name.endswith(XcodeProjectSuffixes)]
        named_files.extend(Path(directory) / name for name in files if name in ScannedNames)
        has_java_source = has_java_source or any(name.endswith(".java") for name in files)
    return ScannedTree(named_files, has_java_source, xcode_projects, [Path(error.filename) for error in walk_errors])


def package_manager_candidates(root, package):
    """パッケージマネージャの候補を返す。`packageManager` 欄があればその 1 つ、無ければ lockfile から見つかったもの。

    @param package ルートの package.json の中身
    """
    declared = package.get("packageManager")
    is_declared = isinstance(declared, str) and declared != ""
    if is_declared:
        return [declared.split("@", 1)[0]]
    return sorted({manager for name, manager in Lockfiles.items() if os.path.isfile(root / name)})


def script_commands(scripts, runner):
    """package.json の検査のスクリプトを `<runner> run <名前>` で並べる。

    @param scripts ルートの package.json の `scripts`
    @param runner スクリプトを走らせるパッケージマネージャ
    """
    return [f"{runner} run {name}" for name in CheckScripts if name in scripts]


def cargo_commands(root, cargo_roots):
    """Cargo のルートごとに fmt・clippy・test の検査コマンドを並べる。"""
    commands = []
    for cargo_root in cargo_roots:
        locked = " --locked" if os.path.isfile(cargo_root / "Cargo.lock") else ""
        manifest = "" if cargo_root == root else f" --manifest-path {(cargo_root / 'Cargo.toml').relative_to(root).as_posix()}"
        commands += [
            f"cargo fmt{manifest} --check",
            f"cargo clippy{manifest}{locked} --all-targets -- -D warnings",
            f"cargo test{manifest}{locked}",
        ]
    return commands


def github_of(root):
    """origin が GitHub なら `owner/repo` を返す。それ以外・origin が無ければ None。"""
    # `git remote get-url` は url.<base>.insteadOf を当てた後の URL を返し、書かれた origin と食い違うので使わない
    completed = subprocess.run(
        ["git", "-C", str(root), "config", "--get", "remote.origin.url"], capture_output=True, text=True, check=False
    )
    matched = re.fullmatch(r"(?:git@github\.com:|https://github\.com/)([^/]+/[^/]+?)(\.git)?/?", completed.stdout.strip())
    return matched.group(1) if matched else None


def workspace_member_candidates(root, package, workspace_globs):
    """pnpm-workspace.yaml の `packages` と package.json の `workspaces` の glob の `member_candidates` を返す。

    @param package ルートの package.json の中身
    @param workspace_globs pnpm-workspace.yaml の `packages` の glob
    """
    declared = package.get("workspaces", [])
    package_json_globs = declared if isinstance(declared, list) else []
    return member_candidates(root, workspace_globs + package_json_globs)


def cargo_roots_of(root, is_tauri):
    """スタックとして数える Cargo.toml のあるディレクトリ（ルートと、tauri のときの src-tauri）を返す。"""
    roots = [root] if os.path.isfile(root / "Cargo.toml") else []
    has_tauri_crate = is_tauri and os.path.isfile(root / "src-tauri" / "Cargo.toml")
    if has_tauri_crate:
        roots.append(root / "src-tauri")
    return roots


def has_swift_project(root, tree):
    """ルートに Package.swift か、*.xcodeproj / *.xcworkspace のディレクトリがあれば True を返す。

    @param tree `scanned_tree_of` が root を歩いた結果
    """
    if os.path.isfile(root / "Package.swift"):
        return True
    return any(path.parent == root for path in tree.xcode_projects)


def java_stacks(root, tree):
    """ルートの Maven / Gradle のビルドファイルと *.java から、Java 側のスタックと、読めなかったビルドファイルを返す。

    @param tree `scanned_tree_of` が root を歩いた結果
    @returns (スタックの集合, 読めなかったビルドファイルのパスの一覧)。ルートにビルドファイルが無い・*.java が無ければ (空, 空)
    """
    has_root_build_file = any(os.path.isfile(root / name) for name in JavaRootBuildFiles)
    is_java = has_root_build_file and tree.has_java_source
    if not is_java:
        return set(), []
    stacks = {"java"}
    unreadable = []
    build_files = [path for path in tree.named_files if path.name in JavaBuildFileNames]
    for path in build_files:
        try:
            mentions_spring_boot = SpringBootMarker in path.read_bytes()
        except OSError:
            unreadable.append(path)
            continue
        if mentions_spring_boot:
            stacks.add("spring-boot")
    return stacks, unreadable


def javascript_stacks(root, packages):
    """ルートと workspace の package.json の依存と、それらのフォルダの cdk.json から、JavaScript 側のスタックを返す。ルートの package.json が無ければ空。

    @param packages ルートと workspace の package.json のパスから中身への対応
    """
    if not os.path.isfile(root / "package.json"):
        return set()
    dependencies = {}
    for manifest in packages.values():
        dependencies.update(manifest.get("dependencies", {}))
        dependencies.update(manifest.get("devDependencies", {}))
    is_typescript = os.path.isfile(root / "tsconfig.json") or "typescript" in dependencies
    stacks = {"typescript" if is_typescript else "javascript"}
    if "react" in dependencies:
        stacks.add("react")
    uses_storybook = "storybook" in dependencies or any(name.startswith("@storybook/") for name in dependencies)
    if uses_storybook:
        stacks.add("storybook")
    if any(name.startswith("@tauri-apps/") for name in dependencies):
        stacks.add("tauri")
    if "@tanstack/react-query" in dependencies:
        stacks.add("tanstack-query")
    if "@cucumber/cucumber" in dependencies:
        stacks.add("cucumber")
    has_cdk_app = any(os.path.isfile(path.parent / "cdk.json") for path in packages)
    uses_typescript_cdk = is_typescript and "aws-cdk-lib" in dependencies and has_cdk_app
    if uses_typescript_cdk:
        stacks.add("aws-cdk")
    return stacks


def nested_manifests(root, counted, tree):
    """スタックの判定に数えなかった package.json と Cargo.toml を、root からの相対パスで返す。

    @param counted スタックの判定に数えたマニフェストのパス
    @param tree `scanned_tree_of` が root を歩いた結果
    """
    manifests = [path for path in tree.named_files if path.name in ManifestNames]
    return sorted(path.relative_to(root).as_posix() for path in manifests if path not in counted)


def xcode_project_paths(root, tree):
    """歩いて見つけた *.xcodeproj / *.xcworkspace を、root からの相対パスの順に返す。

    @param tree `scanned_tree_of` が root を歩いた結果
    """
    return sorted(path.relative_to(root).as_posix() for path in tree.xcode_projects)


def unreadable_manifests(root, read_manifests):
    """読もうとしたマニフェスト（{パス: 中身}）のうち、あるのに読めなかったものを ambiguous の項目で返す。"""
    unreadable = sorted(path.relative_to(root).as_posix() for path, manifest in read_manifests.items() if manifest is None)
    return [{"kind": "unreadable-manifest", "path": path} for path in unreadable]


def unreadable_directories(root, tree, probed):
    """中を読めなかったディレクトリを、`path` の順に ambiguous の項目で返す。`path` は root からの相対パスで、root 自身は `.`。

    @param tree `scanned_tree_of` が root を歩いた結果
    @param probed 歩いた結果とは別に、中のファイルの有無を確かめたディレクトリのパス
    """
    blocking = {blocking_directory(root, directory) for directory in probed} - {None}
    unreadable = sorted(path.relative_to(root).as_posix() for path in blocking.union(tree.unreadable_directories))
    return [{"kind": "unreadable-directory", "path": path} for path in unreadable]


def detect(root):
    """root を調べた結果を、出力する JSON の形の dict で返す。"""
    is_tauri = os.path.isfile(root / "src-tauri" / "tauri.conf.json")
    root_package_path = root / "package.json"
    root_package = read_json(root_package_path)
    package = root_package or {}
    workspace_globs = pnpm_workspace_globs(root)
    package_candidates = workspace_member_candidates(root, package, workspace_globs)
    members = {path: read_json(path) for path in existing_manifests(package_candidates, "package.json")}
    cargo_paths = [cargo_root / "Cargo.toml" for cargo_root in cargo_roots_of(root, is_tauri)]
    cargo_manifests = {path: read_toml(path) for path in cargo_paths}
    read_manifests = {root_package_path: root_package, **members, **cargo_manifests}

    counted_packages = {root_package_path: package, **{path: member or {} for path, member in members.items()}}
    stacks = javascript_stacks(root, counted_packages)
    if is_tauri:
        stacks.add("tauri")
    if cargo_manifests:
        stacks.add("rust")
    tree = scanned_tree_of(root)
    if has_swift_project(root, tree):
        stacks.add("swift")
    found_java_stacks, unreadable_build_files = java_stacks(root, tree)
    stacks |= found_java_stacks

    ambiguous = unreadable_manifests(root, {**read_manifests, **dict.fromkeys(unreadable_build_files)})
    readable_cargo_manifests = {path: manifest for path, manifest in cargo_manifests.items() if manifest is not None}
    cargo_candidates = cargo_member_candidates(readable_cargo_manifests)
    ambiguous += unreadable_directories(root, tree, [root, root / "src-tauri", *package_candidates, *cargo_candidates])
    managers = package_manager_candidates(root, package)
    package_manager = managers[0] if len(managers) == 1 else None
    runner = package_manager or "npm"
    if len(managers) > 1:
        ambiguous.append({"kind": "package-manager", "candidates": managers})
    unreadable_workspace = os.path.isfile(root / "pnpm-workspace.yaml") and not workspace_globs
    if unreadable_workspace:
        ambiguous.append({"kind": "pnpm-workspace", "candidates": ["pnpm-workspace.yaml"]})
    scripts = package.get("scripts", {})
    has_only_watch_test = "test" in scripts and "test:run" not in scripts
    if has_only_watch_test:
        ambiguous.append({"kind": "test-script", "candidates": [f"{runner} run test"]})
    counted = {*read_manifests, *existing_manifests(cargo_candidates, "Cargo.toml")}
    nested = nested_manifests(root, counted, tree)
    if nested:
        ambiguous.append({"kind": "nested-manifest", "candidates": nested})
    xcode_projects = [] if "swift" in stacks else xcode_project_paths(root, tree)
    if xcode_projects:
        ambiguous.append({"kind": "nested-xcode-project", "candidates": xcode_projects})

    return {
        "stacks": sorted(stacks),
        "package_manager": package_manager,
        "check_commands": script_commands(scripts, runner) + cargo_commands(root, [path.parent for path in cargo_paths]),
        "ambiguous": ambiguous,
        "github": github_of(root),
    }


def main(argv):
    """<root> を調べた結果を JSON で書き、終了コードを返す（引数・root が無ければ 2、tomllib が無ければ 3）。"""
    has_root = len(argv) == 2 and Path(argv[1]).is_dir()
    if not has_root:
        print("usage: detect.py <root>（root は既にあるディレクトリ）", file=sys.stderr)
        return 2
    if tomllib is None:
        version = ".".join(str(part) for part in sys.version_info[:3])
        print(f"detect.py: Python 3.11 以上が要る（tomllib を読めない。いまは {version}）", file=sys.stderr)
        return 3
    print(json.dumps(detect(Path(argv[1]).resolve()), ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

"""対象リポジトリのスタック・パッケージマネージャ・検査コマンド・曖昧な点・GitHub のリポジトリを調べ、JSON 1 つを標準出力へ書く。

使い方: python3 detect.py <root>
"""

import json
import os
import re
import subprocess
import sys
from pathlib import Path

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
UnscannedDirectories = {"node_modules", "target", ".git", "dist", "build"}


def read_json(path):
    """JSON のファイルを読む。読めなければ空の dict を返す。"""
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}


def pnpm_workspace_globs(root):
    """pnpm-workspace.yaml の `packages:` のブロック形式（`  - '<glob>'`）の glob を返す。"""
    path = root / "pnpm-workspace.yaml"
    if not path.is_file():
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
        elif line.strip():
            inside = False
    return globs


def matching_manifests(root, globs, manifest_name):
    """glob に当たるディレクトリの <manifest_name> を返す。glob の `.` はルート自身。"""
    found = []
    for pattern in globs:
        directories = [root] if pattern in (".", "./") else root.glob(pattern)
        found.extend(directory / manifest_name for directory in directories if (directory / manifest_name).is_file())
    return found


def read_toml(path):
    """TOML のファイルを読む。読めなければ空の dict を返す。"""
    try:
        return tomllib.loads(path.read_text(encoding="utf-8"))
    except (OSError, tomllib.TOMLDecodeError):
        return {}


def cargo_members(root, cargo_roots):
    """Cargo.toml の `workspace.members` の glob に当たる Cargo.toml を返す。"""
    found = []
    for cargo_root in cargo_roots:
        globs = read_toml(cargo_root / "Cargo.toml").get("workspace", {}).get("members", [])
        found.extend(matching_manifests(cargo_root, globs, "Cargo.toml"))
    return found


def all_manifests(root):
    """node_modules などの下を除いて、root の下の package.json と Cargo.toml を返す。"""
    found = []
    for directory, subdirectories, files in os.walk(root):
        subdirectories[:] = [name for name in subdirectories if name not in UnscannedDirectories]
        found.extend(Path(directory) / name for name in files if name in ManifestNames)
    return found


def package_manager_candidates(root):
    """パッケージマネージャの候補を返す。`packageManager` 欄があればその 1 つ、無ければ lockfile から見つかったもの。"""
    declared = read_json(root / "package.json").get("packageManager")
    is_declared = isinstance(declared, str) and declared != ""
    if is_declared:
        return [declared.split("@", 1)[0]]
    return sorted({manager for name, manager in Lockfiles.items() if (root / name).is_file()})


def script_commands(root, package_manager):
    """package.json の検査のスクリプトを `<pm> run <名前>` で並べる（pm が決まらなければ npm）。"""
    scripts = read_json(root / "package.json").get("scripts", {})
    runner = package_manager or "npm"
    return [f"{runner} run {name}" for name in CheckScripts if name in scripts]


def cargo_commands(root, cargo_roots):
    """Cargo のルートごとに fmt・clippy・test の検査コマンドを並べる。"""
    commands = []
    for cargo_root in cargo_roots:
        locked = " --locked" if (cargo_root / "Cargo.lock").is_file() else ""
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


def workspace_members(root):
    """pnpm-workspace.yaml の `packages` と package.json の `workspaces` の glob に当たる package.json を返す。"""
    declared = read_json(root / "package.json").get("workspaces", [])
    package_json_globs = declared if isinstance(declared, list) else []
    return matching_manifests(root, pnpm_workspace_globs(root) + package_json_globs, "package.json")


def cargo_roots_of(root, is_tauri):
    """スタックとして数える Cargo.toml のあるディレクトリ（ルートと、tauri のときの src-tauri）を返す。"""
    roots = [root] if (root / "Cargo.toml").is_file() else []
    has_tauri_crate = is_tauri and (root / "src-tauri" / "Cargo.toml").is_file()
    if has_tauri_crate:
        roots.append(root / "src-tauri")
    return roots


def javascript_stacks(root, members):
    """ルートと workspace の package.json の依存から、JavaScript 側のスタックを返す。package.json が無ければ空。"""
    if not (root / "package.json").is_file():
        return set()
    dependencies = {}
    for path in [root / "package.json", *members]:
        manifest = read_json(path)
        dependencies.update(manifest.get("dependencies", {}))
        dependencies.update(manifest.get("devDependencies", {}))
    is_typescript = (root / "tsconfig.json").is_file() or "typescript" in dependencies
    stacks = {"typescript" if is_typescript else "javascript"}
    if "react" in dependencies:
        stacks.add("react")
    uses_storybook = "storybook" in dependencies or any(name.startswith("@storybook/") for name in dependencies)
    if uses_storybook:
        stacks.add("storybook")
    if any(name.startswith("@tauri-apps/") for name in dependencies):
        stacks.add("tauri")
    return stacks


def nested_manifests(root, members, cargo_roots):
    """スタックの判定に数えなかった package.json と Cargo.toml を、root からの相対パスで返す。"""
    counted = {
        root / "package.json",
        *members,
        *(cargo_root / "Cargo.toml" for cargo_root in cargo_roots),
        *cargo_members(root, cargo_roots),
    }
    return sorted(path.relative_to(root).as_posix() for path in all_manifests(root) if path not in counted)


def detect(root):
    """root を調べた結果を、出力する JSON の形の dict で返す。"""
    is_tauri = (root / "src-tauri" / "tauri.conf.json").is_file()
    members = workspace_members(root)
    cargo_roots = cargo_roots_of(root, is_tauri)
    stacks = javascript_stacks(root, members)
    if is_tauri:
        stacks.add("tauri")
    if cargo_roots:
        stacks.add("rust")

    ambiguous = []
    managers = package_manager_candidates(root)
    package_manager = managers[0] if len(managers) == 1 else None
    if len(managers) > 1:
        ambiguous.append({"kind": "package-manager", "candidates": managers})
    unreadable_workspace = (root / "pnpm-workspace.yaml").is_file() and not pnpm_workspace_globs(root)
    if unreadable_workspace:
        ambiguous.append({"kind": "pnpm-workspace", "candidates": ["pnpm-workspace.yaml"]})
    scripts = read_json(root / "package.json").get("scripts", {})
    has_only_watch_test = "test" in scripts and "test:run" not in scripts
    if has_only_watch_test:
        ambiguous.append({"kind": "test-script", "candidates": [f"{package_manager or 'npm'} run test"]})
    nested = nested_manifests(root, members, cargo_roots)
    if nested:
        ambiguous.append({"kind": "nested-manifest", "candidates": nested})

    return {
        "stacks": sorted(stacks),
        "package_manager": package_manager,
        "check_commands": script_commands(root, package_manager) + cargo_commands(root, cargo_roots),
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

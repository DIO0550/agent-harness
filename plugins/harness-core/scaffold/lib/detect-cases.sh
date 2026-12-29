#!/usr/bin/env bash
#
# `scaffold/detect.py` の判定表。一時ディレクトリにマニフェスト・lockfile・origin を組んで detect.py を当て、
# 出力の JSON の欄が期待どおりかを 1 ケース 1 行で報告する。値は JSON の綴り（区切りの空白なし）で比べる。
#
# 使い方: bash plugins/harness-core/scaffold/lib/detect-cases.sh(agent-harness のリポジトリルートから)
# 出力が `ok` だけなら期待どおり。`NG` が 1 行でも出たら検出が変わっている。
#
# 報告は `hooks/lib/case-table.sh` の `report_case`。JSON の読み取りに python3 を使う。
set -uo pipefail

lib_dir="$(cd "$(dirname "$0")" && pwd)"
source "$lib_dir/../../hooks/lib/case-table.sh" || exit 1
detect="$lib_dir/../detect.py"
work="$(mktemp -d)" || exit 1
trap 'rm -rf "${work:?}"' EXIT

fixture="$work/repo"

# 出力の JSON から 1 つの欄を取り出す。`stacks_if_unambiguous` は ambiguous が空のときだけ stacks を、
# 空でなければ ambiguous を返す（「このスタックで、曖昧な点が無い」を 1 つの値で見るため）。
# `ambiguous_kinds` は ambiguous の kind だけを並べる（候補の並びまでは仕様が決めていない kind に使う）。
projector="$(cat <<'PY'
import json
import sys


def value_of(field, result):
    """detect.py の出力から、判定表が比べる値を 1 つ返す。欄の名前ならその欄を、`ambiguous_kinds` と
    `stacks_if_unambiguous` なら出力に無い、表のために組んだ値を返す。

    @param field 出力の欄の名前、または表のために組む値の名前
    @param result detect.py の出力
    @returns 欄の値、または組んだ値
    @throws KeyError field が出力の欄の名前でも、組む値の名前でもないとき
    """
    if field == "ambiguous_kinds":
        return [item["kind"] for item in result["ambiguous"]]
    if field == "stacks_if_unambiguous":
        return result["stacks"] if result["ambiguous"] == [] else {"ambiguous": result["ambiguous"]}
    return result[field]


print(json.dumps(value_of(sys.argv[1], json.load(sys.stdin)), ensure_ascii=False, separators=(",", ":")))
PY
)"

# 一時のリポジトリを空にして作り直す。どのケースもここから始める。
new_fixture() {
  rm -rf "${fixture:?}"
  mkdir -p "$fixture"
}

# フィクスチャの中にファイルを書く（親のディレクトリも作る）。
#
# @param $1 フィクスチャからの相対パス
# @param $2 中身
put() {
  mkdir -p "$(dirname "$fixture/$1")"
  printf '%s\n' "$2" >"$fixture/$1"
}

# フィクスチャの中に、実行権の付いたシェルスクリプトを書く。
#
# @param $1 フィクスチャからの相対パス
put_executable() {
  put "$1" '#!/bin/sh'
  chmod +x "$fixture/$1"
}

# フィクスチャを git のリポジトリにし、origin を付ける（`-` なら origin を付けない）。
#
# @param $1 origin の URL
with_origin() {
  git -C "$fixture" init -q
  [ "$1" = "-" ] || git -C "$fixture" remote add origin "$1"
}

# detect.py をフィクスチャへ当て、欄を取り出した値を書く。detect.py が 0 以外で終わったら `error(exit=N)`。
#
# @param $1 取り出す欄
# @param $2 detect.py を走らせる python3 の PYTHONPATH（既定は空）
detected() {
  local field="$1" output status
  output="$(PYTHONPATH="${2:-}" python3 "$detect" "$fixture" 2>/dev/null)"
  status=$?
  if [ "$status" -ne 0 ]; then
    printf 'error(exit=%s)' "$status"
    return 0
  fi
  printf '%s' "$output" | python3 -c "$projector" "$field" 2>/dev/null || printf 'error(json)'
}

# 1 ケースを報告する。
#
# @param $1 期待
# @param $2 取り出す欄
# @param $3 ケースの名前
check() {
  report_case "$1" "$(detected "$2")" "$3"
}

cases_before=$cases_reported

new_fixture
check '[]' stacks "マニフェストが無いと stacks は空"

new_fixture
with_origin "https://gitlab.com/o/r.git"
check 'null' github "origin が GitHub 以外なら github は null"

new_fixture
with_origin -
check 'null' github "origin が無ければ github は null"

new_fixture
put package.json '{"devDependencies":{"typescript":"5.0.0"}}'
put node_modules/left-pad/package.json '{"name":"left-pad"}'
check '[]' ambiguous "node_modules の下の package.json は入れ子に数えない"

new_fixture
put Cargo.toml $'[workspace]\nmembers = ["crates/*"]'
put crates/a/Cargo.toml $'[package]\nname = "a"'
check '[]' ambiguous "cargo の workspace.members に当たる Cargo.toml は入れ子に数えない"

new_fixture
put package.json '{}'
put tsconfig.json '{}'
check '["typescript"]' stacks "tsconfig.json があれば typescript"

new_fixture
put package.json '{"devDependencies":{"typescript":"5.0.0"}}'
check '["typescript"]' stacks "devDependencies の typescript だけでも typescript"

new_fixture
put package.json '{"dependencies":{"left-pad":"1.0.0"}}'
check '["javascript"]' stacks "typescript が無ければ javascript"

new_fixture
put package.json '{"dependencies":{"react":"19.0.0"},"devDependencies":{"typescript":"5.0.0"}}'
check '["react","typescript"]' stacks "react の依存で react が足される"

new_fixture
put package.json '{"devDependencies":{"@storybook/react":"8.0.0","typescript":"5.0.0"}}'
check '["storybook","typescript"]' stacks "@storybook/* だけでも storybook"

new_fixture
put Cargo.toml $'[package]\nname = "a"'
check '["rust"]' stacks "ルートの Cargo.toml で rust"

new_fixture
put package.json '{"dependencies":{"react":"19.0.0","@tauri-apps/api":"2.0.0"},"devDependencies":{"typescript":"5.0.0","storybook":"8.0.0"}}'
put pnpm-workspace.yaml $'packages:\n  - \'.\''
put pnpm-lock.yaml "lockfileVersion: '9.0'"
put src-tauri/Cargo.toml $'[package]\nname = "app"'
put src-tauri/tauri.conf.json '{}'
check '["react","rust","storybook","tauri","typescript"]' stacks_if_unambiguous \
  "design-composer の形（src-tauri の Cargo.toml + tauri.conf.json、pnpm の packages が .）は 5 スタックで ambiguous が空"

new_fixture
put package.json '{"name":"root"}'
put pnpm-workspace.yaml $'packages:\n  - \'packages/*\''
put packages/app/package.json '{"dependencies":{"react":"19.0.0"},"devDependencies":{"typescript":"5.0.0"}}'
check '["react","typescript"]' stacks_if_unambiguous "pnpm の packages に当たる package.json の依存を stacks へ足し、入れ子に数えない"

new_fixture
put package.json '{"name":"root"}'
put pnpm-workspace.yaml $'packages:\n\n  - \'packages/*\''
put packages/app/package.json '{"dependencies":{"react":"19.0.0"},"devDependencies":{"typescript":"5.0.0"}}'
check '["react","typescript"]' stacks_if_unambiguous "pnpm の packages の並びは空行で終わらない"

new_fixture
put package.json '{"devDependencies":{"typescript":"5.0.0"}}'
put pnpm-workspace.yaml $'packages:\n  - \'packages/*\'\nonlyBuiltDependencies:\n  - \'tools/*\''
put tools/x/package.json '{"name":"x"}'
check '[{"kind":"nested-manifest","candidates":["tools/x/package.json"]}]' ambiguous "pnpm の packages の並びは次の最上位のキーで終わる"

new_fixture
put package.json '{"devDependencies":{"typescript":"5.0.0"}}'
put tools/x/package.json '{"name":"x"}'
check '[{"kind":"nested-manifest","candidates":["tools/x/package.json"]}]' ambiguous "workspace 外の package.json は nested-manifest"

new_fixture
put src-tauri/Cargo.toml $'[package]\nname = "app"'
check '[{"kind":"nested-manifest","candidates":["src-tauri/Cargo.toml"]}]' ambiguous "tauri.conf.json の無い src-tauri/Cargo.toml は入れ子"

new_fixture
put package.json '{"name":"root"}'
put pnpm-workspace.yaml "packages: ['packages/*']"
check '["pnpm-workspace"]' ambiguous_kinds "pnpm-workspace.yaml の packages をブロック形式で読めなければ ambiguous pnpm-workspace"

new_fixture
put package.json '{"packageManager":"yarn@4.0.0"}'
put pnpm-lock.yaml "lockfileVersion: '9.0'"
check '"yarn"' package_manager "packageManager 欄が lockfile より優先"

new_fixture
put package.json '{}'
put pnpm-lock.yaml "lockfileVersion: '9.0'"
check '"pnpm"' package_manager "lockfile が 1 種類ならそれ"

new_fixture
put package.json '{}'
put package-lock.json '{}'
put yarn.lock '# yarn lockfile v1'
check '["package-manager"]' ambiguous_kinds "欄が無く lockfile が 2 種類なら ambiguous package-manager"

new_fixture
put package.json '{"scripts":{"lint":"oxlint","test:run":"vitest run","typecheck":"tsc -b"}}'
put pnpm-lock.yaml "lockfileVersion: '9.0'"
check '["pnpm run typecheck","pnpm run lint","pnpm run test:run"]' check_commands "typecheck・lint・test:run を pm で並べる"

new_fixture
put package.json '{"scripts":{"test":"vitest"}}'
check '["test-script"]' ambiguous_kinds "test しか無ければ入れず ambiguous test-script"

new_fixture
put Cargo.toml $'[package]\nname = "a"'
put Cargo.lock 'version = 4'
check '["cargo fmt --check","cargo clippy --locked --all-targets -- -D warnings","cargo test --locked"]' check_commands \
  "Cargo.lock があれば clippy と test に --locked"

new_fixture
put Cargo.toml $'[package]\nname = "a"'
check '["cargo fmt --check","cargo clippy --all-targets -- -D warnings","cargo test"]' check_commands \
  "Cargo.lock が無ければ --locked を付けない"

new_fixture
put src-tauri/Cargo.toml $'[package]\nname = "app"'
put src-tauri/tauri.conf.json '{}'
check '["cargo fmt --manifest-path src-tauri/Cargo.toml --check","cargo clippy --manifest-path src-tauri/Cargo.toml --all-targets -- -D warnings","cargo test --manifest-path src-tauri/Cargo.toml"]' check_commands \
  "tauri の rust は --manifest-path src-tauri/Cargo.toml"

new_fixture
put package.json '{"devDependencies":'
check '[{"kind":"unreadable-manifest","path":"package.json"}]' ambiguous "壊れたルートの package.json は ambiguous unreadable-manifest（path 付き）"

new_fixture
put Cargo.toml '[workspace'
check '[{"kind":"unreadable-manifest","path":"Cargo.toml"}]' ambiguous "壊れたルートの Cargo.toml は ambiguous unreadable-manifest（path 付き）"

new_fixture
put package.json '{"name":"root"}'
put pnpm-workspace.yaml $'packages:\n  - \'packages/*\''
put packages/app/package.json '{"dependencies":'
check '[{"kind":"unreadable-manifest","path":"packages/app/package.json"}]' ambiguous \
  "壊れた workspace の package.json は ambiguous unreadable-manifest（path 付き）"

new_fixture
put package.json '{"name":"root","workspaces":["packages/*"]}'
put packages/app/package.json '{"dependencies":{"react":"19.0.0"}}'
check '["javascript","react"]' stacks_if_unambiguous "package.json の workspaces に当たる package.json の依存を stacks へ足し、入れ子に数えない"

new_fixture
put package.json '{"dependencies":{"@tauri-apps/api":"2.0.0"}}'
check '["javascript","tauri"]' stacks "@tauri-apps/* の依存だけでも tauri"

new_fixture
put Cargo.toml $'[package]\nname = "a"'
put target/package/x-0.1.0/Cargo.toml $'[package]\nname = "x"'
check '[]' ambiguous "target の下の Cargo.toml は入れ子に数えない"

new_fixture
with_origin -
put package.json '{"devDependencies":{"typescript":"5.0.0"}}'
put .git/vendored/package.json '{"name":"vendored"}'
check '[]' ambiguous ".git の下の package.json は入れ子に数えない"

new_fixture
with_origin "git@github.com:o/r.git"
check '"o/r"' github "origin の ssh 形から owner/repo"

new_fixture
with_origin "https://github.com/o/r.git"
check '"o/r"' github "origin の https 形（.git 付き）から owner/repo"

new_fixture
put Package.swift '// swift-tools-version:5.9'
check '["swift"]' stacks_if_unambiguous "ルートの Package.swift で swift（ambiguous は空）"

new_fixture
put App.xcodeproj/project.pbxproj '// !$*UTF8*$!'
check '["swift"]' stacks "ルートの *.xcodeproj で swift"

new_fixture
put App.xcworkspace/contents.xcworkspacedata '<Workspace version = "1.0"></Workspace>'
check '["swift"]' stacks "ルートの *.xcworkspace だけでも swift"

new_fixture
put package.json '{"devDependencies":{"typescript":"5.0.0"}}'
put App.xcodeproj '// 通常のファイル'
check '["typescript"]' stacks "ルートの *.xcodeproj という名前の通常のファイルは swift に数えない"

new_fixture
put package.json '{"devDependencies":{"typescript":"5.0.0"}}'
put ios/App.xcodeproj/project.pbxproj '// !$*UTF8*$!'
put Packages/Feature/Package.swift '// swift-tools-version:5.9'
check '["typescript"]' stacks "ルートより下の *.xcodeproj・Package.swift は swift に数えない"

new_fixture
put package.json '{"devDependencies":{"typescript":"5.0.0"}}'
put ios/App.xcodeproj/project.pbxproj '// !$*UTF8*$!'
check '[{"kind":"nested-xcode-project","candidates":["ios/App.xcodeproj"]}]' ambiguous \
  "ルートより下だけに *.xcodeproj があれば ambiguous nested-xcode-project"

new_fixture
put ios/App.xcodeproj/project.xcworkspace/contents.xcworkspacedata '<Workspace version = "1.0"></Workspace>'
put ios/App.xcworkspace/contents.xcworkspacedata '<Workspace version = "1.0"></Workspace>'
check '[{"kind":"nested-xcode-project","candidates":["ios/App.xcodeproj","ios/App.xcworkspace"]}]' ambiguous \
  "*.xcodeproj の中の project.xcworkspace は候補に数えず、隣の *.xcworkspace は数える"

new_fixture
put ios/App.xcworkspace/contents.xcworkspacedata '<Workspace version = "1.0"></Workspace>'
put ios/Alpha/App.xcodeproj/project.pbxproj '// !$*UTF8*$!'
check '[{"kind":"nested-xcode-project","candidates":["ios/Alpha/App.xcodeproj","ios/App.xcworkspace"]}]' ambiguous \
  "nested-xcode-project の候補はパスの順に並ぶ"

new_fixture
put ios/App.xcodeproj/project.pbxproj '// !$*UTF8*$!'
put docs/Sample.xcodeproj '// 通常のファイル'
check '[{"kind":"nested-xcode-project","candidates":["ios/App.xcodeproj"]}]' ambiguous \
  "ルートより下の *.xcodeproj という名前の通常のファイルは候補に数えない"

new_fixture
put Packages/Feature/Package.swift '// swift-tools-version:5.9'
put Packages/Feature/.swiftpm/xcode/package.xcworkspace/contents.xcworkspacedata '<Workspace version = "1.0"></Workspace>'
put Packages/Feature/.build/checkouts/Dep/Dep.xcodeproj/project.pbxproj '// !$*UTF8*$!'
put tools/x/package.json '{"name":"x"}'
check '[{"kind":"nested-manifest","candidates":["tools/x/package.json"]}]' ambiguous \
  "ローカルの SwiftPM パッケージの .swiftpm と .build の下の Xcode プロジェクトは候補に数えない"

new_fixture
put Package.swift '// swift-tools-version:5.9'
put Example/Example.xcodeproj/project.pbxproj '// !$*UTF8*$!'
check '["swift"]' stacks_if_unambiguous "ルートの Package.swift で swift が付いていれば、下の *.xcodeproj を聞かない"

new_fixture
put package.json '{"devDependencies":{"typescript":"5.0.0"}}'
put Package.swift '// swift-tools-version:5.9'
check '["swift","typescript"]' stacks "ルートに package.json と Package.swift があれば typescript と swift の両方"

new_fixture
put package.json '{"devDependencies":{"typescript":"5.0.0"}}'
put Package.swift/README '// 通常のファイル'
check '["typescript"]' stacks "ルートの Package.swift という名前のディレクトリは swift に数えない"

new_fixture
put package.json '{"dependencies":{"aws-cdk-lib":"2.170.0","constructs":"10.0.0"},"devDependencies":{"aws-cdk":"2.170.0","typescript":"5.0.0"}}'
put cdk.json '{"app":"npx ts-node --prefer-ts-exts bin/app.ts"}'
check '["aws-cdk","typescript"]' stacks_if_unambiguous "ルートの package.json の aws-cdk-lib で aws-cdk（ambiguous は空）"

new_fixture
put package.json '{"name":"root"}'
put pnpm-workspace.yaml $'packages:\n  - \'apps/*\'\n  - \'infra\''
put apps/web/package.json '{"dependencies":{"react":"19.0.0"},"devDependencies":{"typescript":"5.0.0"}}'
put infra/package.json '{"dependencies":{"aws-cdk-lib":"2.170.0"},"devDependencies":{"typescript":"5.0.0"}}'
put infra/cdk.json '{"app":"npx ts-node bin/app.ts"}'
check '["aws-cdk","react","typescript"]' stacks_if_unambiguous "workspace の infra パッケージの aws-cdk-lib でも aws-cdk（react と並ぶ）"

new_fixture
put package.json '{"dependencies":{"aws-cdk-lib":"2.170.0"}}'
put cdk.json '{"app":"node bin/app.js"}'
check '["javascript"]' stacks "typescript が無ければ aws-cdk-lib があっても aws-cdk に数えない"

new_fixture
put package.json '{"devDependencies":{"aws-cdk":"2.170.0","typescript":"5.0.0"}}'
put cdk.json '{"app":"npx ts-node bin/app.ts"}'
check '["typescript"]' stacks "CLI の aws-cdk だけで aws-cdk-lib が無ければ aws-cdk に数えない"

new_fixture
put cdk.json '{"app":"python3 app.py"}'
put requirements.txt 'aws-cdk-lib==2.170.0'
check '[]' stacks "package.json が無くルートの cdk.json だけ（Python の CDK）なら aws-cdk に数えない"

new_fixture
put package.json '{"devDependencies":{"typescript":"5.0.0"}}'
put infra/package.json '{"dependencies":{"aws-cdk-lib":"2.170.0"}}'
put infra/cdk.json '{"app":"npx ts-node bin/app.ts"}'
check '["typescript"]' stacks "workspace に入っていない infra/package.json の aws-cdk-lib は aws-cdk に数えない"

new_fixture
put package.json '{"dependencies":{"aws-cdk-lib":"2.170.0","constructs":"10.0.0"},"devDependencies":{"typescript":"5.0.0"}}'
check '["typescript"]' stacks "cdk.json の無い Construct ライブラリは aws-cdk-lib があっても aws-cdk に数えない"

new_fixture
put package.json '{"name":"root","devDependencies":{"typescript":"5.0.0"}}'
put pnpm-workspace.yaml $'packages:\n  - \'constructs\''
put constructs/package.json '{"dependencies":{"aws-cdk-lib":"2.170.0","constructs":"10.0.0"}}'
put tools/cdk.json '{"app":"npx ts-node bin/app.ts"}'
check '["typescript"]' stacks "cdk.json が root と workspace のパッケージのフォルダの外にしか無ければ aws-cdk に数えない"

new_fixture
put package.json '{"name":"root","devDependencies":{"typescript":"5.0.0"}}'
put pnpm-workspace.yaml $'packages:\n  - \'infra\''
put cdk.json '{"app":"npx ts-node infra/bin/app.ts"}'
put infra/package.json '{"dependencies":{"aws-cdk-lib":"2.170.0","constructs":"10.0.0"}}'
check '["aws-cdk","typescript"]' stacks "ルートの cdk.json と workspace の infra パッケージの aws-cdk-lib を合わせて aws-cdk に数える"

new_fixture
put package.json '{"dependencies":{"react":"19.0.0","@tanstack/react-query":"5.90.0"},"devDependencies":{"typescript":"5.0.0"}}'
check '["react","tanstack-query","typescript"]' stacks_if_unambiguous "@tanstack/react-query の依存で tanstack-query が react に重なる（ambiguous は空）"

new_fixture
put package.json '{"name":"root","devDependencies":{"typescript":"5.0.0"}}'
put pnpm-workspace.yaml $'packages:\n  - \'apps/*\''
put apps/web/package.json '{"dependencies":{"react":"19.0.0","@tanstack/react-query":"5.90.0"}}'
check '["react","tanstack-query","typescript"]' stacks "workspace のパッケージの @tanstack/react-query でも tanstack-query"

new_fixture
put package.json '{"dependencies":{"react":"19.0.0","@tanstack/react-table":"8.21.0","@tanstack/react-router":"1.170.0"},"devDependencies":{"typescript":"5.0.0"}}'
check '["react","tanstack-router","tanstack-table","typescript"]' stacks "@tanstack/react-query の無い TanStack の依存（react-table・react-router）は tanstack-query に数えない"

new_fixture
put package.json '{"dependencies":{"vue":"3.5.0","@tanstack/vue-query":"5.90.0"},"devDependencies":{"typescript":"5.0.0"}}'
check '["typescript"]' stacks "React 以外の版（@tanstack/vue-query）は tanstack-query に数えない"

new_fixture
put package.json '{"dependencies":{"react":"18.0.0","react-query":"3.39.0"},"devDependencies":{"typescript":"5.0.0"}}'
check '["react","typescript"]' stacks "改名前の react-query（v3 まで）は tanstack-query に数えない"

new_fixture
put package.json '{"dependencies":{"react":"19.0.0","@tanstack/react-router":"1.172.1"},"devDependencies":{"typescript":"5.0.0"}}'
check '["react","tanstack-router","typescript"]' stacks_if_unambiguous "@tanstack/react-router の依存で tanstack-router が react に重なる（ambiguous は空）"

new_fixture
put package.json '{"name":"root","devDependencies":{"typescript":"5.0.0"}}'
put pnpm-workspace.yaml $'packages:\n  - \'apps/*\''
put apps/web/package.json '{"dependencies":{"react":"19.0.0","@tanstack/react-router":"1.172.1"}}'
check '["react","tanstack-router","typescript"]' stacks "workspace のパッケージの @tanstack/react-router でも tanstack-router"

new_fixture
put package.json '{"dependencies":{"react":"19.0.0","@tanstack/react-router":"1.172.1"}}'
check '["javascript","react","tanstack-router"]' stacks "typescript が無くても @tanstack/react-router があれば tanstack-router"

new_fixture
put package.json '{"dependencies":{"vue":"3.5.0","@tanstack/vue-router":"1.172.1"},"devDependencies":{"typescript":"5.0.0"}}'
check '["typescript"]' stacks "React 以外の版（@tanstack/vue-router）は tanstack-router に数えない"

new_fixture
put package.json '{"dependencies":{"react":"19.0.0","react-router":"7.0.0"},"devDependencies":{"typescript":"5.0.0"}}'
check '["react","typescript"]' stacks "別のライブラリの react-router は tanstack-router に数えない"

new_fixture
put package.json '{"dependencies":{"react":"19.0.0"},"devDependencies":{"@tanstack/react-router-devtools":"1.167.0","typescript":"5.0.0"}}'
check '["react","typescript"]' stacks "@tanstack/react-router の無い開発用の部品（@tanstack/react-router-devtools）は tanstack-router に数えない"

new_fixture
put package.json '{"dependencies":{"react":"19.0.0","@tanstack/react-table":"9.3.8"},"devDependencies":{"typescript":"5.0.0"}}'
check '["react","tanstack-table","typescript"]' stacks_if_unambiguous "@tanstack/react-table の依存で tanstack-table が react に重なる（ambiguous は空）"

new_fixture
put package.json '{"name":"root","devDependencies":{"typescript":"5.0.0"}}'
put pnpm-workspace.yaml $'packages:\n  - \'apps/*\''
put apps/web/package.json '{"dependencies":{"react":"19.0.0","@tanstack/react-table":"9.3.8"}}'
check '["react","tanstack-table","typescript"]' stacks "workspace のパッケージの @tanstack/react-table でも tanstack-table"

new_fixture
put package.json '{"dependencies":{"react":"19.0.0","@tanstack/react-table":"9.3.8"}}'
check '["javascript","react","tanstack-table"]' stacks "typescript が無くても @tanstack/react-table があれば tanstack-table"

new_fixture
put package.json '{"dependencies":{"vue":"3.5.0","@tanstack/vue-table":"9.3.8"},"devDependencies":{"typescript":"5.0.0"}}'
check '["typescript"]' stacks "React 以外の版（@tanstack/vue-table）は tanstack-table に数えない"

new_fixture
put package.json '{"dependencies":{"react":"18.0.0","react-table":"7.8.0"},"devDependencies":{"typescript":"5.0.0"}}'
check '["react","typescript"]' stacks "改名前の react-table（v7 まで）は tanstack-table に数えない"

new_fixture
put package.json '{"dependencies":{"react":"19.0.0"},"devDependencies":{"@tanstack/react-table-devtools":"9.3.8","typescript":"5.0.0"}}'
check '["react","typescript"]' stacks "@tanstack/react-table の無い開発用の部品（@tanstack/react-table-devtools）は tanstack-table に数えない"

new_fixture
put package.json '{"devDependencies":{"@cucumber/cucumber":"13.3.0","typescript":"5.0.0"}}'
check '["cucumber","typescript"]' stacks_if_unambiguous "@cucumber/cucumber の依存で cucumber が typescript に重なる（ambiguous は空）"

new_fixture
put package.json '{"devDependencies":{"@cucumber/cucumber":"13.3.0"}}'
check '["cucumber","javascript"]' stacks "typescript が無くても @cucumber/cucumber があれば cucumber"

new_fixture
put package.json '{"name":"root","devDependencies":{"typescript":"5.0.0"}}'
put pnpm-workspace.yaml $'packages:\n  - \'e2e\''
put e2e/package.json '{"devDependencies":{"@cucumber/cucumber":"13.3.0"}}'
check '["cucumber","typescript"]' stacks "workspace のパッケージの @cucumber/cucumber でも cucumber"

new_fixture
put package.json '{"devDependencies":{"@cucumber/gherkin":"32.0.0","@cucumber/cucumber-expressions":"18.0.0","typescript":"5.0.0"}}'
check '["typescript"]' stacks "@cucumber/cucumber の無い部品（@cucumber/gherkin・@cucumber/cucumber-expressions）は cucumber に数えない"

new_fixture
put package.json '{"devDependencies":{"playwright-bdd":"8.0.0","@badeball/cypress-cucumber-preprocessor":"22.0.0","cypress-cucumber-preprocessor":"4.3.1","typescript":"5.0.0"}}'
check '["typescript"]' stacks "別のランナー（playwright-bdd・@badeball/cypress-cucumber-preprocessor・cypress-cucumber-preprocessor）は cucumber に数えない"

new_fixture
put package.json '{"devDependencies":{"cucumber":"6.0.7","typescript":"5.0.0"}}'
check '["typescript"]' stacks "改名前の cucumber は cucumber に数えない"

new_fixture
put pom.xml '<project><groupId>com.example</groupId><artifactId>app</artifactId></project>'
put src/main/java/com/example/App.java 'package com.example; class App {}'
check '["java"]' stacks_if_unambiguous "ルートの pom.xml と *.java で java（ambiguous は空）"

new_fixture
put build.gradle.kts 'plugins { java }'
put src/main/java/com/example/App.java 'package com.example; class App {}'
check '["java"]' stacks "ルートの build.gradle.kts（Kotlin DSL）と *.java でも java"

new_fixture
put settings.gradle "include 'app'"
put app/build.gradle "plugins { id 'java' }"
put app/src/main/java/com/example/App.java 'package com.example; class App {}'
check '["java"]' stacks "ルートが settings.gradle だけでもサブプロジェクトの *.java で java"

new_fixture
put settings.gradle.kts 'include("app")'
put app/build.gradle.kts 'plugins { java }'
put app/src/main/java/com/example/App.java 'package com.example; class App {}'
check '["java"]' stacks "ルートが settings.gradle.kts だけでもサブプロジェクトの *.java で java"

new_fixture
put package.json '{"devDependencies":{"typescript":"5.0.0"}}'
put pom.xml '<project><artifactId>app</artifactId></project>'
put src/main/java/com/example/App.java 'package com.example; class App {}'
check '["java","typescript"]' stacks "ルートに package.json と pom.xml があれば typescript と java の両方"

new_fixture
put package.json '{"devDependencies":{"typescript":"5.0.0"}}'
put fixtures/java/Sample.java 'class Sample {}'
check '["typescript"]' stacks "ルートに Maven・Gradle のビルドファイルが無ければ *.java があっても java に数えない"

new_fixture
put package.json '{"devDependencies":{"typescript":"5.0.0"}}'
put build.gradle.kts 'plugins { kotlin("jvm") version "2.1.0" }'
put src/main/kotlin/com/example/App.kt 'package com.example'
check '["typescript"]' stacks "ルートの build.gradle.kts があっても *.java が無ければ（Kotlin だけ）java に数えない"

new_fixture
put package.json '{"devDependencies":{"typescript":"5.0.0"}}'
put backend/pom.xml '<project><artifactId>backend</artifactId></project>'
put backend/src/main/java/com/example/App.java 'package com.example; class App {}'
check '["typescript"]' stacks "ルートより下の pom.xml は java に数えない"

new_fixture
put package.json '{"devDependencies":{"typescript":"5.0.0"}}'
put pom.xml/README '// 通常のファイル'
put src/main/java/com/example/App.java 'package com.example; class App {}'
check '["typescript"]' stacks "ルートの pom.xml という名前のディレクトリは java に数えない"

new_fixture
put package.json '{"devDependencies":{"typescript":"5.0.0"}}'
put pom.xml '<project><artifactId>app</artifactId></project>'
put target/generated-sources/com/example/Generated.java 'class Generated {}'
check '["typescript"]' stacks "target の下の *.java だけなら java に数えない"

new_fixture
put package.json '{"devDependencies":{"typescript":"5.0.0"}}'
put build.gradle 'plugins { id "java" }'
put build/generated/sources/annotationProcessor/java/main/com/example/Generated.java 'class Generated {}'
check '["typescript"]' stacks "build の下の生成された *.java だけなら java に数えない"

new_fixture
put settings.gradle "include 'app'"
put app/src/main/java/com/example/App.java 'package com.example; class App {}'
put_executable gradlew
ln -s missing "$fixture/app/build.gradle"
check '[{"kind":"unreadable-manifest","path":"app/build.gradle"}]' ambiguous \
  "java のときに読めないビルドファイル（壊れたシンボリックリンクの app/build.gradle）は ambiguous unreadable-manifest（path 付き）"

new_fixture
put pom.xml '<project><parent><groupId>org.springframework.boot</groupId><artifactId>spring-boot-starter-parent</artifactId></parent></project>'
put src/main/java/com/example/App.java 'package com.example; class App {}'
check '["java","spring-boot"]' stacks_if_unambiguous "pom.xml の org.springframework.boot で java と spring-boot（ambiguous は空）"

new_fixture
put build.gradle.kts 'plugins { java; id("org.springframework.boot") version "3.5.0" }'
put src/main/java/com/example/App.java 'package com.example; class App {}'
check '["java","spring-boot"]' stacks "build.gradle.kts の id(\"org.springframework.boot\") でも spring-boot"

new_fixture
put settings.gradle "include 'app'"
put app/build.gradle "plugins { id 'java'; id 'org.springframework.boot' version '3.5.0' }"
put app/src/main/java/com/example/App.java 'package com.example; class App {}'
check '["java","spring-boot"]' stacks "サブプロジェクトの build.gradle だけが org.springframework.boot を持っていても spring-boot"

new_fixture
put build.gradle 'plugins { id "java"; alias(libs.plugins.spring.boot) }'
put gradle/libs.versions.toml $'[plugins]\nspring-boot = { id = "org.springframework.boot", version = "3.5.0" }'
put src/main/java/com/example/App.java 'package com.example; class App {}'
check '["java","spring-boot"]' stacks "gradle/libs.versions.toml の org.springframework.boot でも spring-boot"

new_fixture
put pom.xml '<project><dependencies><dependency><groupId>org.springframework</groupId><artifactId>spring-context</artifactId></dependency></dependencies></project>'
put src/main/java/com/example/App.java 'package com.example; class App {}'
check '["java"]' stacks "Spring Boot の無い Spring Framework（spring-context）だけなら spring-boot に数えない"

new_fixture
put pom.xml '<project><artifactId>app</artifactId></project>'
put node_modules/some-tool/pom.xml '<project><parent><groupId>org.springframework.boot</groupId></parent></project>'
put src/main/java/com/example/App.java 'package com.example; class App {}'
check '["java"]' stacks "node_modules の下の pom.xml の org.springframework.boot は spring-boot に数えない"

new_fixture
put package.json '{"devDependencies":{"typescript":"5.0.0"}}'
put build.gradle.kts 'plugins { kotlin("jvm"); id("org.springframework.boot") version "3.5.0" }'
put src/main/kotlin/com/example/App.kt 'package com.example'
check '["typescript"]' stacks "*.java の無い Kotlin の Spring Boot は java にも spring-boot にも数えない"

# 権限の無いディレクトリを、sitecustomize で os.scandir・os.stat・os.lstat を差し替えて作る。中を一覧も stat も
# できないのは名前が unreadable のもの、一覧はできて中を stat できないのは unsearchable と src-tauri のもの。
# Python 3.13 の pathlib は import した時点の os.scandir を glob に使うので、差し替える前に import しない。
# chmod 000 にはしない。root で走らせると読めてしまい、読めない状態にならない
mkdir -p "$work/unreadable-directory"
cat >"$work/unreadable-directory/sitecustomize.py" <<'PY'
import os

unlistable_names = {"unreadable", "xcschemes"}
unsearchable_names = {*unlistable_names, "unsearchable", "src-tauri"}
real_scandir = os.scandir
real_stat = os.stat
real_lstat = os.lstat


def scandir(path="."):
    if os.path.basename(os.path.normpath(path)) in unlistable_names:
        raise PermissionError(13, "Permission denied", path)
    return real_scandir(path)


def is_present(path):
    """差し替える前の lstat で見て、path が在れば True を返す。"""
    try:
        real_lstat(path)
    except OSError:
        return False
    return True


def is_inside_unsearchable(path):
    """path の祖先のどれかが、実在する unsearchable_names のディレクトリなら True を返す。

    @param path stat か lstat に渡されたパス、またはファイル記述子
    """
    directory = "" if isinstance(path, int) else os.path.dirname(path)
    while os.path.basename(directory) != "":
        denies_search = os.path.basename(directory) in unsearchable_names and is_present(directory)
        if denies_search:
            return True
        directory = os.path.dirname(directory)
    return False


def stat(path, *args, **kwargs):
    if is_inside_unsearchable(path):
        raise PermissionError(13, "Permission denied", path)
    return real_stat(path, *args, **kwargs)


def lstat(path, *args, **kwargs):
    if is_inside_unsearchable(path):
        raise PermissionError(13, "Permission denied", path)
    return real_lstat(path, *args, **kwargs)


os.scandir = scandir
os.stat = stat
os.lstat = lstat
PY

# 権限の無いディレクトリのある Python で detect.py を当て、ambiguous を書く。0 以外で終わったら `exit=<N> <例外の型>`。
ambiguous_without_permission() {
  local output status
  output="$(PYTHONPATH="$work/unreadable-directory" python3 "$detect" "$fixture" 2>"$work/stderr")"
  status=$?
  if [ "$status" -ne 0 ]; then
    printf 'exit=%s %s' "$status" "$(tail -n 1 "$work/stderr" | cut -d: -f1)"
    return 0
  fi
  printf '%s' "$output" | python3 -c "$projector" ambiguous
}

new_fixture
put data/unreadable/package.json '{"name":"unreadable"}'
put tools/x/package.json '{"name":"x"}'
report_case '[{"kind":"unreadable-directory","path":"data/unreadable"},{"kind":"nested-manifest","candidates":["tools/x/package.json"]}]' \
  "$(detected ambiguous "$work/unreadable-directory")" \
  "読めないディレクトリは ambiguous unreadable-directory（path 付き）で、読める所の入れ子も出る"

new_fixture
put data/unreadable/package.json '{"name":"unreadable"}'
put node_modules/unreadable/package.json '{"name":"left-pad"}'
report_case '[{"kind":"unreadable-directory","path":"data/unreadable"}]' \
  "$(detected ambiguous "$work/unreadable-directory")" \
  "node_modules の下の読めないディレクトリは unreadable-directory に数えない"

new_fixture
mkdir -p "$fixture/b/unreadable" "$fixture/a/unreadable" "$fixture/c/unreadable"
report_case '[{"kind":"unreadable-directory","path":"a/unreadable"},{"kind":"unreadable-directory","path":"b/unreadable"},{"kind":"unreadable-directory","path":"c/unreadable"}]' \
  "$(detected ambiguous "$work/unreadable-directory")" "読めないディレクトリが複数あれば、すべてを path の順に出す"

fixture="$work/unreadable"
new_fixture
report_case '[{"kind":"unreadable-directory","path":"."}]' \
  "$(ambiguous_without_permission)" "ルート自身を読めなければ path は ."

fixture="$work/unsearchable"
new_fixture
report_case '[{"kind":"unreadable-directory","path":"."}]' \
  "$(ambiguous_without_permission)" "ルート自身が一覧だけできれば path は ."
fixture="$work/repo"

new_fixture
put package.json '{"workspaces":["packages/*"]}'
put packages/unreadable/package.json '{}'
put tools/x/package.json '{}'
report_case '[{"kind":"unreadable-directory","path":"packages/unreadable"},{"kind":"nested-manifest","candidates":["tools/x/package.json"]}]' \
  "$(ambiguous_without_permission)" "package.json の workspaces が読めないディレクトリに当たれば unreadable-directory で、読める所の入れ子も出る"

new_fixture
put package.json '{}'
put pnpm-workspace.yaml $'packages:\n  - \'packages/*\''
put packages/unreadable/package.json '{}'
report_case '[{"kind":"unreadable-directory","path":"packages/unreadable"}]' \
  "$(ambiguous_without_permission)" "pnpm-workspace.yaml の packages が読めないディレクトリに当たれば unreadable-directory"

new_fixture
put Cargo.toml $'[workspace]\nmembers = ["crates/*"]'
put crates/unsearchable/Cargo.toml '[package]'
report_case '[{"kind":"unreadable-directory","path":"crates/unsearchable"},{"kind":"nested-manifest","candidates":["crates/unsearchable/Cargo.toml"]}]' \
  "$(ambiguous_without_permission)" "Cargo の workspace.members が一覧だけできるディレクトリに当たれば unreadable-directory"

new_fixture
put package.json '{}'
put src-tauri/tauri.conf.json '{}'
report_case '[{"kind":"unreadable-directory","path":"src-tauri"}]' \
  "$(ambiguous_without_permission)" "src-tauri が一覧だけできれば unreadable-directory"

new_fixture
put package.json '{"workspaces":["build/*"]}'
put build/unreadable/package.json '{}'
report_case '[{"kind":"unreadable-directory","path":"build/unreadable"}]' \
  "$(ambiguous_without_permission)" "走査しない build の下でも、workspaces が当たった読めないディレクトリは unreadable-directory"

new_fixture
put package.json '{"workspaces":["build/unreadable/*"]}'
put build/unreadable/app/package.json '{}'
report_case '[{"kind":"unreadable-directory","path":"build/unreadable"}]' \
  "$(ambiguous_without_permission)" "workspaces の glob の親を読めなければ、走査しない build の下でも親を unreadable-directory に出す"

new_fixture
put package.json '{"workspaces":["unreadable/foo/bar"]}'
put unreadable/foo/bar/package.json '{}'
report_case '[{"kind":"unreadable-directory","path":"unreadable"}]' \
  "$(ambiguous_without_permission)" "workspaces の途中のディレクトリを読めなければ、拒んでいるディレクトリだけを出す"

new_fixture
put Cargo.toml $'[workspace]\nmembers = ["crates/*"]'
mkdir -p "$fixture/crates/a"
ln -s missing "$fixture/crates/a/Cargo.toml"
check '[{"kind":"nested-manifest","candidates":["crates/a/Cargo.toml"]}]' ambiguous \
  "workspace.members に当たるリンク切れの Cargo.toml は nested-manifest に出る"

new_fixture
put package.json '{"workspaces":["packages/*"]}'
mkdir -p "$fixture/packages/a"
ln -s missing "$fixture/packages/a/package.json"
check '[{"kind":"nested-manifest","candidates":["packages/a/package.json"]}]' ambiguous \
  "workspaces に当たるリンク切れの package.json は nested-manifest に出る"

# SwiftPM・Maven・Gradle の検査コマンドと、wrapper について聞くこと

new_fixture
put Package.swift '// swift-tools-version:5.9'
check '["swift build","swift test"]' check_commands "ルートの Package.swift があれば swift build と swift test"

new_fixture
put App.xcodeproj/project.pbxproj '// !$*UTF8*$!'
put Packages/Feature/Package.swift '// swift-tools-version:5.9'
check '[]' check_commands "Package.swift がルートより下だけなら swift の検査コマンドを出さない"

new_fixture
put pom.xml '<project/>'
put src/App.java 'class App {}'
check '["mvn -B verify"]' check_commands "ルートの pom.xml があり mvnw が無ければ mvn -B verify"

new_fixture
put pom.xml '<project/>'
put src/App.java 'class App {}'
put_executable mvnw
check '["./mvnw -B verify"]' check_commands "ルートに mvnw があれば Maven を ./mvnw で走らせる"

new_fixture
put settings.gradle.kts 'include("app")'
put app/src/App.java 'class App {}'
put_executable gradlew
check '["./gradlew check"]' check_commands "ルートが settings.gradle.kts だけでも gradlew があれば ./gradlew check"

new_fixture
put pom.xml '<project/>'
put build.gradle 'plugins { id "java" }'
put src/App.java 'class App {}'
put_executable gradlew
check '["mvn -B verify","./gradlew check"]' check_commands "pom.xml と build.gradle の両方があれば Maven・Gradle の順に両方の検査コマンドを出す"

new_fixture
put build.gradle.kts 'plugins { kotlin("jvm") }'
put_executable gradlew
check '[]' check_commands "*.java が無ければ（Kotlin だけ）gradlew があっても検査コマンドを出さない"

new_fixture
put build.gradle 'plugins { id "java" }'
put src/App.java 'class App {}'
check '[{"kind":"gradle-wrapper","candidates":["gradle check"]}]' ambiguous "Gradle のルートに gradlew が無ければ ambiguous gradle-wrapper"

new_fixture
put build.gradle 'plugins { id "java" }'
put src/App.java 'class App {}'
check '[]' check_commands "Gradle のルートに gradlew が無ければ検査コマンドを出さない"

# ルートに Maven と Gradle の両方があり、mvnw と gradlew が実行できるフィクスチャを作る。
new_wrapper_fixture() {
  new_fixture
  put pom.xml '<project/>'
  put build.gradle 'plugins { id "java" }'
  put src/App.java 'class App {}'
  put_executable mvnw
  put_executable gradlew
}

# フィクスチャを git のリポジトリにし、mvnw と gradlew を実行権付き（index の mode が 100755）で追跡する。
track_wrappers() {
  fixture_git "$fixture" init -q
  fixture_git "$fixture" add mvnw gradlew
  fixture_git "$fixture" update-index --chmod=+x mvnw gradlew
}

new_wrapper_fixture
chmod -x "$fixture/gradlew"
check '[{"kind":"unexecutable-wrapper","candidates":["gradlew"]}]' ambiguous \
  "git のリポジトリでなく、gradlew だけに実行権が無ければ ambiguous unexecutable-wrapper に gradlew だけを出す"

new_wrapper_fixture
chmod -x "$fixture/mvnw"
check '[{"kind":"unexecutable-wrapper","candidates":["mvnw"]}]' ambiguous \
  "git のリポジトリでなく、mvnw だけに実行権が無ければ ambiguous unexecutable-wrapper に mvnw だけを出す"

new_wrapper_fixture
track_wrappers
fixture_git "$fixture" update-index --chmod=-x mvnw
check '[{"kind":"unexecutable-wrapper","candidates":["mvnw"]}]' ambiguous \
  "作業ツリーでは実行できても、git の index が 100644 の wrapper は unexecutable-wrapper に出す"

new_wrapper_fixture
track_wrappers
chmod -x "$fixture/mvnw"
check '[{"kind":"unexecutable-wrapper","candidates":["mvnw"]}]' ambiguous \
  "git の index が 100755 でも、作業ツリーに実行権の無い wrapper は unexecutable-wrapper に出す"

new_fixture
put build.gradle.kts 'plugins { kotlin("jvm") }'
check '[]' ambiguous "*.java が無ければ（Kotlin だけ）gradlew が無くても wrapper について聞かない"

other_git_tree="$work/other-git-tree"
mkdir -p "$other_git_tree"
fixture_git "$other_git_tree" init -q
fixture_git "$other_git_tree" remote add origin "https://github.com/other/repo.git"
new_fixture
with_origin "https://github.com/o/r.git"
report_case '"o/r"' "$(GIT_DIR="$other_git_tree/.git" detected github)" \
  "GIT_DIR が別のリポジトリを指していても、github は対象のリポジトリの origin から取る"

mkdir -p "$work/no-git"
new_fixture
with_origin "https://github.com/o/r.git"
report_case 'null' "$(PATH="$(path_without git "$work/no-git")" detected github)" "git が無ければ github は null"

# Xcode の共有スキーム

new_fixture
put 'App.xcodeproj/xcshareddata/xcschemes/My App.xcscheme' '<Scheme/>'
put App.xcodeproj/xcshareddata/xcschemes/Core.xcscheme '<Scheme/>'
put App.xcodeproj/xcshareddata/xcschemes/.DS_Store ''
put App.xcodeproj/xcuserdata/me.xcuserdatad/xcschemes/Private.xcscheme '<Scheme/>'
check '[{"kind":"xcode-scheme","candidates":[{"path":"App.xcodeproj","schemes":["Core","My App"]}]}]' ambiguous \
  "ルートに *.xcodeproj があれば、共有スキームだけを名前の順に並べて ambiguous xcode-scheme"

new_fixture
put App.xcodeproj/project.pbxproj '// !$*UTF8*$!'
check '[{"kind":"xcode-scheme","candidates":[{"path":"App.xcodeproj","schemes":[]}]}]' ambiguous \
  "共有スキームが無くても、schemes を空にして xcode-scheme に出す"

new_fixture
put App.xcworkspace/xcshareddata/xcschemes/All.xcscheme '<Scheme/>'
put App.xcodeproj/xcshareddata/xcschemes/App.xcscheme '<Scheme/>'
put Pods/Pods.xcodeproj/project.pbxproj '// !$*UTF8*$!'
check '[{"kind":"xcode-scheme","candidates":[{"path":"App.xcodeproj","schemes":["App"]},{"path":"App.xcworkspace","schemes":["All"]},{"path":"Pods/Pods.xcodeproj","schemes":[]}]}]' ambiguous \
  "workspace と project が並べば（CocoaPods）、どちらも置かれたスキームとともにパスの順に出す"

new_fixture
put App.xcworkspace/contents.xcworkspacedata '<Workspace version = "1.0"></Workspace>'
put App/App.xcodeproj/xcshareddata/xcschemes/App.xcscheme '<Scheme/>'
check '[{"kind":"xcode-scheme","candidates":[{"path":"App.xcworkspace","schemes":[]},{"path":"App/App.xcodeproj","schemes":["App"]}]}]' ambiguous \
  "ルートの workspace が下の project を束ねていれば、下の project のスキームも候補に出す"

new_fixture
put ios/App.xcodeproj/xcshareddata/xcschemes/App.xcscheme '<Scheme/>'
check '["nested-xcode-project"]' ambiguous_kinds "Xcode プロジェクトがルートより下だけなら xcode-scheme を出さない"

new_fixture
put Package.swift '// swift-tools-version:5.9'
put App.xcodeproj/project.pbxproj '// !$*UTF8*$!'
check '["xcode-scheme"]' ambiguous_kinds "ルートに Package.swift があっても、ルートの *.xcodeproj のスキームは聞く"

new_fixture
put Package.swift '// swift-tools-version:5.9'
put App.xcodeproj/project.pbxproj '// !$*UTF8*$!'
check '["swift build","swift test"]' check_commands "ルートに Package.swift と *.xcodeproj があれば、検査コマンドは swift の 2 つだけ"

new_fixture
put App.xcodeproj/xcshareddata/xcschemes/App.xcscheme '<Scheme/>'
put App/App.xcodeproj/xcshareddata/xcschemes/App.xcscheme '<Scheme/>'
report_case '["unreadable-directory","unreadable-directory","xcode-scheme"]' \
  "$(ambiguous_without_permission | python3 -c 'import json,sys; print(json.dumps([item["kind"] for item in json.load(sys.stdin)], separators=(",", ":")))' 2>/dev/null || printf 'error(json)')" \
  "共有スキームの置き場を読めなければ、schemes を空で出すだけにせず unreadable-directory にも出す"

# tomllib を import できない Python を、sitecustomize で sys.modules["tomllib"] を None にして作る
new_fixture
mkdir -p "$work/no-tomllib"
printf '%s\n' 'import sys' 'sys.modules["tomllib"] = None' >"$work/no-tomllib/sitecustomize.py"
no_tomllib_output="$(PYTHONPATH="$work/no-tomllib" python3 "$detect" "$fixture" 2>/dev/null)"
no_tomllib_status=$?
no_tomllib_got="exit=$no_tomllib_status"
stdout_written_on_exit_3=$([ "$no_tomllib_status" -eq 3 ] && [ -n "$no_tomllib_output" ] && echo yes)
[ -z "$stdout_written_on_exit_3" ] || no_tomllib_got="${no_tomllib_got}(stdout あり)"
report_case "exit=3" "$no_tomllib_got" "tomllib が無ければ exit 3"

report_cases_ran detect "$cases_before"

exit "$cases_failed"

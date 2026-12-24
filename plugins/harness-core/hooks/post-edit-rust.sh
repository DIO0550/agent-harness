#!/usr/bin/env bash
#
# Rust のファイルを Edit / Write / MultiEdit した後に、そのファイルの crate へ cargo fmt をかけ、cargo clippy の診断を返す
# PostToolUse フック(matcher: Edit|Write|MultiEdit)。
#
# 入力は標準入力の JSON の `tool_input.file_path` と、環境変数 `CLAUDE_PROJECT_DIR`。
#
# 終了コード:
#   0  何もしなかった、または fmt と clippy が通った(何も出さない)
#   2  fmt か clippy の診断を標準エラー出力に出した
#
# crate は、編集したファイルから上へ `CLAUDE_PROJECT_DIR` まで辿って最も近い Cargo.toml のディレクトリ。次のどれかに当たれば
# 何もしない: jq か cargo が無い・`CLAUDE_PROJECT_DIR` が空・`file_path` が無い / `.rs` でない / 実在しない /
# `CLAUDE_PROJECT_DIR` の外にある・Cargo.toml が見つからない・最も近い Cargo.toml が virtual manifest である。
#
# fmt は crate 全体にかけ、失敗したら clippy は走らせない。clippy は `--all-targets -- -D warnings` で走らせ、workspace の根に
# Cargo.lock があれば `--locked`、無ければ `--offline` を付ける(rules/process/dependencies.md「検査と CI では lockfile のとおりに
# 入れ、解決し直さない」)。clippy や rustfmt の component が無いときも特別扱いせず、cargo のエラーをそのまま返す。
#
# cargo はどれも crate のディレクトリを作業ディレクトリにして走らせる。要るのは clippy で、cargo は `.cargo/config.toml`(rustflags
# など)を作業ディレクトリから上へ探すので、`--manifest-path` だけでは crate 側の設定が効かない。metadata と fmt は揃えて同じにしている。
set -uo pipefail

command -v jq >/dev/null 2>&1 || exit 0
command -v cargo >/dev/null 2>&1 || exit 0
project_dir="${CLAUDE_PROJECT_DIR:-}"
while [[ "$project_dir" == */ ]]; do project_dir="${project_dir%/}"; done
[ -n "$project_dir" ] || exit 0

file_path="$(jq -r '.tool_input.file_path // empty' 2>/dev/null)"
[[ "$file_path" == *.rs ]] || exit 0
# CLAUDE_PROJECT_DIR は絶対パスなので、相対の file_path もこの前方一致で外れる(block-parent-session-edit.sh と同じ判定)。
[[ "$file_path" == "$project_dir"/* ]] || exit 0
[ -f "$file_path" ] || exit 0

crate_dir="$(dirname "$file_path")"
# 等しさではなく前方一致で止める。綴りが project_dir と揃わないパスでも外へ出ず、`/` で回り続けない。
while [ ! -f "$crate_dir/Cargo.toml" ]; do
  [[ "$crate_dir" == "$project_dir"/* ]] || exit 0
  crate_dir="$(dirname "$crate_dir")"
done
# cargo metadata の manifest_path は実パスなので、シンボリックリンクを通ったパスのままだと virtual manifest に見えて黙って通る。
crate_dir="$(cd "$crate_dir" && pwd -P)" || exit 0
manifest="$crate_dir/Cargo.toml"

# metadata が失敗する(Cargo.toml が読めない)ときは判定を飛ばし、cargo fmt の失敗として診断を返す。黙って通さない。
metadata="$(cd "$crate_dir" && cargo metadata --no-deps --format-version 1 2>/dev/null)"
workspace_root=""
if [ -n "$metadata" ]; then
  jq -e --arg manifest "$manifest" 'any(.packages[]; .manifest_path == $manifest)' <<<"$metadata" >/dev/null || exit 0
  workspace_root="$(jq -r '.workspace_root' <<<"$metadata")"
fi

if ! fmt_output="$(cd "$crate_dir" && cargo fmt --manifest-path "$manifest" 2>&1)"; then
  { echo "post-edit-rust: cargo fmt が失敗しました（${file_path}）"; printf '%s\n' "$fmt_output"; } >&2
  exit 2
fi

has_lockfile=false
[ -n "$workspace_root" ] && [ -f "$workspace_root/Cargo.lock" ] && has_lockfile=true
resolution=(--offline)
[ "$has_lockfile" = true ] && resolution=(--locked)
if ! clippy_output="$(cd "$crate_dir" && cargo clippy --quiet --manifest-path "$manifest" "${resolution[@]}" --all-targets -- -D warnings 2>&1)"; then
  { echo "post-edit-rust: cargo clippy が通りませんでした（${file_path}）"; printf '%s\n' "$clippy_output"; } >&2
  exit 2
fi
exit 0

#!/usr/bin/env bash
# Symlink every plugin in this repo into DMS's plugin folder (named by its plugin.json id), then rescan.
set -euo pipefail
repo="$(cd "$(dirname "$0")" && pwd)"
dest="${XDG_CONFIG_HOME:-$HOME/.config}/DankMaterialShell/plugins"
mkdir -p "$dest"
for manifest in "$repo"/*/plugin.json; do
    dir="$(dirname "$manifest")"
    id="$(jq -r .id "$manifest")"
    target="$dest/$id"
    if [ -e "$target" ] && [ ! -L "$target" ]; then
        echo "skip $id: $target exists and is not a symlink" >&2
        continue
    fi
    ln -sfn "$dir" "$target"
    echo "linked $id -> $dir"
done
dms ipc call plugin-scan scan >/dev/null 2>&1 || true

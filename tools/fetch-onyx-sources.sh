#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOCK_FILE="$ROOT_DIR/config/onyx-sources.lock"
ONYX_ROOT="${AKAOS_ONYX_SOURCE_ROOT:-$ROOT_DIR/onyx}"
EXPECTED=(
    onyx-toolkit onyx-framework onyx-core onyx-compositor
    filemanager icons wallpapers settings terminal text-editor
    calculator calendar system-monitor video-player preview qt-plugins
)

have_all=1
for comp in "${EXPECTED[@]}"; do
    if [[ ! -d "$ONYX_ROOT/$comp" ]]; then
        have_all=0
        break
    fi
done

if [[ "$have_all" -eq 1 && "${1:-}" != "--force" ]]; then
    echo "Onyx sources present at $ONYX_ROOT (use --force to re-sync from lock)"
    exit 0
fi

repo_url="$(awk '$1 == "onyx" { print $3; exit }' "$LOCK_FILE")"
repo_sha="$(awk '$1 == "onyx" { print $2; exit }' "$LOCK_FILE")"
if [[ -z "$repo_url" || -z "$repo_sha" ]]; then
    echo "Invalid $LOCK_FILE: missing pinned onyx repository URL or commit" >&2
    exit 1
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

echo "Fetching Onyx desktop sources ($repo_sha) from $repo_url..."
git init -q "$tmp/onyx"
git -C "$tmp/onyx" remote add origin "$repo_url"
git -C "$tmp/onyx" fetch --depth 1 origin "$repo_sha"
git -C "$tmp/onyx" checkout -q FETCH_HEAD

mkdir -p "$ONYX_ROOT"
for comp in "${EXPECTED[@]}"; do
    [[ -d "$tmp/onyx/$comp" ]] || {
        echo "Fetched Onyx commit $repo_sha is missing component $comp" >&2
        exit 1
    }
    rm -rf "$ONYX_ROOT/$comp"
    cp -a "$tmp/onyx/$comp" "$ONYX_ROOT/$comp"
done
for extra in README.md LICENSE .gitignore; do
    if [[ -e "$tmp/onyx/$extra" && ! -e "$ONYX_ROOT/$extra" ]]; then
        cp -a "$tmp/onyx/$extra" "$ONYX_ROOT/$extra"
    fi
done

echo "Onyx sources synchronized to $ONYX_ROOT ($repo_sha)"

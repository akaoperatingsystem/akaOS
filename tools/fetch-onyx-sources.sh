#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOCK_FILE="$ROOT_DIR/config/onyx-sources.lock"
SOURCE_ROOT="$ROOT_DIR/build/upstream-source/cutefish"

mkdir -p "$SOURCE_ROOT"

while read -r repo revision; do
    [[ -z "$repo" || "$repo" == \#* ]] && continue
    if [[ ! "$repo" =~ ^[a-z0-9][a-z0-9-]*$ || ! "$revision" =~ ^[0-9a-f]{40}$ ]]; then
        echo "Invalid Onyx source entry: $repo $revision" >&2
        exit 2
    fi
    destination="$SOURCE_ROOT/$repo"
    url="https://github.com/cutefishos/$repo.git"
    if [[ -d "$destination/.git" ]]; then
        origin="$(git -C "$destination" remote get-url origin)"
        if [[ "$origin" != "$url" ]]; then
            echo "Refusing unexpected origin for $repo: $origin" >&2
            exit 2
        fi
        git -C "$destination" fetch --depth 1 origin "$revision"
        git -C "$destination" checkout --detach "$revision"
    else
        if [[ -e "$destination" ]]; then
            echo "Refusing to overwrite non-repository path: $destination" >&2
            exit 2
        fi
        git clone --no-checkout "$url" "$destination"
        git -C "$destination" fetch --depth 1 origin "$revision"
        git -C "$destination" checkout --detach "$revision"
    fi
    actual="$(git -C "$destination" rev-parse HEAD)"
    if [[ "$actual" != "$revision" ]]; then
        echo "Revision mismatch for $repo: $actual != $revision" >&2
        exit 2
    fi
    echo "Onyx source ready: $repo $revision"
done < "$LOCK_FILE"

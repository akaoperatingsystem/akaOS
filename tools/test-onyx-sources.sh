#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOCK="$ROOT_DIR/config/onyx-sources.lock"
SOURCE_ROOT="$ROOT_DIR/build/upstream-source/cutefish"
EXPECTED=(cutefish-toolkit cutefish-framework cutefish-core cutefish-compositor filemanager icons wallpapers settings terminal text-editor calculator calendar system-monitor video-player preview qt-plugins)

mapfile -t actual < <(awk 'NF && $1 !~ /^#/ {print $1}' "$LOCK" | LC_ALL=C sort)
mapfile -t expected < <(printf '%s\n' "${EXPECTED[@]}" | LC_ALL=C sort)
[[ "${actual[*]}" == "${expected[*]}" ]] || {
    echo "Onyx source whitelist mismatch" >&2
    printf 'Expected: %s\n' "${expected[*]}" >&2
    printf 'Actual:   %s\n' "${actual[*]}" >&2
    exit 1
}

while read -r repo revision; do
    [[ -z "$repo" || "$repo" == \#* ]] && continue
    destination="$SOURCE_ROOT/$repo"
    [[ -d "$destination/.git" ]] || { echo "Missing Onyx checkout: $repo" >&2; exit 1; }
    [[ "$(git -C "$destination" remote get-url origin)" == "https://github.com/cutefishos/$repo.git" ]] || {
        echo "Unexpected Onyx origin: $repo" >&2
        exit 1
    }
    [[ "$(git -C "$destination" rev-parse HEAD)" == "$revision" ]] || {
        echo "Onyx revision mismatch: $repo" >&2
        exit 1
    }
done < "$LOCK"

[[ ! -e "$SOURCE_ROOT/cutefish-computer-use" ]] || {
    echo "Forbidden cutefish-computer-use checkout is present" >&2
    exit 1
}
echo "Onyx source lock passed: exactly 16 approved repositories at pinned revisions"

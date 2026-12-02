#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOCK="$ROOT_DIR/config/onyx-sources.lock"
SOURCE_ROOT="${AKAOS_ONYX_SOURCE_ROOT:-$ROOT_DIR/onyx}"
EXPECTED=(
    onyx-toolkit onyx-framework onyx-core onyx-compositor
    filemanager icons wallpapers settings terminal text-editor
    calculator calendar system-monitor video-player preview qt-plugins
)

[[ -f "$LOCK" ]] || { echo "Missing $LOCK" >&2; exit 1; }
onyx_url="$(awk '$1 == "onyx" { print $3; exit }' "$LOCK")"
onyx_sha="$(awk '$1 == "onyx" { print $2; exit }' "$LOCK")"
[[ "$onyx_url" == "https://github.com/akaoperatingsystem/onyx.git" ]] || {
    echo "Unexpected Onyx upstream repository URL in $LOCK: $onyx_url" >&2
    exit 1
}
[[ "$onyx_sha" =~ ^[0-9a-f]{40}$ ]] || {
    echo "Invalid pinned commit SHA in $LOCK: $onyx_sha" >&2
    exit 1
}
! grep -qiE 'cutefish|hellodesktop' "$LOCK" "$ROOT_DIR/tools/fetch-onyx-sources.sh" || {
    echo "Forbidden legacy upstream reference in Onyx source manifest/fetcher" >&2
    exit 1
}

mapfile -t actual < <(awk '$1 == "component" { print $2 }' "$LOCK" | LC_ALL=C sort)
mapfile -t expected < <(printf '%s\n' "${EXPECTED[@]}" | LC_ALL=C sort)
[[ "${actual[*]}" == "${expected[*]}" ]] || {
    echo "Onyx component manifest mismatch in $LOCK" >&2
    printf 'Expected: %s\n' "${expected[*]}" >&2
    printf 'Actual:   %s\n' "${actual[*]}" >&2
    exit 1
}

for comp in "${EXPECTED[@]}"; do
    destination="$SOURCE_ROOT/$comp"
    [[ -d "$destination" ]] || { echo "Missing Onyx component directory: $destination" >&2; exit 1; }
    [[ ! -e "$destination/.git" ]] || { echo "Nested .git metadata in $destination" >&2; exit 1; }
done

[[ ! -e "$ROOT_DIR/build/upstream-source/cutefish" ]] || {
    echo "Legacy build/upstream-source/cutefish directory is still present" >&2
    exit 1
}

echo "Onyx source lock passed: 16 approved components from $onyx_url @ $onyx_sha"

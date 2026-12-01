#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEPS_ROOT="${1:-$ROOT_DIR/build/onyx-dependencies}"
MINISIGN="$DEPS_ROOT/host-tools/minisign"

if [[ ! -x "$MINISIGN" ]]; then
    work="$DEPS_ROOT/host-tools"
    mkdir -p "$work"
    archive="$(find "$work" -maxdepth 1 -name 'minisign_*.deb' -print -quit)"
    if [[ -z "$archive" ]]; then
        download="$(mktemp -d)"
        trap 'rm -rf "$download"' EXIT
        (
            cd "$download"
            apt-get download minisign >/dev/null
        )
        archive="$(find "$download" -maxdepth 1 -name 'minisign_*.deb' -print -quit)"
        dpkg-deb -x "$archive" "$work/package"
    fi
    install -m 0755 "$work/package/usr/bin/minisign" "$MINISIGN"
fi

verify() {
    local file="$1"
    local key="$2"
    "$MINISIGN" -Vm "$file" -P "$key" >/dev/null
}

zig="$DEPS_ROOT/zig-x86_64-linux-0.17.1.tar.xz"
verify "$zig" RWSGOq2NVecA2UPNdBUZykf1CCb147pkmdtYxgb3Ti+JO/wCYvhbAb/U
for file in libghostty-vt-1.0.1.tar.gz libghostty-vt-1.0.1-deps.tar.gz; do
    verify "$DEPS_ROOT/$file" RWQlAjJC23149WL2sEpT/l0QKy7hMIFhYdQOFy0Z7z7PbneUgvlsnYcV
done
printf '%s\n' verified > "$DEPS_ROOT/.publisher-verified"
echo "Onyx Zig and libghostty-vt publisher signatures verified."

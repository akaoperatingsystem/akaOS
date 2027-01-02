#!/usr/bin/env bash
set -Eeuo pipefail
export LC_ALL=C

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
DEPS_ROOT="$BUILD_DIR/onyx-dependencies/ghostty-vt"
SOURCE_ARCHIVE="$DEPS_ROOT/libghostty-vt-1.0.1"
ZIG="$DEPS_ROOT/zig-x86_64-linux-0.17.1/zig"
WORKROOT="${AKAOS_GHOSTTY_WORKROOT:-$HOME/.cache/akaos/ghostty-vt}"
SOURCE="$WORKROOT/source"
PREFIX="$WORKROOT/install"
SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
JOBS="${AKAOS_GHOSTTY_JOBS:-4}"

for tool in curl tar patch sha256sum python3 llvm-nm llvm-readelf llvm-strip install; do
    command -v "$tool" >/dev/null 2>&1 || { echo "Missing ghostty build tool: $tool" >&2; exit 2; }
done
[[ -x "$ZIG" ]] || { echo "Zig 0.17.1 is missing; run tools/fetch-onyx-dependencies.sh" >&2; exit 2; }
[[ "$(cat "$DEPS_ROOT/.publisher-verified" 2>/dev/null || true)" == verified ]] || {
    echo "Ghostty publisher signatures are not verified" >&2
    exit 2
}
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || { echo "AKAOS_GHOSTTY_JOBS must be positive" >&2; exit 2; }

mkdir -p "$WORKROOT"
PATCH_SHA="$(sha256sum "$ROOT_DIR/tools/ghostty-akaos.patch" | awk '{print $1}')"
if [[ ! -f "$SOURCE/build.zig" || "$(cat "$WORKROOT/.patch.sha256" 2>/dev/null || true)" != "$PATCH_SHA" ]]; then
    rm -rf "$SOURCE"
    cp -a "$SOURCE_ARCHIVE" "$SOURCE"
fi
if ! patch --dry-run --reverse -p1 -d "$SOURCE" < "$ROOT_DIR/tools/ghostty-akaos.patch" >/dev/null 2>&1; then
    patch --batch --forward -p1 -d "$SOURCE" < "$ROOT_DIR/tools/ghostty-akaos.patch"
fi
printf '%s\n' "$PATCH_SHA" > "$WORKROOT/.patch.sha256"

rm -rf "$PREFIX"
(
    cd "$SOURCE"
    DESTDIR="$PREFIX" "$ZIG" build \
        --cache-dir "$WORKROOT/zig-cache" \
        --prefix /usr \
        --prefix-lib-dir lib/onyx-ghostty-vt \
        --prefix-include-dir include/onyx-ghostty-vt \
        --system "$DEPS_ROOT/libghostty-vt-1.0.1-deps" \
        -Dtarget=x86_64-freestanding -Dcpu=baseline \
        -Doptimize=ReleaseFast -Demit-lib-vt=true -Demit-exe=false \
        -Dstrip=true
) >"$WORKROOT/build.log" 2>&1 || {
    tail -n 100 "$WORKROOT/build.log" >&2
    exit 1
}

LIBRARY="$PREFIX/usr/lib/onyx-ghostty-vt/libghostty-vt.a"
[[ -f "$LIBRARY" ]] || { echo "ghostty build did not produce $LIBRARY" >&2; exit 1; }
llvm-strip --strip-unneeded "$LIBRARY"
mkdir -p "$SYSROOT/usr/lib/onyx-ghostty-vt" "$SYSROOT/usr/include/onyx-ghostty-vt" "$SYSROOT/usr/share/pkgconfig"
install -m 0644 "$LIBRARY" "$SYSROOT/usr/lib/onyx-ghostty-vt/libghostty-vt.a"
cp -a "$PREFIX/usr/include/onyx-ghostty-vt/." "$SYSROOT/usr/include/onyx-ghostty-vt/"
cat > "$SYSROOT/usr/share/pkgconfig/onyx-ghostty-vt.pc" <<'EOF'
prefix=/usr
libdir=${prefix}/lib/onyx-ghostty-vt
includedir=${prefix}/include/onyx-ghostty-vt
Name: onyx-ghostty-vt
Description: libghostty-vt, static, for Onyx Terminal
Version: 1.0.1
Cflags: -I${includedir} -DGHOSTTY_STATIC
Libs: -L${libdir} -lghostty-vt -lm
EOF

if llvm-nm -u "$LIBRARY" | grep -Eq '(__libc_start_main|pthread_|dlopen|system\(|execve|socket\(|connect\()'; then
    echo "libghostty-vt contains unexpected hosted runtime dependencies" >&2
    llvm-nm -u "$LIBRARY" >&2
    exit 1
fi
PKG_CONFIG_LIBDIR="$SYSROOT/usr/share/pkgconfig" PKG_CONFIG_SYSROOT_DIR="$SYSROOT" \
    pkg-config --exists onyx-ghostty-vt
PKG_CONFIG_LIBDIR="$SYSROOT/usr/share/pkgconfig" PKG_CONFIG_SYSROOT_DIR="$SYSROOT" \
    pkg-config --modversion onyx-ghostty-vt | grep -Fx '1.0.1'
echo "[DONE] libghostty-vt 1.0.1 static x86_64 library built for akaOS"

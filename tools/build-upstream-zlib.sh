#!/usr/bin/env bash
# Cross-build upstream zlib for akaOS with Clang/LLD.
set -euo pipefail
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH PKG_CONFIG_PATH
unset CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS LIBS AR RANLIB LD STRIP
export LC_ALL=C TZ=UTC PYTHONDONTWRITEBYTECODE=1 SOURCE_DATE_EPOCH=1792683981 ZERO_AR_DATE=1

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/tools/host-common.sh"
BUILD_DIR="$ROOT_DIR/build"
GRAPHICS_SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
VERSION="1.3.1"
ARCHIVE_SHA256="38ef96b8dfe510d42707d9c781877914792541133e1870841463bfa73f883e32"
URL="https://github.com/madler/zlib/releases/download/v$VERSION/zlib-$VERSION.tar.xz"
ARCHIVE="$BUILD_DIR/upstream-source/zlib-$VERSION.tar.xz"
WORKROOT="${AKAOS_ZLIB_WORKROOT:-$HOME/.cache/akaos/zlib-$VERSION/x86_64-akaos}"
SOURCE_TREE="$WORKROOT/source"
BUILD_TREE="$WORKROOT/build"
CC_WRAPPER="$ROOT_DIR/tools/akaos-cc-x86_64.sh"
LLVM_RESOURCE_DIR="$(akaos_clang_resource_include || printf '%s' /usr/lib/llvm-21/lib/clang/21/include)"
JOBS="${AKAOS_ZLIB_BUILD_JOBS:-2}"

for command_name in curl sha256sum tar cmake ninja clang llvm-ar llvm-strip llvm-readelf llvm-nm pkg-config install ln; do
    command -v "$command_name" >/dev/null 2>&1 || {
        echo "Missing upstream zlib build tool: $command_name" >&2
        exit 2
    }
done
for required_file in "$BUILD_DIR/libc.so.6" "$CC_WRAPPER" "$LLVM_RESOURCE_DIR/stddef.h"; do
    [[ -f "$required_file" ]] || {
        echo "Missing akaOS x86_64 prerequisite: $required_file" >&2
        exit 2
    }
done

fetch_archive() {
    local url="$1" expected="$2" destination="$3" temporary="$3.resume"
    if [[ -s "$destination" ]] && printf '%s  %s\n' "$expected" "$destination" | sha256sum -c - >/dev/null 2>&1; then
        return
    fi
    rm -f "$temporary"
    curl -fL --retry 3 --max-time 600 "$url" -o "$temporary"
    printf '%s  %s\n' "$expected" "$temporary" | sha256sum -c -
    mv "$temporary" "$destination"
}

mkdir -p "$(dirname "$ARCHIVE")" "$SOURCE_TREE" "$BUILD_TREE" \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig" "$GRAPHICS_SYSROOT/usr/local/include" \
    "$GRAPHICS_SYSROOT/usr/lib/pkgconfig" "$GRAPHICS_SYSROOT/usr/include"
fetch_archive "$URL" "$ARCHIVE_SHA256" "$ARCHIVE"
if [[ ! -f "$SOURCE_TREE/CMakeLists.txt" ]]; then
    rm -rf "$SOURCE_TREE"
    mkdir -p "$SOURCE_TREE"
    tar -xf "$ARCHIVE" -C "$SOURCE_TREE" --strip-components=1
fi

cflags=(
    -O2 -g0 -ffunction-sections -fdata-sections
    -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC
    -ffreestanding -fno-builtin -nostdinc
    -idirafter "$LLVM_RESOURCE_DIR"
    -D__AKAOS__ -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE
    -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include"
)
ldflags=(
    -nostdlib -fuse-ld=lld -Wl,--gc-sections -Wl,--no-undefined
    -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-s -Wl,--strip-all
    -Wl,-z,max-page-size=0x1000
    -L"$BUILD_DIR" "$BUILD_DIR/libc.so.6"
)

cmake_args=(
    -G Ninja
    -S "$SOURCE_TREE" -B "$BUILD_TREE"
    -DCMAKE_SYSTEM_NAME=Linux
    -DCMAKE_SYSTEM_PROCESSOR=x86_64
    -DCMAKE_C_COMPILER="$CC_WRAPPER"
    -DCMAKE_AR="$(command -v llvm-ar)"
    -DCMAKE_RANLIB="$(command -v llvm-ranlib)"
    -DCMAKE_STRIP="$(command -v llvm-strip)"
    -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY
    -DCMAKE_BUILD_TYPE=Release
    -DCMAKE_INSTALL_PREFIX=/usr/local
    -DINSTALL_PKGCONFIG_DIR=/usr/local/lib/pkgconfig
    -DZLIB_BUILD_EXAMPLES=OFF
    -DCMAKE_SKIP_INSTALL_RPATH=ON
    "-DCMAKE_C_FLAGS=${cflags[*]}"
    "-DCMAKE_SHARED_LINKER_FLAGS=${ldflags[*]}"
)

CONFIG_SIGNATURE="$(sha256sum "${BASH_SOURCE[0]}" "$CC_WRAPPER" | sha256sum | cut -d' ' -f1)"
CONFIG_STAMP="$BUILD_TREE/.akaos-config-$CONFIG_SIGNATURE"
if [[ ! -f "$CONFIG_STAMP" || ! -f "$BUILD_TREE/CMakeCache.txt" ]]; then
    cmake "${cmake_args[@]}" >"$BUILD_TREE/configure.log" 2>&1 || {
        tail -60 "$BUILD_TREE/configure.log" >&2
        exit 1
    }
    : > "$CONFIG_STAMP"
fi
cmake --build "$BUILD_TREE" --target zlib --parallel "$JOBS" >"$BUILD_TREE/build.log" 2>&1 || {
    tail -80 "$BUILD_TREE/build.log" >&2
    exit 1
}

install -m 0755 "$BUILD_TREE/libz.so.$VERSION" "$GRAPHICS_SYSROOT/usr/local/lib/libz.so.$VERSION"
ln -sfn "libz.so.$VERSION" "$GRAPHICS_SYSROOT/usr/local/lib/libz.so.1"
ln -sfn libz.so.1 "$GRAPHICS_SYSROOT/usr/local/lib/libz.so"
install -m 0644 "$BUILD_TREE/zconf.h" "$GRAPHICS_SYSROOT/usr/local/include/zconf.h"
install -m 0644 "$SOURCE_TREE/zlib.h" "$GRAPHICS_SYSROOT/usr/local/include/zlib.h"
sed -e 's|^prefix=.*$|prefix=/usr/local|' \
    -e 's|^exec_prefix=.*$|exec_prefix=${prefix}|' \
    -e 's|^libdir=.*$|libdir=${prefix}/lib|' \
    -e 's|^sharedlibdir=.*$|sharedlibdir=${libdir}|' \
    -e 's|^includedir=.*$|includedir=${prefix}/include|' \
    "$BUILD_TREE/zlib.pc" > "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/zlib.pc"

# Mirror into /usr for packages (such as Mesa) that probe /usr/lib/pkgconfig/zlib.pc.
install -m 0755 "$BUILD_TREE/libz.so.$VERSION" "$GRAPHICS_SYSROOT/usr/lib/libz.so.$VERSION"
ln -sfn "libz.so.$VERSION" "$GRAPHICS_SYSROOT/usr/lib/libz.so.1"
ln -sfn libz.so.1 "$GRAPHICS_SYSROOT/usr/lib/libz.so"
install -m 0644 "$BUILD_TREE/zconf.h" "$GRAPHICS_SYSROOT/usr/include/zconf.h"
install -m 0644 "$SOURCE_TREE/zlib.h" "$GRAPHICS_SYSROOT/usr/include/zlib.h"
sed -e 's|^prefix=.*$|prefix=/usr|' \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/zlib.pc" > "$GRAPHICS_SYSROOT/usr/lib/pkgconfig/zlib.pc"

path="$GRAPHICS_SYSROOT/usr/local/lib/libz.so.$VERSION"
[[ "$(llvm-readelf -h "$path" | awk '/Type:/ {print $2}')" == DYN ]]
llvm-readelf -W -l "$path" | grep 'GNU_RELRO' >/dev/null
llvm-readelf -W -l "$path" | grep 'GNU_STACK.* RW ' >/dev/null
llvm-readelf -W -d "$path" | grep -E 'BIND_NOW|FLAGS_1.*NOW' >/dev/null
export PKG_CONFIG_LIBDIR="$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig:$GRAPHICS_SYSROOT/usr/lib/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$GRAPHICS_SYSROOT"
pkg-config --exists zlib
llvm-nm -D --defined-only "$path" | grep -E '[[:space:]]deflate(@|$)' >/dev/null

echo "[DONE] Upstream zlib $VERSION for akaOS"

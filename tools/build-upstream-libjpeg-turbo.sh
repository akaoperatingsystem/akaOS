#!/usr/bin/env bash
# Cross-build upstream libjpeg-turbo (JPEG-8 ABI) for akaOS with Clang/LLD.
set -euo pipefail
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH PKG_CONFIG_PATH
unset CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS LIBS AR RANLIB LD STRIP
export LC_ALL=C TZ=UTC PYTHONDONTWRITEBYTECODE=1 SOURCE_DATE_EPOCH=1792683981 ZERO_AR_DATE=1

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/tools/host-common.sh"
BUILD_DIR="$ROOT_DIR/build"
GRAPHICS_SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
VERSION="3.1.1"
ARCHIVE_SHA256="aadc97ea91f6ef078b0ae3a62bba69e008d9a7db19b34e4ac973b19b71b4217c"
URL="https://github.com/libjpeg-turbo/libjpeg-turbo/releases/download/$VERSION/libjpeg-turbo-$VERSION.tar.gz"
ARCHIVE="$BUILD_DIR/upstream-source/libjpeg-turbo-$VERSION.tar.gz"
WORKROOT="${AKAOS_LIBJPEG_WORKROOT:-$HOME/.cache/akaos/libjpeg-turbo-$VERSION/x86_64-akaos}"
SOURCE_TREE="$WORKROOT/source"
BUILD_TREE="$WORKROOT/build"
CC_WRAPPER="$ROOT_DIR/tools/akaos-cc-x86_64.sh"
LLVM_RESOURCE_DIR="$(akaos_clang_resource_include || printf '%s' /usr/lib/llvm-21/lib/clang/21/include)"
JOBS="${AKAOS_LIBJPEG_BUILD_JOBS:-2}"

for command_name in curl sha256sum tar cmake ninja clang llvm-ar llvm-strip llvm-readelf llvm-nm pkg-config; do
    command -v "$command_name" >/dev/null 2>&1 || {
        echo "Missing upstream libjpeg-turbo build tool: $command_name" >&2
        exit 2
    }
done
for required_file in "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6" "$CC_WRAPPER" "$LLVM_RESOURCE_DIR/stddef.h"; do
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

mkdir -p "$(dirname "$ARCHIVE")" "$SOURCE_TREE" "$BUILD_TREE"
fetch_archive "$URL" "$ARCHIVE_SHA256" "$ARCHIVE"
if [[ ! -f "$SOURCE_TREE/CMakeLists.txt" ]]; then
    rm -rf "$SOURCE_TREE"
    mkdir -p "$SOURCE_TREE"
    tar -xf "$ARCHIVE" -C "$SOURCE_TREE" --strip-components=1
fi

with_simd=OFF
if command -v nasm >/dev/null 2>&1 || command -v yasm >/dev/null 2>&1; then
    with_simd=ON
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
    -L"$BUILD_DIR" "$BUILD_DIR/libm.so.6" "$BUILD_DIR/libc.so.6"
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
    -DCMAKE_INSTALL_LIBDIR=lib
    -DENABLE_SHARED=ON
    -DENABLE_STATIC=OFF
    -DWITH_JPEG8=ON
    -DWITH_TURBOJPEG=ON
    -DWITH_SIMD="$with_simd"
    -DCMAKE_SKIP_INSTALL_RPATH=ON
    "-DCMAKE_C_FLAGS=${cflags[*]}"
    "-DCMAKE_SHARED_LINKER_FLAGS=${ldflags[*]}"
)

CONFIG_SIGNATURE="$(sha256sum "${BASH_SOURCE[0]}" "$CC_WRAPPER" | sha256sum | cut -d' ' -f1)"
CONFIG_STAMP="$BUILD_TREE/.akaos-config-$CONFIG_SIGNATURE-$with_simd"
if [[ ! -f "$CONFIG_STAMP" || ! -f "$BUILD_TREE/CMakeCache.txt" ]]; then
    cmake "${cmake_args[@]}" >"$BUILD_TREE/configure.log" 2>&1 || {
        tail -60 "$BUILD_TREE/configure.log" >&2
        exit 1
    }
    : > "$CONFIG_STAMP"
fi
cmake --build "$BUILD_TREE" --target jpeg turbojpeg --parallel "$JOBS" >"$BUILD_TREE/build.log" 2>&1 || {
    tail -80 "$BUILD_TREE/build.log" >&2
    exit 1
}
DESTDIR="$GRAPHICS_SYSROOT" cmake --install "$BUILD_TREE" --component lib >"$BUILD_TREE/install-lib.log" 2>&1 || {
    tail -40 "$BUILD_TREE/install-lib.log" >&2
    exit 1
}
DESTDIR="$GRAPHICS_SYSROOT" cmake --install "$BUILD_TREE" --component include >"$BUILD_TREE/install-inc.log" 2>&1 || {
    tail -40 "$BUILD_TREE/install-inc.log" >&2
    exit 1
}

path="$GRAPHICS_SYSROOT/usr/local/lib/libjpeg.so.8.3.2"
[[ -s "$path" ]]
[[ "$(llvm-readelf -h "$path" | awk '/Type:/ {print $2}')" == DYN ]]
llvm-readelf -W -l "$path" | grep 'GNU_RELRO' >/dev/null
llvm-readelf -W -l "$path" | grep 'GNU_STACK.* RW ' >/dev/null
llvm-readelf -W -d "$path" | grep -E 'BIND_NOW|FLAGS_1.*NOW' >/dev/null
export PKG_CONFIG_LIBDIR="$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig:$GRAPHICS_SYSROOT/usr/lib/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$GRAPHICS_SYSROOT"
pkg-config --exists libjpeg libturbojpeg
llvm-nm -D --defined-only "$path" | grep -E '[[:space:]]jpeg_CreateDecompress(@|$)' >/dev/null || { echo "libjpeg.so does not export jpeg_CreateDecompress" >&2; exit 1; }

echo "[DONE] Upstream libjpeg-turbo $VERSION for akaOS"

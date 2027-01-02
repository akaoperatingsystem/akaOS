#!/usr/bin/env bash
# Cross-build upstream libtiff for akaOS with Clang/LLD.
set -euo pipefail
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH PKG_CONFIG_PATH
unset CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS LIBS AR RANLIB LD STRIP
export LC_ALL=C TZ=UTC PYTHONDONTWRITEBYTECODE=1 SOURCE_DATE_EPOCH=1792683981 ZERO_AR_DATE=1

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/tools/host-common.sh"
BUILD_DIR="$ROOT_DIR/build"
GRAPHICS_SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
VERSION="4.7.0"
ARCHIVE_SHA256="273a0a73b1f0bed640afee4a5df0337357ced5b53d3d5d1c405b936501f71017"
URL="https://download.osgeo.org/libtiff/tiff-$VERSION.tar.xz"
ARCHIVE="$BUILD_DIR/upstream-source/tiff-$VERSION.tar.xz"
WORKROOT="${AKAOS_LIBTIFF_WORKROOT:-$HOME/.cache/akaos/tiff-$VERSION/x86_64-akaos}"
SOURCE_TREE="$WORKROOT/source"
BUILD_TREE="$WORKROOT/build"
CC_WRAPPER="$ROOT_DIR/tools/akaos-cc-x86_64.sh"
LLVM_RESOURCE_DIR="$(akaos_clang_resource_include || printf '%s' /usr/lib/llvm-21/lib/clang/21/include)"
JOBS="${AKAOS_LIBTIFF_BUILD_JOBS:-2}"

for command_name in curl sha256sum tar cmake ninja clang llvm-ar llvm-strip llvm-readelf llvm-nm pkg-config; do
    command -v "$command_name" >/dev/null 2>&1 || {
        echo "Missing upstream libtiff build tool: $command_name" >&2
        exit 2
    }
done
for required_file in "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6" "$CC_WRAPPER" "$LLVM_RESOURCE_DIR/stddef.h"; do
    [[ -f "$required_file" ]] || {
        echo "Missing akaOS x86_64 prerequisite: $required_file" >&2
        exit 2
    }
done
if [[ ! -f "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/zlib.pc" ]]; then
    bash "$ROOT_DIR/tools/build-upstream-zlib.sh"
fi
if [[ ! -f "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/libjpeg.pc" ]]; then
    bash "$ROOT_DIR/tools/build-upstream-libjpeg-turbo.sh"
fi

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

export PKG_CONFIG_LIBDIR="$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig:$GRAPHICS_SYSROOT/usr/lib/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$GRAPHICS_SYSROOT"
pkg-config --exists zlib libjpeg

cflags=(
    -O2 -g0 -ffunction-sections -fdata-sections
    -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC
    -ffreestanding -fno-builtin -nostdinc
    -idirafter "$LLVM_RESOURCE_DIR"
    -D__AKAOS__ -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE
    -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include"
    -isystem "$GRAPHICS_SYSROOT/usr/local/include"
)
ldflags=(
    -nostdlib -fuse-ld=lld -Wl,--gc-sections -Wl,--no-undefined -Wl,--undefined-version
    -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-s -Wl,--strip-all
    -Wl,-z,max-page-size=0x1000
    -L"$GRAPHICS_SYSROOT/usr/local/lib" -L"$BUILD_DIR"
    "$GRAPHICS_SYSROOT/usr/local/lib/libjpeg.so.8"
    "$GRAPHICS_SYSROOT/usr/local/lib/libz.so.1"
    "$BUILD_DIR/libm.so.6" "$BUILD_DIR/libc.so.6"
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
    -DCMAKE_FIND_ROOT_PATH="$GRAPHICS_SYSROOT;$BUILD_DIR"
    -DCMAKE_FIND_ROOT_PATH_MODE_PROGRAM=NEVER
    -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY
    -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY
    -DCMAKE_PREFIX_PATH="$GRAPHICS_SYSROOT/usr/local"
    -DZLIB_ROOT="$GRAPHICS_SYSROOT/usr/local"
    -DZLIB_INCLUDE_DIR="$GRAPHICS_SYSROOT/usr/local/include"
    -DZLIB_LIBRARY="$GRAPHICS_SYSROOT/usr/local/lib/libz.so"
    -DJPEG_INCLUDE_DIR="$GRAPHICS_SYSROOT/usr/local/include"
    -DJPEG_LIBRARY="$GRAPHICS_SYSROOT/usr/local/lib/libjpeg.so"
    -DM_LIBRARY="$BUILD_DIR/libm.so.6"
    -DCMAKE_BUILD_TYPE=Release
    -DCMAKE_INSTALL_PREFIX=/usr/local
    -DCMAKE_INSTALL_LIBDIR=lib
    -DBUILD_SHARED_LIBS=ON
    -Dtiff-tools=OFF
    -Dtiff-tests=OFF
    -Dtiff-contrib=OFF
    -Dtiff-docs=OFF
    -Dcxx=OFF
    -Djbig=OFF
    -Dlzma=OFF
    -Dzstd=OFF
    -Dwebp=OFF
    -Dlerc=OFF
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
cmake --build "$BUILD_TREE" --parallel "$JOBS" >"$BUILD_TREE/build.log" 2>&1 || {
    tail -80 "$BUILD_TREE/build.log" >&2
    exit 1
}
DESTDIR="$GRAPHICS_SYSROOT" cmake --install "$BUILD_TREE" >"$BUILD_TREE/install.log" 2>&1 || {
    tail -40 "$BUILD_TREE/install.log" >&2
    exit 1
}

path="$GRAPHICS_SYSROOT/usr/local/lib/libtiff.so.6.1.0"
[[ -s "$path" ]]
[[ "$(llvm-readelf -h "$path" | awk '/Type:/ {print $2}')" == DYN ]]
llvm-readelf -W -l "$path" | grep 'GNU_RELRO' >/dev/null
llvm-readelf -W -l "$path" | grep 'GNU_STACK.* RW ' >/dev/null
llvm-readelf -W -d "$path" | grep -E 'BIND_NOW|FLAGS_1.*NOW' >/dev/null
pkg-config --exists libtiff-4
llvm-nm -D --defined-only "$path" | grep -E '[[:space:]]TIFFOpen(@|$)' >/dev/null

echo "[DONE] Upstream libtiff $VERSION for akaOS"

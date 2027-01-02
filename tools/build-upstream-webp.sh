#!/usr/bin/env bash
# Cross-build upstream libwebp and libwebpdemux for akaOS with Clang/LLD.
set -euo pipefail
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH PKG_CONFIG_PATH

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
GRAPHICS_SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
VERSION="1.6.0"
COMMIT="4fa21912338357f89e4fd51cf2368325b59e9bd9"
ARCHIVE_SHA256="923f3382a47a2af185c3240c954cf004428b237bd7317413a95146d01eb4b94b"
URL="https://github.com/webmproject/libwebp/archive/$COMMIT.tar.gz"
ARCHIVE="$BUILD_DIR/upstream-source/libwebp-$VERSION.tar.gz"
WORKROOT="${AKAOS_WEBP_WORKROOT:-$HOME/.cache/akaos/libwebp-$VERSION/x86_64-akaos}"
SOURCE_TREE="$WORKROOT/source"
BUILD_TREE="$WORKROOT/build"
PATCH_FILE="$ROOT_DIR/tools/libwebp-akaos.patch"
CC_WRAPPER="$ROOT_DIR/tools/akaos-cc-x86_64.sh"

for command_name in curl sha256sum tar patch cmake clang llvm-ar llvm-strip llvm-readelf llvm-nm pkg-config; do
    command -v "$command_name" >/dev/null 2>&1 || {
        echo "Missing upstream WebP build tool: $command_name" >&2
        echo "On Ubuntu: sudo apt install curl coreutils tar cmake clang lld llvm pkg-config" >&2
        exit 2
    }
done
for required_file in "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6" "$CC_WRAPPER"; do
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
    if [[ ! -s "$temporary" && -s "$destination" ]]; then
        cp "$destination" "$temporary"
    fi
    local resume=()
    [[ ! -s "$temporary" ]] || resume=(-C -)
    curl -fL --retry 3 --max-time 600 "${resume[@]}" "$url" -o "$temporary"
    printf '%s  %s\n' "$expected" "$temporary" | sha256sum -c -
    mv "$temporary" "$destination"
}

mkdir -p "$(dirname "$ARCHIVE")" "$(dirname "$SOURCE_TREE")" "$BUILD_TREE"
fetch_archive "$URL" "$ARCHIVE_SHA256" "$ARCHIVE"
if [[ ! -f "$SOURCE_TREE/CMakeLists.txt" ]]; then
    rm -rf "$SOURCE_TREE"
    mkdir -p "$SOURCE_TREE"
    tar -xf "$ARCHIVE" -C "$SOURCE_TREE" --strip-components=1
fi
if (cd "$SOURCE_TREE" && patch --dry-run --fuzz=0 --reverse -p1 < "$PATCH_FILE") >/dev/null 2>&1; then
    :
elif (cd "$SOURCE_TREE" && patch --dry-run --fuzz=0 -p1 < "$PATCH_FILE") >/dev/null 2>&1; then
    (cd "$SOURCE_TREE" && patch --no-backup-if-mismatch --fuzz=0 -p1 < "$PATCH_FILE")
else
    echo "WebP source does not match $PATCH_FILE" >&2
    exit 1
fi

export PKG_CONFIG_LIBDIR="$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig:$GRAPHICS_SYSROOT/usr/local/share/pkgconfig:$GRAPHICS_SYSROOT/usr/lib/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$GRAPHICS_SYSROOT"

cflags=(
    -O2 -g0 -ffunction-sections -fdata-sections
    -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC
    -ffreestanding -fno-builtin -nostdinc
    -idirafter /usr/lib/llvm-21/lib/clang/21/include
    -D__AKAOS__ -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE
    -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include"
)
ldflags=(
    -nostdlib -fuse-ld=lld -Wl,--gc-sections -Wl,--no-undefined
    -Wl,--as-needed -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack
    -Wl,-z,max-page-size=0x1000
    -L"$GRAPHICS_SYSROOT/usr/local/lib" -L"$GRAPHICS_SYSROOT/usr/lib" -L"$BUILD_DIR"
    "$BUILD_DIR/libm.so.6" "$BUILD_DIR/libc.so.6"
)

cmake_args=(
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
    -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=ONLY
    -DCMAKE_PREFIX_PATH="$GRAPHICS_SYSROOT/usr;$GRAPHICS_SYSROOT/usr/local"
    -DCMAKE_C_FLAGS="${cflags[*]}"
    -DCMAKE_SHARED_LINKER_FLAGS="${ldflags[*]}"
    -DCMAKE_MODULE_LINKER_FLAGS="${ldflags[*]}"
    -DCMAKE_INSTALL_PREFIX=/usr/local
    -DCMAKE_INSTALL_LIBDIR=lib
    -DCMAKE_BUILD_TYPE=Release
    -DAKAOS_CROSS_BUILD=ON
    -DCMAKE_SKIP_INSTALL_RPATH=ON
    -DCMAKE_INTERPROCEDURAL_OPTIMIZATION=OFF
    -DBUILD_SHARED_LIBS=ON
    -DWEBP_LINK_STATIC=OFF
    -DWEBP_ENABLE_SIMD=ON
    -DWEBP_USE_THREAD=ON
    -DCMAKE_HAVE_LIBC_PTHREAD=1
    -DCMAKE_THREAD_LIBS_INIT=
    -DHAVE_MATH_LIBRARY=1
    -DWEBP_BUILD_ANIM_UTILS=OFF
    -DWEBP_BUILD_CWEBP=OFF
    -DWEBP_BUILD_DWEBP=OFF
    -DWEBP_BUILD_GIF2WEBP=OFF
    -DWEBP_BUILD_IMG2WEBP=OFF
    -DWEBP_BUILD_VWEBP=OFF
    -DWEBP_BUILD_WEBPINFO=OFF
    -DWEBP_BUILD_LIBWEBPMUX=ON
    -DWEBP_BUILD_WEBPMUX=OFF
    -DWEBP_BUILD_EXTRAS=OFF
    -DWEBP_BUILD_FUZZTEST=OFF
)

CONFIG_SIGNATURE="$(sha256sum "${BASH_SOURCE[0]}" "$PATCH_FILE" "$CC_WRAPPER" | \
    sha256sum | cut -d' ' -f1)"
CONFIG_STAMP="$BUILD_TREE/.akaos-config-$CONFIG_SIGNATURE"
if [[ -f "$CONFIG_STAMP" && -f "$BUILD_TREE/CMakeCache.txt" ]]; then
    echo "[webp] reusing upstream WebP $VERSION configuration"
else
    echo "[webp] configuring upstream WebP $VERSION ($COMMIT)"
    cmake "${cmake_args[@]}" >"$BUILD_TREE/configure.log" 2>&1 || {
        tail -60 "$BUILD_TREE/configure.log" >&2
        exit 1
    }
    : > "$CONFIG_STAMP"
fi
echo "[webp] building libraries"
cmake --build "$BUILD_TREE" --parallel "${AKAOS_WEBP_BUILD_JOBS:-2}" >"$BUILD_TREE/build.log" 2>&1 || {
    tail -80 "$BUILD_TREE/build.log" >&2
    exit 1
}
DESTDIR="$GRAPHICS_SYSROOT" cmake --install "$BUILD_TREE" >"$BUILD_TREE/install.log" 2>&1 || {
    tail -40 "$BUILD_TREE/install.log" >&2
    exit 1
}

for library in libwebp.so.9.0.2 libwebpdemux.so.2.17.0; do
    path="$GRAPHICS_SYSROOT/usr/local/lib/$library"
    [[ -s "$path" && ! -L "$path" ]] || { echo "Missing real WebP DSO: $path" >&2; exit 1; }
    [[ "$(llvm-readelf -h "$path" | awk '/Type:/ {print $2}')" == DYN ]] || {
        echo "WebP output is not a shared ELF object: $path" >&2; exit 1;
    }
    llvm-readelf -W -l "$path" | grep 'GNU_RELRO' >/dev/null || { echo "Missing GNU_RELRO in $path" >&2; exit 1; }
    llvm-readelf -W -l "$path" | grep 'GNU_STACK.* RW ' >/dev/null || { echo "Missing non-executable stack in $path" >&2; exit 1; }
    llvm-readelf -W -d "$path" | grep -E 'BIND_NOW|FLAGS_1.*NOW' >/dev/null || { echo "Missing immediate binding in $path" >&2; exit 1; }
    while read -r needed; do
        case "$needed" in
            libc.so.6|libm.so.6|libpthread.so|libwebp.so.9|libwebpdemux.so.2|libsharpyuv.so.0) ;;
            *) echo "Unexpected runtime dependency $needed in $path" >&2; exit 1 ;;
        esac
    done < <(llvm-readelf -W -d "$path" | awk '/NEEDED/ {gsub(/[][]/, "", $NF); print $NF}')
done
for header in "$GRAPHICS_SYSROOT/usr/local/include/webp/decode.h" \
              "$GRAPHICS_SYSROOT/usr/local/include/webp/encode.h" \
              "$GRAPHICS_SYSROOT/usr/local/include/webp/demux.h"; do
    [[ -s "$header" ]] || { echo "Missing WebP header: $header" >&2; exit 1; }
done
pkg-config --exists libwebp libwebpdemux
[[ "$(pkg-config --modversion libwebp)" == "$VERSION" ]]
llvm-nm -D --defined-only "$GRAPHICS_SYSROOT/usr/local/lib/libwebp.so.9.0.2" | grep -E '[[:space:]]WebPGetDecoderVersion(@|$)' >/dev/null
llvm-nm -D --defined-only "$GRAPHICS_SYSROOT/usr/local/lib/libwebpdemux.so.2.17.0" | grep -E '[[:space:]]WebPGetDemuxVersion(@|$)' >/dev/null
for tool in cwebp dwebp gif2webp img2webp vwebp webpinfo webpmux; do
    [[ ! -e "$GRAPHICS_SYSROOT/usr/local/bin/$tool" ]] || {
        echo "WebP tools must not be installed, found $tool" >&2; exit 1;
    }
done

echo "[DONE] Upstream WebP $VERSION and libwebpdemux for akaOS"
echo "      $GRAPHICS_SYSROOT/usr/local/lib"

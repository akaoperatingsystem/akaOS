#!/usr/bin/env bash
# Cross-build upstream libheif for akaOS with Clang/LLD.
set -euo pipefail
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH PKG_CONFIG_PATH

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
GRAPHICS_SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
CXX_RUNTIME="$BUILD_DIR/cxx-runtime/llvm-21.1.8/x86_64"
VERSION="1.20.2"
ARCHIVE_SHA256="68ac9084243004e0ef3633f184eeae85d615fe7e4444373a0a21cebccae9d12a"
URL="https://github.com/strukturag/libheif/releases/download/v$VERSION/libheif-$VERSION.tar.gz"
ARCHIVE="$BUILD_DIR/upstream-source/libheif-$VERSION.tar.gz"
WORKROOT="${AKAOS_HEIF_WORKROOT:-$HOME/.cache/akaos/libheif-$VERSION/x86_64-akaos}"
SOURCE_TREE="$WORKROOT/source"
BUILD_TREE="$WORKROOT/build"
PATCH_FILE="$ROOT_DIR/tools/libheif-akaos.patch"
CC_WRAPPER="$ROOT_DIR/tools/akaos-cc-x86_64.sh"

for command_name in curl sha256sum tar patch cmake clang clang++ llvm-ar llvm-strip llvm-readelf llvm-nm pkg-config; do
    command -v "$command_name" >/dev/null 2>&1 || {
        echo "Missing upstream libheif build tool: $command_name" >&2
        echo "On Ubuntu: sudo apt install curl coreutils tar patch cmake clang lld llvm pkg-config" >&2
        exit 2
    }
done
for required_file in "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6" \
                     "$BUILD_DIR/libc++.so.1" "$BUILD_DIR/libc++abi.so.1" \
                     "$BUILD_DIR/libunwind.so.1" \
                     "$CXX_RUNTIME/libakaos-compiler-builtins.a" \
                     "$GRAPHICS_SYSROOT/usr/local/lib/libwebp.so.9" \
                     "$GRAPHICS_SYSROOT/usr/local/lib/libsharpyuv.so.0" \
                     "$GRAPHICS_SYSROOT/usr/local/lib/libjpeg.so" \
                     "$GRAPHICS_SYSROOT/usr/local/lib/libpng16.so" \
                     "$GRAPHICS_SYSROOT/usr/local/lib/libtiff.so" "$CC_WRAPPER"; do
    [[ -f "$required_file" ]] || {
        echo "Missing akaOS x86_64 graphics prerequisite: $required_file" >&2
        echo "Build the akaOS userspace, JPEG/PNG/TIFF, and WebP stacks first." >&2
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

apply_patch() {
    local marker="$SOURCE_TREE/.akaos-libheif-patched"
    if [[ -f "$marker" ]] && grep -q 'AKAOS_CROSS_BUILD' "$SOURCE_TREE/CMakeLists.txt"; then
        return
    fi
    if patch --dry-run --forward --batch -p1 -d "$SOURCE_TREE" -i "$PATCH_FILE" >/dev/null 2>&1; then
        patch --forward --batch -p1 -d "$SOURCE_TREE" -i "$PATCH_FILE"
    elif ! patch --dry-run --reverse --batch -p1 -d "$SOURCE_TREE" -i "$PATCH_FILE" >/dev/null 2>&1; then
        echo "Cannot apply akaOS libheif patch cleanly" >&2
        exit 1
    fi
    touch "$marker"
}

mkdir -p "$(dirname "$ARCHIVE")" "$(dirname "$SOURCE_TREE")" "$BUILD_TREE"
fetch_archive "$URL" "$ARCHIVE_SHA256" "$ARCHIVE"
if [[ ! -f "$SOURCE_TREE/CMakeLists.txt" ]]; then
    rm -rf "$SOURCE_TREE"
    mkdir -p "$SOURCE_TREE"
    tar -xf "$ARCHIVE" -C "$SOURCE_TREE" --strip-components=1
fi
apply_patch

export PKG_CONFIG_LIBDIR="$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig:$GRAPHICS_SYSROOT/usr/local/share/pkgconfig:$GRAPHICS_SYSROOT/usr/lib/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$GRAPHICS_SYSROOT"
pkg-config --exists libwebp libjpeg libpng libtiff-4

cflags=(
    -O2 -g0 -ffunction-sections -fdata-sections
    -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC
    -ffreestanding -fno-builtin -nostdinc
    -idirafter /usr/lib/llvm-21/lib/clang/21/include
    -D__AKAOS__ -D__linux__ -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE
    -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include"
    -isystem "$GRAPHICS_SYSROOT/usr/local/include" -isystem "$GRAPHICS_SYSROOT/usr/include"
)
cxxflags=(
    -O2 -g0 -ffunction-sections -fdata-sections
    -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC
    -ffreestanding -fhosted -fno-builtin -fexceptions -frtti -nostdinc -nostdinc++
    -idirafter /usr/lib/llvm-21/lib/clang/21/include
    -I"$CXX_RUNTIME/include/c++/v1" -D_LIBCPP_PROVIDES_DEFAULT_RUNE_TABLE
    -D__AKAOS__ -D__linux__ -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE
    -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include"
    -isystem "$GRAPHICS_SYSROOT/usr/local/include" -isystem "$GRAPHICS_SYSROOT/usr/include"
)
ldflags=(
    -nostdlib -fuse-ld=lld -Wl,--gc-sections -Wl,--no-undefined
    -Wl,--as-needed -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack
    -Wl,-z,max-page-size=0x1000
    -L"$GRAPHICS_SYSROOT/usr/local/lib" -L"$GRAPHICS_SYSROOT/usr/lib"
    -L"$CXX_RUNTIME" -L"$BUILD_DIR"
    "$BUILD_DIR/libc++.so.1" "$BUILD_DIR/libc++abi.so.1" "$BUILD_DIR/libunwind.so.1"
    "$BUILD_DIR/libm.so.6" "$BUILD_DIR/libc.so.6" "$CXX_RUNTIME/libakaos-compiler-builtins.a"
)

cmake_args=(
    -S "$SOURCE_TREE" -B "$BUILD_TREE"
    -DCMAKE_SYSTEM_NAME=Linux
    -DCMAKE_SYSTEM_PROCESSOR=x86_64
    -DCMAKE_C_COMPILER="$CC_WRAPPER"
    -DCMAKE_CXX_COMPILER=clang++
    -DCMAKE_CXX_COMPILER_TARGET=x86_64-unknown-none-elf
    -DCMAKE_AR="$(command -v llvm-ar)"
    -DCMAKE_RANLIB="$(command -v llvm-ranlib)"
    -DCMAKE_STRIP="$(command -v llvm-strip)"
    -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY
    -DCMAKE_FIND_ROOT_PATH="$GRAPHICS_SYSROOT;$BUILD_DIR;$CXX_RUNTIME"
    -DCMAKE_FIND_ROOT_PATH_MODE_PROGRAM=NEVER
    -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY
    -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY
    -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=ONLY
    -DCMAKE_PREFIX_PATH="$GRAPHICS_SYSROOT/usr;$GRAPHICS_SYSROOT/usr/local;$BUILD_DIR"
    -DCMAKE_C_FLAGS="${cflags[*]}"
    -DCMAKE_CXX_FLAGS="${cxxflags[*]}"
    -DCMAKE_SHARED_LINKER_FLAGS="${ldflags[*]}"
    -DCMAKE_MODULE_LINKER_FLAGS="${ldflags[*]}"
    -DCMAKE_INSTALL_PREFIX=/usr/local
    -DCMAKE_INSTALL_LIBDIR=lib
    -DCMAKE_BUILD_TYPE=Release
    -DCMAKE_SKIP_INSTALL_RPATH=ON
    -DCMAKE_INTERPROCEDURAL_OPTIMIZATION=OFF
    -DAKAOS_CROSS_BUILD=ON
    -DBUILD_SHARED_LIBS=ON
    -DBUILD_TESTING=OFF
    -DENABLE_PLUGIN_LOADING=OFF
    -DENABLE_MULTITHREADING_SUPPORT=ON
    -DENABLE_PARALLEL_TILE_DECODING=ON
    -DCMAKE_HAVE_LIBC_PTHREAD=1
    -DCMAKE_THREAD_LIBS_INIT=
    -DWITH_EXAMPLES=OFF
    -DWITH_EXAMPLE_HEIF_VIEW=OFF
    -DWITH_GDK_PIXBUF=OFF
    -DWITH_FUZZERS=OFF
    -DWITH_HEADER_COMPRESSION=OFF
    -DWITH_LIBSHARPYUV=ON
    -DWITH_JPEG_DECODER=ON
    -DWITH_JPEG_ENCODER=ON
    -DWITH_UNCOMPRESSED_CODEC=ON
    -DWITH_LIBDE265=OFF
    -DWITH_X265=OFF
    -DWITH_KVAZAAR=OFF
    -DWITH_UVG266=OFF
    -DWITH_VVDEC=OFF
    -DWITH_VVENC=OFF
    -DWITH_OpenH264_DECODER=OFF
    -DWITH_DAV1D=OFF
    -DWITH_AOM_DECODER=OFF
    -DWITH_AOM_ENCODER=OFF
    -DWITH_SvtEnc=OFF
    -DWITH_RAV1E=OFF
    -DWITH_OpenJPEG_DECODER=OFF
    -DWITH_OpenJPEG_ENCODER=OFF
    -DWITH_FFMPEG_DECODER=OFF
    -DWITH_OPENJPH_ENCODER=OFF
    -DCMAKE_DISABLE_FIND_PACKAGE_Doxygen=ON
)

echo "[heif] configuring upstream libheif $VERSION"
cmake "${cmake_args[@]}" >"$BUILD_TREE/configure.log" 2>&1 || {
    tail -80 "$BUILD_TREE/configure.log" >&2
    exit 1
}
grep -q 'libsharpyuv: found' "$BUILD_TREE/configure.log" || {
    echo "libheif did not select the akaOS libsharpyuv build" >&2; exit 1;
}
grep -q 'JPEG.*active' "$BUILD_TREE/configure.log" || {
    echo "libheif did not select the akaOS JPEG build" >&2; exit 1;
}
echo "[heif] building library"
cmake --build "$BUILD_TREE" --parallel "${AKAOS_HEIF_BUILD_JOBS:-2}" >"$BUILD_TREE/build.log" 2>&1 || {
    tail -100 "$BUILD_TREE/build.log" >&2
    exit 1
}
DESTDIR="$GRAPHICS_SYSROOT" cmake --install "$BUILD_TREE" >"$BUILD_TREE/install.log" 2>&1 || {
    tail -50 "$BUILD_TREE/install.log" >&2
    exit 1
}

library="$GRAPHICS_SYSROOT/usr/local/lib/libheif.so.1"
[[ -s "$library" && ! -L "$library" ]] || { echo "Missing real libheif DSO: $library" >&2; exit 1; }
[[ "$(llvm-readelf -h "$library" | awk '/Type:/ {print $2}')" == DYN ]] || {
    echo "libheif output is not a shared ELF object" >&2; exit 1;
}
llvm-readelf -hW "$library" | grep -E 'Class:[[:space:]]+ELF64' >/dev/null
llvm-readelf -hW "$library" | grep -E 'Machine:[[:space:]]+Advanced Micro Devices X86-64' >/dev/null
llvm-readelf -dW "$library" | grep -F 'Library soname: [libheif.so.1]' >/dev/null
if llvm-readelf -dW "$library" | grep -E '\((RPATH|RUNPATH)\)' >/dev/null; then
    echo "libheif output contains a host RPATH/RUNPATH" >&2; exit 1
fi
llvm-readelf -W -l "$library" | grep 'GNU_RELRO' >/dev/null
llvm-readelf -W -l "$library" | grep 'GNU_STACK.* RW ' >/dev/null
llvm-readelf -W -d "$library" | grep -E 'BIND_NOW|FLAGS_1.*NOW' >/dev/null
while read -r needed; do
    case "$needed" in
        libheif.so.1|libc.so.6|libm.so.6|libpthread.so|libc++.so.1|libc++abi.so.1|libunwind.so.1|libjpeg.so.8.3.2|libpng16.so.16|libtiff.so.6|libwebp.so.9|libsharpyuv.so.0|libz.so.1) ;;
        *) echo "Unexpected runtime dependency $needed in libheif" >&2; exit 1 ;;
    esac
    [[ -f "$GRAPHICS_SYSROOT/usr/local/lib/$needed" || -f "$GRAPHICS_SYSROOT/usr/lib/$needed" || -f "$BUILD_DIR/$needed" ]] || {
        echo "Missing target runtime dependency $needed" >&2; exit 1;
    }
done < <(llvm-readelf -W -d "$library" | awk '/NEEDED/ {print $NF}')
for header in "$GRAPHICS_SYSROOT/usr/local/include/libheif/heif.h" \
              "$GRAPHICS_SYSROOT/usr/local/include/libheif/heif_version.h"; do
    [[ -s "$header" ]] || { echo "Missing libheif header: $header" >&2; exit 1; }
done
pkg-config --exists libheif
[[ "$(pkg-config --modversion libheif)" == "$VERSION" ]]
if pkg-config --libs --static libheif | grep -Eq -- '(^| )-l(stdc\+\+|c\+\+)( |$)'; then
    echo "libheif.pc selects a host C++ runtime" >&2; exit 1
fi
llvm-nm -D --defined-only "$library" | grep -E '[[:space:]]heif_get_version(@|$)' >/dev/null
[[ ! -e "$GRAPHICS_SYSROOT/usr/local/bin/heif-enc" && ! -e "$GRAPHICS_SYSROOT/usr/local/bin/heif-dec" ]]

echo "[DONE] Upstream libheif $VERSION for akaOS"
echo "      $GRAPHICS_SYSROOT/usr/local/lib"

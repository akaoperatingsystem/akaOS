#!/usr/bin/env bash
# Cross-build upstream libjxl and libjxl_threads for akaOS with Clang/LLD.
set -euo pipefail
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH PKG_CONFIG_PATH

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
GRAPHICS_SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
CXX_RUNTIME="$BUILD_DIR/cxx-runtime/llvm-21.1.8/x86_64"
VERSION="0.11.1"
COMMIT="794a5dcf0d54f9f0b20d288a12e87afb91d20dfc"
ARCHIVE_SHA256="d115f648d81966a922ebcce9df17fcad77a683c692eb70673d50f860ef61d842"
URL="https://github.com/libjxl/libjxl/archive/$COMMIT.tar.gz"
ARCHIVE="$BUILD_DIR/upstream-source/libjxl-$VERSION.tar.gz"
WORKROOT="${AKAOS_JXL_WORKROOT:-$HOME/.cache/akaos/libjxl-$VERSION/x86_64-akaos}"
SOURCE_TREE="$WORKROOT/source"
BUILD_TREE="${AKAOS_JXL_BUILD_TREE:-$WORKROOT/build-akaos}"
PATCH_FILE="$ROOT_DIR/tools/libjxl-akaos.patch"
CC_WRAPPER="$ROOT_DIR/tools/akaos-cc-x86_64.sh"

for command_name in curl sha256sum tar patch cmake clang clang++ llvm-ar llvm-strip llvm-readelf llvm-nm llvm-objdump pkg-config; do
    command -v "$command_name" >/dev/null 2>&1 || {
        echo "Missing upstream libjxl build tool: $command_name" >&2
        echo "On Ubuntu: sudo apt install curl coreutils tar patch cmake clang lld llvm pkg-config" >&2
        exit 2
    }
done
for required_file in "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6" \
                     "$BUILD_DIR/libc++.so.1" "$BUILD_DIR/libc++abi.so.1" \
                     "$BUILD_DIR/libunwind.so.1" \
                     "$CXX_RUNTIME/libakaos-compiler-builtins.a" "$CC_WRAPPER"; do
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

apply_patch() {
    local patch_sha
    patch_sha="$(sha256sum "$PATCH_FILE" | cut -d' ' -f1)"
    local marker="$SOURCE_TREE/.akaos-libjxl-patched"
    if [[ -f "$marker" && "$(cat "$marker" 2>/dev/null || true)" == "$patch_sha" ]] &&        grep -q 'AKAOS_CROSS_BUILD' "$SOURCE_TREE/lib/CMakeLists.txt"; then
        return
    fi
    rm -rf "$SOURCE_TREE"
    mkdir -p "$SOURCE_TREE/third_party/brotli" "$SOURCE_TREE/third_party/highway" "$SOURCE_TREE/third_party/skcms"
    tar -xf "$ARCHIVE" -C "$SOURCE_TREE" --strip-components=1
    tar -xf "$BUILD_DIR/upstream-source/libjxl-brotli-36533a866ed1.tar.gz" \
        -C "$SOURCE_TREE/third_party/brotli" --strip-components=1
    tar -xf "$BUILD_DIR/upstream-source/libjxl-highway-457c891775a7.tar.gz" \
        -C "$SOURCE_TREE/third_party/highway" --strip-components=1
    tar -xf "$BUILD_DIR/upstream-source/libjxl-skcms-42030a771244.tar.gz" \
        -C "$SOURCE_TREE/third_party/skcms" --strip-components=1
    patch --forward --batch -p1 -d "$SOURCE_TREE" -i "$PATCH_FILE"
    printf '%s\n' "$patch_sha" > "$marker"
}

mkdir -p "$(dirname "$ARCHIVE")" "$(dirname "$SOURCE_TREE")" "$BUILD_TREE"
fetch_archive "$URL" "$ARCHIVE_SHA256" "$ARCHIVE"
fetch_archive \
    "https://github.com/google/brotli/archive/36533a866ed1ca4b75cf049f4521e4ec5fe24727.tar.gz" \
    "9dbeae5b67739ad00f8e355a20f9af5507ed578abace0a4939a54c6c2b597005" \
    "$BUILD_DIR/upstream-source/libjxl-brotli-36533a866ed1.tar.gz"
fetch_archive \
    "https://github.com/google/highway/archive/457c891775a7397bdb0376bb1031e6e027af1c48.tar.gz" \
    "5124b0501c98d9930dbb065bfa1a5bbbd59ce0f12facb7e1e33aaef01a5f1f1a" \
    "$BUILD_DIR/upstream-source/libjxl-highway-457c891775a7.tar.gz"
fetch_archive \
    "https://github.com/google/skcms/archive/42030a771244ba67f86b1c1c76a6493f873c5f91.tar.gz" \
    "f070f9f7ac770ea2aab977cdc628e087a0eabaae9dd04883a511dfd6e37232b5" \
    "$BUILD_DIR/upstream-source/libjxl-skcms-42030a771244.tar.gz"

if [[ ! -f "$SOURCE_TREE/CMakeLists.txt" ||
      ! -f "$SOURCE_TREE/third_party/brotli/c/include/brotli/decode.h" ||
      ! -f "$SOURCE_TREE/third_party/highway/CMakeLists.txt" ||
      ! -f "$SOURCE_TREE/third_party/skcms/skcms.h" ]]; then
    rm -rf "$SOURCE_TREE"
    mkdir -p "$SOURCE_TREE/third_party/brotli" "$SOURCE_TREE/third_party/highway" "$SOURCE_TREE/third_party/skcms"
    tar -xf "$ARCHIVE" -C "$SOURCE_TREE" --strip-components=1
    tar -xf "$BUILD_DIR/upstream-source/libjxl-brotli-36533a866ed1.tar.gz" \
        -C "$SOURCE_TREE/third_party/brotli" --strip-components=1
    tar -xf "$BUILD_DIR/upstream-source/libjxl-highway-457c891775a7.tar.gz" \
        -C "$SOURCE_TREE/third_party/highway" --strip-components=1
    tar -xf "$BUILD_DIR/upstream-source/libjxl-skcms-42030a771244.tar.gz" \
        -C "$SOURCE_TREE/third_party/skcms" --strip-components=1
fi
apply_patch

export PKG_CONFIG_LIBDIR="$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig:$GRAPHICS_SYSROOT/usr/local/share/pkgconfig:$GRAPHICS_SYSROOT/usr/lib/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$GRAPHICS_SYSROOT"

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
    -DCMAKE_EXE_LINKER_FLAGS="${ldflags[*]}"
    -DCMAKE_INSTALL_PREFIX=/usr/local
    -DCMAKE_INSTALL_LIBDIR=lib
    -DCMAKE_BUILD_TYPE=Release
    -DCMAKE_SKIP_INSTALL_RPATH=ON
    -DCMAKE_INTERPROCEDURAL_OPTIMIZATION=OFF
    -DAKAOS_CROSS_BUILD=ON
    -DBUILD_SHARED_LIBS=ON
    -DBUILD_TESTING=OFF
    -DPROVISION_DEPENDENCIES=OFF
    -DJPEGXL_ENABLE_FUZZERS=OFF
    -DJPEGXL_ENABLE_DEVTOOLS=OFF
    -DJPEGXL_ENABLE_TOOLS=OFF
    -DJPEGXL_ENABLE_JPEGLI=OFF
    -DJPEGXL_ENABLE_JPEGLI_LIBJPEG=OFF
    -DJPEGXL_INSTALL_JPEGLI_LIBJPEG=OFF
    -DJPEGXL_ENABLE_DOXYGEN=OFF
    -DJPEGXL_ENABLE_MANPAGES=OFF
    -DJPEGXL_ENABLE_BENCHMARK=OFF
    -DJPEGXL_ENABLE_EXAMPLES=OFF
    -DJPEGXL_ENABLE_JNI=OFF
    -DJPEGXL_ENABLE_SJPEG=OFF
    -DJPEGXL_ENABLE_OPENEXR=OFF
    -DJPEGXL_ENABLE_SKCMS=ON
    -DJPEGXL_ENABLE_VIEWERS=OFF
    -DJPEGXL_ENABLE_TCMALLOC=OFF
    -DJPEGXL_ENABLE_PLUGINS=OFF
    -DJPEGXL_ENABLE_COVERAGE=OFF
    -DJPEGXL_ENABLE_TRANSCODE_JPEG=ON
    -DJPEGXL_ENABLE_BOXES=ON
    -DJPEGXL_TEST_TOOLS=OFF
    -DJPEGXL_ENABLE_AVX512=OFF
    -DJPEGXL_ENABLE_AVX512_SPR=OFF
    -DJPEGXL_ENABLE_AVX512_ZEN4=OFF
    -DJPEGXL_FORCE_SYSTEM_BROTLI=OFF
    -DJPEGXL_FORCE_SYSTEM_HWY=OFF
    -DJPEGXL_FORCE_SYSTEM_LCMS2=OFF
    -DJPEGXL_FORCE_SYSTEM_GTEST=OFF
    -DJPEGXL_BUNDLE_LIBPNG=OFF
    -DCMAKE_DISABLE_FIND_PACKAGE_PNG=ON
    -DCMAKE_HAVE_LIBC_PTHREAD=1
    -DCMAKE_THREAD_LIBS_INIT=
    -DCMAKE_HAVE_LIBATOMIC=ON
    -DATOMICS_LIBRARIES=
    -DHWY_ENABLE_INSTALL=ON
    -DHWY_ENABLE_TESTS=OFF
    -DHWY_ENABLE_EXAMPLES=OFF
    -DHWY_ENABLE_CONTRIB=OFF
    -DBROTLI_DISABLE_TESTS=ON
)

echo "[jxl] configuring upstream libjxl $VERSION ($COMMIT)"
cmake "${cmake_args[@]}" >"$BUILD_TREE/configure.log" 2>&1 || {
    tail -100 "$BUILD_TREE/configure.log" >&2
    exit 1
}
echo "[jxl] building libjxl and libjxl_threads"
# Build only the requested libraries.  Upstream also defines CLI/test targets;
# naming the two public DSOs keeps those tools and tests out of this build.
cmake --build "$BUILD_TREE" --target jxl jxl_threads --parallel "${AKAOS_JXL_BUILD_JOBS:-2}" >"$BUILD_TREE/build.log" 2>&1 || {
    tail -120 "$BUILD_TREE/build.log" >&2
    exit 1
}
DESTDIR="$GRAPHICS_SYSROOT" cmake --install "$BUILD_TREE" >"$BUILD_TREE/install.log" 2>&1 || {
    tail -60 "$BUILD_TREE/install.log" >&2
    exit 1
}

for library in libjxl.so.0.11.1 libjxl_threads.so.0.11.1 libjxl_cms.so.0.11.1; do
    path="$GRAPHICS_SYSROOT/usr/local/lib/$library"
    soname="${library%.*}"
    [[ -s "$path" && ! -L "$path" ]] || { echo "Missing real JPEG XL DSO: $path" >&2; exit 1; }
    [[ "$(llvm-readelf -h "$path" | awk '/Type:/ {print $2}')" == DYN ]] || {
        echo "JPEG XL output is not a shared ELF object: $path" >&2; exit 1;
    }
    readelf_h="$(llvm-readelf -hW "$path")"
    readelf_l="$(llvm-readelf -W -l "$path")"
    readelf_d="$(llvm-readelf -W -d "$path")"
    grep -Eq 'Class:[[:space:]]+ELF64' <<<"$readelf_h"
    grep -Eq 'Machine:[[:space:]]+Advanced Micro Devices X86-64' <<<"$readelf_h"
    grep -Fq "Library soname: [$soname]" <<<"$readelf_d"
    if grep -Eq '\((RPATH|RUNPATH)\)' <<<"$readelf_d"; then
        echo "JPEG XL output contains a host RPATH/RUNPATH: $path" >&2; exit 1
    fi
    grep -q 'GNU_RELRO' <<<"$readelf_l" || { echo "Missing GNU_RELRO in $path" >&2; exit 1; }
    grep -Eq 'GNU_STACK.*[[:space:]]RW([[:space:]]|$)' <<<"$readelf_l" || { echo "Missing non-executable stack in $path" >&2; exit 1; }
    grep -Eq 'BIND_NOW|FLAGS_1.*NOW' <<<"$readelf_d" || { echo "Missing immediate binding in $path" >&2; exit 1; }
    while read -r needed; do
        [[ -n "$needed" ]] || continue
        case "$needed" in
            libjxl.so.0.11|libjxl_threads.so.0.11|libjxl_cms.so.0.11|libbrotlienc.so.1|libbrotlidec.so.1|libbrotlicommon.so.1|libhwy.so.1|libc.so.6|libm.so.6|libpthread.so|libc++.so.1|libc++abi.so.1|libunwind.so.1) ;;
            *) echo "Unexpected runtime dependency $needed in $path" >&2; exit 1 ;;
        esac
        [[ -f "$GRAPHICS_SYSROOT/usr/local/lib/$needed" || -f "$GRAPHICS_SYSROOT/usr/lib/$needed" || -f "$BUILD_DIR/$needed" ]] || {
            echo "Missing target runtime dependency $needed" >&2; exit 1;
        }
    done < <(llvm-readelf -W -d "$path" | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p')
done
hwy_archive="$GRAPHICS_SYSROOT/usr/local/lib/libhwy.a"
[[ -s "$hwy_archive" && ! -L "$hwy_archive" ]] || { echo "Missing real Highway static archive: $hwy_archive" >&2; exit 1; }
hwy_list="$(llvm-ar t "$hwy_archive")"
hwy_hdr="$(llvm-objdump -f "$hwy_archive")"
grep -q '^abort.cc.o$' <<<"$hwy_list"
grep -q 'file format elf64-x86-64' <<<"$hwy_hdr"
for header in decode.h encode.h version.h jxl_export.h thread_parallel_runner.h \
              resizable_parallel_runner.h jxl_threads_export.h; do
    [[ -s "$GRAPHICS_SYSROOT/usr/local/include/jxl/$header" ]] || {
        echo "Missing JPEG XL header: $header" >&2; exit 1;
    }
done
pkg-config --exists libjxl libjxl_threads libjxl_cms libhwy libbrotlienc libbrotlidec
[[ "$(pkg-config --modversion libjxl)" == "$VERSION" ]]
[[ "$(pkg-config --modversion libjxl_threads)" == "$VERSION" ]]
static_libs="$(pkg-config --libs --static libjxl libjxl_threads)"
if grep -Eq -- '(^| )-l(stdc\+\+|c\+\+)( |$)' <<<"$static_libs"; then
    echo "JPEG XL pkg-config metadata selects a host C++ runtime" >&2; exit 1
fi
for required_flag in -l:libc++.so.1 -l:libc++abi.so.1 -l:libunwind.so.1 -lhwy -lbrotlidec -ljxl_cms; do
    case "$static_libs" in
        *"$required_flag"*) ;;
        *) echo "JPEG XL static pkg-config metadata lacks $required_flag" >&2; exit 1 ;;
    esac
done
jxl_syms="$(llvm-nm -D --defined-only "$GRAPHICS_SYSROOT/usr/local/lib/libjxl.so.0.11")"
jxl_th_syms="$(llvm-nm -D --defined-only "$GRAPHICS_SYSROOT/usr/local/lib/libjxl_threads.so.0.11")"
grep -Eq ' JxlEncoderVersion(@|$)' <<<"$jxl_syms"
grep -Eq ' JxlDecoderVersion(@|$)' <<<"$jxl_syms"
grep -Eq ' JxlThreadParallelRunnerCreate(@|$)' <<<"$jxl_th_syms"
grep -Eq ' JxlResizableParallelRunnerCreate(@|$)' <<<"$jxl_th_syms"
for tool in cjxl djxl jxlinfo cjpegli djpegli; do
    [[ ! -e "$GRAPHICS_SYSROOT/usr/local/bin/$tool" ]] || {
        echo "JPEG XL tools must not be installed, found $tool" >&2; exit 1;
    }
done

echo "[DONE] Upstream libjxl $VERSION and libjxl_threads for akaOS"
echo "      $GRAPHICS_SYSROOT/usr/local/lib"

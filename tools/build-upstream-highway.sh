#!/usr/bin/env bash
# Cross-build upstream Highway at PDFium's pinned revision for akaOS.
set -euo pipefail
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH
unset PKG_CONFIG_PATH PKG_CONFIG_LIBDIR PKG_CONFIG_SYSROOT_DIR
unset CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS LIBS AR RANLIB LD STRIP
unset CMAKE_GENERATOR CMAKE_TOOLCHAIN_FILE CMAKE_PREFIX_PATH
export LC_ALL=C TZ=UTC PYTHONDONTWRITEBYTECODE=1 SOURCE_DATE_EPOCH=1792683981 ZERO_AR_DATE=1

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
GRAPHICS_SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
CXX_RUNTIME="$BUILD_DIR/cxx-runtime/llvm-21.1.8/x86_64"
VERSION="1.4.0"
COMMIT="2607d3b5b0113992fe84d3848859eae13b3b52c1"
ARCHIVE_SHA256="608310301df95218053af52fa074463736d299838b472e6df2f5e2a1d59c30ab"
URL="https://chromium.googlesource.com/external/github.com/google/highway/+archive/$COMMIT.tar.gz"
CACHE_DIR="${AKAOS_HIGHWAY_CACHE_DIR:-$HOME/.cache/akaos/pdfium-support}"
WORKROOT="${AKAOS_HIGHWAY_WORKROOT:-$CACHE_DIR/highway-$VERSION/x86_64-akaos}"
ARCHIVE="$CACHE_DIR/downloads/highway-$COMMIT.tar.gz"
SOURCE_TREE="$WORKROOT/source"
BUILD_TREE="$WORKROOT/build"
PATCH_FILE="$ROOT_DIR/tools/highway-akaos.patch"
CC_WRAPPER="$ROOT_DIR/tools/akaos-cc-x86_64.sh"
LLVM_RESOURCE_DIR="${AKAOS_LLVM_RESOURCE_DIR:-/usr/lib/llvm-21/lib/clang/21/include}"
JOBS="${AKAOS_HIGHWAY_BUILD_JOBS:-2}"

fail_log() {
    local log="$1"
    echo "Highway build failed; see $log" >&2
    tail -n 100 "$log" >&2
    exit 1
}

[[ "$(uname -s)" == Linux ]] || {
    echo "Run this cross-build in Ubuntu WSL" >&2
    exit 2
}
for command_name in curl sha256sum tar make patch cmake clang clang++ llvm-ar llvm-ranlib \
                     llvm-strip llvm-readelf llvm-nm pkg-config python3 install; do
    command -v "$command_name" >/dev/null 2>&1 || {
        echo "Missing Highway build tool: $command_name" >&2
        echo "On Ubuntu: sudo apt install curl coreutils tar make patch cmake clang lld llvm pkg-config python3" >&2
        exit 2
    }
done
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || { echo "AKAOS_HIGHWAY_BUILD_JOBS must be a positive integer" >&2; exit 2; }
for required_file in "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6" \
                     "$BUILD_DIR/libc++.so.1" "$BUILD_DIR/libc++abi.so.1" \
                     "$BUILD_DIR/libunwind.so.1" \
                     "$CXX_RUNTIME/include/c++/v1/cstddef" \
                     "$CXX_RUNTIME/libakaos-compiler-builtins.a" \
                     "$CC_WRAPPER" "$LLVM_RESOURCE_DIR/stddef.h"; do
    [[ -f "$required_file" ]] || {
        echo "Missing akaOS x86_64 Highway prerequisite: $required_file" >&2
        echo "Build the akaOS x86_64 userspace and shared C++ runtime first." >&2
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

mkdir -p "$CACHE_DIR/downloads" "$WORKROOT" "$BUILD_TREE"
fetch_archive "$URL" "$ARCHIVE_SHA256" "$ARCHIVE"
PATCH_SHA256="$(sha256sum "$PATCH_FILE" | cut -d' ' -f1)"
SOURCE_STAMP="$WORKROOT/.source-$ARCHIVE_SHA256-$PATCH_SHA256"
if [[ ! -f "$SOURCE_TREE/CMakeLists.txt" || ! -f "$SOURCE_STAMP" ]]; then
    rm -rf "$SOURCE_TREE"
    mkdir -p "$SOURCE_TREE"
    # Chromium's +archive endpoint has no enclosing top-level directory.
    tar -xf "$ARCHIVE" -C "$SOURCE_TREE"
    patch --forward --batch --no-backup-if-mismatch --fuzz=0 -p1 -d "$SOURCE_TREE" -i "$PATCH_FILE"
    touch "$SOURCE_STAMP"
fi

export PKG_CONFIG_LIBDIR="$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig:$GRAPHICS_SYSROOT/usr/local/share/pkgconfig:$GRAPHICS_SYSROOT/usr/lib/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$GRAPHICS_SYSROOT"

cflags=(
    -O2 -g0 -ffunction-sections -fdata-sections
    -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC
    -ffreestanding -fno-builtin -nostdinc
    -idirafter "$LLVM_RESOURCE_DIR"
    -D__AKAOS__ -D__linux__ -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE
    -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include"
)
cxxflags=(
    -O2 -g0 -ffunction-sections -fdata-sections
    -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC
    -ffreestanding -fhosted -fno-builtin -fexceptions -frtti -nostdinc -nostdinc++
    -idirafter "$LLVM_RESOURCE_DIR"
    -I"$CXX_RUNTIME/include/c++/v1" -D_LIBCPP_PROVIDES_DEFAULT_RUNE_TABLE
    -D__AKAOS__ -D__linux__ -D_REENTRANT -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE
    -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include"
)
ldflags=(
    -nostdlib -nostdlib++ -fuse-ld=lld -Wl,--gc-sections -Wl,--no-undefined
    -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-s -Wl,--strip-all
    -Wl,-z,max-page-size=0x1000
    -L"$GRAPHICS_SYSROOT/usr/local/lib" -L"$GRAPHICS_SYSROOT/usr/lib" \
    -L"$CXX_RUNTIME" -L"$BUILD_DIR"
    -Wl,--no-as-needed
    "$BUILD_DIR/libc++.so.1" "$BUILD_DIR/libc++abi.so.1" "$BUILD_DIR/libunwind.so.1"
    "$BUILD_DIR/libm.so.6" "$BUILD_DIR/libc.so.6"
    -Wl,--whole-archive "$CXX_RUNTIME/libakaos-compiler-builtins.a" -Wl,--no-whole-archive
    -Wl,--as-needed
)

SCRIPT_SHA256="$(sha256sum "${BASH_SOURCE[0]}" | cut -d' ' -f1)"
BUILD_STAMP="$BUILD_TREE/.akaos-$ARCHIVE_SHA256-$SCRIPT_SHA256"
if [[ ! -f "$BUILD_TREE/CMakeCache.txt" || ! -f "$BUILD_STAMP" ]]; then
    echo "[highway] configuring upstream Highway $VERSION ($COMMIT) for akaOS x86_64"
    rm -rf "$BUILD_TREE"
    mkdir -p "$BUILD_TREE"
    cmake -S "$SOURCE_TREE" -B "$BUILD_TREE" -G "Unix Makefiles" \
        -DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSTEM_PROCESSOR=x86_64 \
        -DCMAKE_C_COMPILER="$CC_WRAPPER" -DCMAKE_CXX_COMPILER=clang++ \
        -DCMAKE_CXX_COMPILER_TARGET=x86_64-unknown-none-elf \
        -DCMAKE_AR="$(command -v llvm-ar)" -DCMAKE_RANLIB="$(command -v llvm-ranlib)" \
        -DCMAKE_STRIP="$(command -v llvm-strip)" \
        -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY \
        -DCMAKE_FIND_ROOT_PATH="$GRAPHICS_SYSROOT;$BUILD_DIR;$CXX_RUNTIME" \
        -DCMAKE_FIND_ROOT_PATH_MODE_PROGRAM=NEVER \
        -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY \
        -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY \
        -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=ONLY \
        -DCMAKE_PREFIX_PATH="$GRAPHICS_SYSROOT/usr;$GRAPHICS_SYSROOT/usr/local;$BUILD_DIR;$CXX_RUNTIME" \
        -DCMAKE_C_FLAGS="${cflags[*]}" -DCMAKE_CXX_FLAGS="${cxxflags[*]}" \
        -DCMAKE_SHARED_LINKER_FLAGS="${ldflags[*]}" \
        -DCMAKE_MODULE_LINKER_FLAGS="${ldflags[*]}" \
        -DCMAKE_EXE_LINKER_FLAGS="${ldflags[*]}" \
        -DCMAKE_INSTALL_PREFIX=/usr/local -DCMAKE_INSTALL_LIBDIR=lib \
        -DCMAKE_BUILD_TYPE=Release -DCMAKE_CXX_STANDARD=17 -DCMAKE_CXX_STANDARD_REQUIRED=ON \
        -DCMAKE_CXX_EXTENSIONS=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
        -DCMAKE_SKIP_INSTALL_RPATH=ON -DCMAKE_SKIP_RPATH=ON \
        -DCMAKE_INTERPROCEDURAL_OPTIMIZATION=OFF -DCMAKE_EXPORT_COMPILE_COMMANDS=ON \
        -DCMAKE_DISABLE_FIND_PACKAGE_GTest=ON -DBUILD_TESTING=OFF \
        -DBUILD_SHARED_LIBS=ON -DHWY_FORCE_STATIC_LIBS=OFF \
        -DHWY_ENABLE_INSTALL=ON -DHWY_ENABLE_CONTRIB=OFF \
        -DHWY_ENABLE_TESTS=OFF -DHWY_ENABLE_EXAMPLES=OFF \
        -DCMAKE_HAVE_LIBC_PTHREAD=1 -DCMAKE_THREAD_LIBS_INIT= \
        -DCMAKE_HAVE_LIBATOMIC=ON -DATOMICS_LIBRARIES= \
        >"$WORKROOT/configure.log" 2>&1 || fail_log "$WORKROOT/configure.log"
    touch "$BUILD_STAMP"
fi

echo "[highway] building shared library"
# Upstream also defines a host-side hwy_list_targets executable in the default
# target. Naming hwy keeps all executables, tests, examples, and contrib out.
cmake --build "$BUILD_TREE" --target hwy --parallel "$JOBS" >"$WORKROOT/build.log" 2>&1 || fail_log "$WORKROOT/build.log"
rm -f "$GRAPHICS_SYSROOT/usr/local/lib/libhwy.a"
DESTDIR="$GRAPHICS_SYSROOT" cmake --install "$BUILD_TREE" >"$WORKROOT/install.log" 2>&1 || fail_log "$WORKROOT/install.log"

python3 - "$BUILD_TREE/compile_commands.json" "$LLVM_RESOURCE_DIR" "$ROOT_DIR" \
    "$GRAPHICS_SYSROOT" "$CXX_RUNTIME" "$WORKROOT" <<'PY'
import json
import os
import pathlib
import shlex
import sys

commands_file, resource, root, sysroot, cxx, workroot = sys.argv[1:]
allowed = [os.path.realpath(p) for p in (resource, root, sysroot, cxx, workroot)]
commands = json.loads(pathlib.Path(commands_file).read_text())
compiles = 0
for entry in commands:
    args = shlex.split(entry.get("command", ""))
    if not any(arg.endswith((".c", ".cc", ".cpp", ".cxx")) for arg in args):
        continue
    compiles += 1
    for flag in ("-fPIC", "-fstack-protector-strong", "-D_FORTIFY_SOURCE=2", "-nostdinc", "-nostdinc++"):
        if flag not in args:
            raise SystemExit(f"Highway compile command lacks {flag}: {entry['file']}")
    for index, arg in enumerate(args):
        include = None
        if arg in ("-I", "-isystem", "-idirafter") and index + 1 < len(args):
            include = args[index + 1]
        elif arg.startswith(("-I", "-isystem")):
            include = arg[len("-isystem"):] if arg.startswith("-isystem") else arg[2:]
        if include and os.path.isabs(include):
            real = os.path.realpath(include)
            if not any(real == base or real.startswith(base + os.sep) for base in allowed):
                raise SystemExit(f"Highway used a non-target include path: {include}")
if not compiles:
    raise SystemExit("Highway produced no compile commands")
print(f"[PASS] Highway compile commands ({compiles}): PIC, stack protector, FORTIFY, isolated C/C++ includes")
PY

library="$GRAPHICS_SYSROOT/usr/local/lib/libhwy.so.1.4.0"
[[ -s "$library" && ! -L "$library" ]] || { echo "Missing real Highway DSO: $library" >&2; exit 1; }
header="$(llvm-readelf -hW "$library")"
programs="$(llvm-readelf -lW "$library")"
dynamic="$(llvm-readelf -dW "$library")"
sections="$(llvm-readelf -SW "$library")"
dynsyms="$(llvm-readelf --dyn-syms -W "$library")"
grep -Eq 'Class:[[:space:]]+ELF64' <<<"$header"
grep -Eq 'Type:[[:space:]]+DYN' <<<"$header"
grep -Eq 'Machine:[[:space:]]+Advanced Micro Devices X86-64' <<<"$header"
grep -Fq 'Library soname: [libhwy.so.1]' <<<"$dynamic"
grep -q 'GNU_RELRO' <<<"$programs"
grep -Eq '\(BIND_NOW\)|\(FLAGS_1\).*[[:space:]]NOW([[:space:]]|$)' <<<"$dynamic"
grep -Eq 'GNU_STACK.*[[:space:]]RW[[:space:]]+0x' <<<"$programs"
! grep -Eq '[[:space:]]\.symtab[[:space:]]' <<<"$sections"
! grep -Eq '\((RPATH|RUNPATH|TEXTREL)\)' <<<"$dynamic"
grep -Eq '(__stack_chk_fail|__stack_chk_fail_local)' <<<"$dynsyms"
while read -r needed; do
    case "$needed" in
        libc.so.6|libm.so.6|libpthread.so|libc++.so.1|libc++abi.so.1|libunwind.so.1) ;;
        *) echo "Unexpected runtime dependency $needed in $library" >&2; exit 1 ;;
    esac
    [[ -f "$GRAPHICS_SYSROOT/usr/local/lib/$needed" || -f "$GRAPHICS_SYSROOT/usr/lib/$needed" || -f "$BUILD_DIR/$needed" ]] || {
        echo "Missing target runtime dependency $needed" >&2; exit 1;
    }
done < <(awk '/NEEDED/ {gsub(/[][]/, "", $NF); print $NF}' <<<"$dynamic")
for runtime in libc++.so.1 libc++abi.so.1 libunwind.so.1; do
    grep -Fq "[$runtime]" <<<"$dynamic" || { echo "Highway DSO does not use akaOS $runtime" >&2; exit 1; }
done

base_header="$GRAPHICS_SYSROOT/usr/local/include/hwy/base.h"
for required_file in "$base_header" "$GRAPHICS_SYSROOT/usr/local/include/hwy/highway.h" \
                     "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/libhwy.pc" \
                     "$GRAPHICS_SYSROOT/usr/local/lib/cmake/hwy/hwy-config.cmake"; do
    [[ -s "$required_file" ]] || { echo "Missing Highway install file: $required_file" >&2; exit 1; }
done
grep -Eq '^#define HWY_MAJOR 1$' "$base_header"
grep -Eq '^#define HWY_MINOR 4$' "$base_header"
grep -Eq '^#define HWY_PATCH 0$' "$base_header"
hwy_syms="$(llvm-nm -D -C --defined-only "$library")"
grep -Eq 'hwy::SupportedTargets()|_ZN3hwy16SupportedTargetsEv' <<<"$hwy_syms"
pkg-config --exists libhwy
[[ "$(pkg-config --modversion libhwy)" == "$VERSION" ]]
metadata="$(pkg-config --cflags --libs libhwy)"
[[ "$metadata" == *"$GRAPHICS_SYSROOT/usr/local/include"* && "$metadata" == *"-lhwy"* \
   && "$metadata" == *"-DHWY_SHARED_DEFINE"* ]]
[[ ! -e "$GRAPHICS_SYSROOT/usr/local/lib/libhwy.a" \
   && ! -e "$GRAPHICS_SYSROOT/usr/local/lib/libhwy_contrib.so.1" \
   && ! -e "$GRAPHICS_SYSROOT/usr/local/lib/libhwy_test.so.1" ]]
[[ ! -e "$GRAPHICS_SYSROOT/usr/local/bin/hwy_list_targets" ]]

echo "[PASS] libhwy.so.1: ELF64 x86_64, full RELRO/NOW, NX stack, stripped, stack protector, akaOS C++ runtime"
echo "[PASS] pkg-config libhwy $VERSION ($COMMIT): $metadata"
echo "[DONE] Upstream Highway $VERSION installed in $GRAPHICS_SYSROOT/usr/local"

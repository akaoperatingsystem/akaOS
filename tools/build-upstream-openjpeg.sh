#!/usr/bin/env bash
# Cross-build upstream OpenJPEG for PDFium on akaOS with Clang/LLD.
set -euo pipefail
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH
unset PKG_CONFIG_PATH PKG_CONFIG_LIBDIR PKG_CONFIG_SYSROOT_DIR
unset CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS LIBS AR RANLIB LD STRIP
unset CMAKE_GENERATOR CMAKE_TOOLCHAIN_FILE CMAKE_PREFIX_PATH
export LC_ALL=C TZ=UTC PYTHONDONTWRITEBYTECODE=1 SOURCE_DATE_EPOCH=1792683981 ZERO_AR_DATE=1

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
GRAPHICS_SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
VERSION="2.5.3"
ARCHIVE_SHA256="368fe0468228e767433c9ebdea82ad9d801a3ad1e4234421f352c8b06e7aa707"
URL="https://github.com/uclouvain/openjpeg/archive/refs/tags/v$VERSION.tar.gz"
CACHE_DIR="${AKAOS_OPENJPEG_CACHE_DIR:-$HOME/.cache/akaos/pdfium-support}"
WORKROOT="${AKAOS_OPENJPEG_WORKROOT:-$CACHE_DIR/openjpeg-$VERSION/x86_64-akaos}"
ARCHIVE="$CACHE_DIR/downloads/openjpeg-$VERSION.tar.gz"
SOURCE_TREE="$WORKROOT/source"
BUILD_TREE="$WORKROOT/build"
CC_WRAPPER="$ROOT_DIR/tools/akaos-cc-x86_64.sh"
LLVM_RESOURCE_DIR="${AKAOS_LLVM_RESOURCE_DIR:-/usr/lib/llvm-21/lib/clang/21/include}"
JOBS="${AKAOS_OPENJPEG_BUILD_JOBS:-2}"

fail_log() {
    local log="$1"
    echo "OpenJPEG build failed; see $log" >&2
    tail -n 80 "$log" >&2
    exit 1
}

[[ "$(uname -s)" == Linux ]] || {
    echo "Run this cross-build in Ubuntu WSL" >&2
    exit 2
}
for command_name in curl sha256sum tar make patch cmake clang llvm-ar llvm-ranlib \
                     llvm-strip llvm-readelf llvm-nm pkg-config python3 install; do
    command -v "$command_name" >/dev/null 2>&1 || {
        echo "Missing OpenJPEG build tool: $command_name" >&2
        echo "On Ubuntu: sudo apt install curl coreutils tar make patch cmake clang lld llvm pkg-config python3" >&2
        exit 2
    }
done
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || { echo "AKAOS_OPENJPEG_BUILD_JOBS must be a positive integer" >&2; exit 2; }
for required_file in "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6" \
                     "$CC_WRAPPER" "$LLVM_RESOURCE_DIR/stddef.h"; do
    [[ -f "$required_file" ]] || {
        echo "Missing akaOS x86_64 OpenJPEG prerequisite: $required_file" >&2
        echo "Build the akaOS x86_64 userspace first." >&2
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
SOURCE_STAMP="$WORKROOT/.source-$ARCHIVE_SHA256"
if [[ ! -f "$SOURCE_TREE/CMakeLists.txt" || ! -f "$SOURCE_STAMP" ]]; then
    rm -rf "$SOURCE_TREE"
    mkdir -p "$SOURCE_TREE"
    tar -xf "$ARCHIVE" -C "$SOURCE_TREE" --strip-components=1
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
ldflags=(
    -nostdlib -fuse-ld=lld -Wl,--gc-sections -Wl,--no-undefined
    -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-s -Wl,--strip-all
    -Wl,-z,max-page-size=0x1000
    -L"$BUILD_TREE/target-lib" -L"$GRAPHICS_SYSROOT/usr/local/lib" \
    -L"$GRAPHICS_SYSROOT/usr/lib" -L"$BUILD_DIR"
    -Wl,--no-as-needed "$BUILD_DIR/libm.so.6" "$BUILD_DIR/libc.so.6" -Wl,--as-needed
)

# OpenJPEG's core target links with the unversioned name "m". akaOS ships the
# real DSO as libm.so.6; this build-local linker name resolves only to that DSO.
mkdir -p "$BUILD_TREE/target-lib"
ln -sfn "$BUILD_DIR/libm.so.6" "$BUILD_TREE/target-lib/libm.so"

SCRIPT_SHA256="$(sha256sum "${BASH_SOURCE[0]}" | cut -d' ' -f1)"
BUILD_STAMP="$BUILD_TREE/.akaos-$ARCHIVE_SHA256-$SCRIPT_SHA256"
if [[ ! -f "$BUILD_TREE/CMakeCache.txt" || ! -f "$BUILD_STAMP" ]]; then
    echo "[openjpeg] configuring upstream OpenJPEG $VERSION for akaOS x86_64"
    rm -rf "$BUILD_TREE"
    mkdir -p "$BUILD_TREE/target-lib"
    ln -sfn "$BUILD_DIR/libm.so.6" "$BUILD_TREE/target-lib/libm.so"
    cmake -S "$SOURCE_TREE" -B "$BUILD_TREE" -G "Unix Makefiles" \
        -DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSTEM_PROCESSOR=x86_64 \
        -DCMAKE_C_COMPILER="$CC_WRAPPER" \
        -DCMAKE_AR="$(command -v llvm-ar)" -DCMAKE_RANLIB="$(command -v llvm-ranlib)" \
        -DCMAKE_STRIP="$(command -v llvm-strip)" \
        -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY \
        -DCMAKE_FIND_ROOT_PATH="$GRAPHICS_SYSROOT;$BUILD_DIR" \
        -DCMAKE_FIND_ROOT_PATH_MODE_PROGRAM=NEVER \
        -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY \
        -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY \
        -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=ONLY \
        -DCMAKE_PREFIX_PATH="$GRAPHICS_SYSROOT/usr;$GRAPHICS_SYSROOT/usr/local;$BUILD_DIR" \
        -DCMAKE_C_FLAGS="${cflags[*]}" \
        -DCMAKE_SHARED_LINKER_FLAGS="${ldflags[*]}" \
        -DCMAKE_MODULE_LINKER_FLAGS="${ldflags[*]}" \
        -DCMAKE_EXE_LINKER_FLAGS="${ldflags[*]}" \
        -DCMAKE_INSTALL_PREFIX=/usr/local -DCMAKE_INSTALL_LIBDIR=lib \
        -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_STANDARD=11 \
        -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DCMAKE_SKIP_INSTALL_RPATH=ON \
        -DCMAKE_SKIP_RPATH=ON -DCMAKE_INTERPROCEDURAL_OPTIMIZATION=OFF \
        -DCMAKE_EXPORT_COMPILE_COMMANDS=ON -DCMAKE_DISABLE_FIND_PACKAGE_GTest=ON \
        -DBUILD_SHARED_LIBS=ON -DBUILD_STATIC_LIBS=OFF -DBUILD_TESTING=OFF \
        -DBUILD_CODEC=OFF -DBUILD_THIRDPARTY=OFF -DBUILD_JPIP=OFF \
        -DBUILD_JPIP_SERVER=OFF -DBUILD_VIEWER=OFF -DBUILD_JAVA=OFF \
        -DBUILD_DOC=OFF -DBUILD_UNIT_TESTS=OFF -DBUILD_LUTS_GENERATOR=OFF \
        -DOPJ_USE_THREAD=ON -DCMAKE_HAVE_LIBC_PTHREAD=1 \
        -DCMAKE_THREAD_LIBS_INIT= -DCMAKE_USE_PTHREADS_INIT=TRUE \
        -DTHREADS_PREFER_PTHREAD_FLAG=OFF >"$WORKROOT/configure.log" 2>&1 || fail_log "$WORKROOT/configure.log"
    touch "$BUILD_STAMP"
fi

echo "[openjpeg] building shared library"
cmake --build "$BUILD_TREE" --target openjp2 --parallel "$JOBS" >"$WORKROOT/build.log" 2>&1 || fail_log "$WORKROOT/build.log"
DESTDIR="$GRAPHICS_SYSROOT" cmake --install "$BUILD_TREE" >"$WORKROOT/install.log" 2>&1 || fail_log "$WORKROOT/install.log"

python3 - "$BUILD_TREE/compile_commands.json" "$LLVM_RESOURCE_DIR" "$ROOT_DIR" \
    "$GRAPHICS_SYSROOT" "$WORKROOT" <<'PY'
import json
import os
import pathlib
import shlex
import sys

commands_file, resource, root, sysroot, workroot = sys.argv[1:]
allowed = [os.path.realpath(p) for p in (resource, root, sysroot, workroot)]
commands = json.loads(pathlib.Path(commands_file).read_text())
compiles = 0
for entry in commands:
    args = shlex.split(entry.get("command", ""))
    if not any(arg.endswith((".c", ".cc", ".cpp", ".cxx")) for arg in args):
        continue
    compiles += 1
    for flag in ("-fPIC", "-fstack-protector-strong", "-D_FORTIFY_SOURCE=2", "-nostdinc"):
        if flag not in args:
            raise SystemExit(f"OpenJPEG compile command lacks {flag}: {entry['file']}")
    for index, arg in enumerate(args):
        include = None
        if arg in ("-I", "-isystem", "-idirafter") and index + 1 < len(args):
            include = args[index + 1]
        elif arg.startswith(("-I", "-isystem")):
            include = arg[len("-isystem"):] if arg.startswith("-isystem") else arg[2:]
        if include and os.path.isabs(include):
            real = os.path.realpath(include)
            if not any(real == base or real.startswith(base + os.sep) for base in allowed):
                raise SystemExit(f"OpenJPEG used a non-target include path: {include}")
if not compiles:
    raise SystemExit("OpenJPEG produced no compile commands")
print(f"[PASS] OpenJPEG compile commands ({compiles}): PIC, stack protector, FORTIFY, isolated includes")
PY

library="$GRAPHICS_SYSROOT/usr/local/lib/libopenjp2.so.2.5.3"
[[ -s "$library" && ! -L "$library" ]] || { echo "Missing real OpenJPEG DSO: $library" >&2; exit 1; }
header="$(llvm-readelf -hW "$library")"
programs="$(llvm-readelf -lW "$library")"
dynamic="$(llvm-readelf -dW "$library")"
sections="$(llvm-readelf -SW "$library")"
dynsyms="$(llvm-readelf --dyn-syms -W "$library")"
grep -Eq 'Class:[[:space:]]+ELF64' <<<"$header"
grep -Eq 'Type:[[:space:]]+DYN' <<<"$header"
grep -Eq 'Machine:[[:space:]]+Advanced Micro Devices X86-64' <<<"$header"
grep -Fq 'Library soname: [libopenjp2.so.7]' <<<"$dynamic"
grep -q 'GNU_RELRO' <<<"$programs"
grep -Eq '\(BIND_NOW\)|\(FLAGS_1\).*[[:space:]]NOW([[:space:]]|$)' <<<"$dynamic"
grep -Eq 'GNU_STACK.*[[:space:]]RW[[:space:]]+0x' <<<"$programs"
! grep -Eq '[[:space:]]\.symtab[[:space:]]' <<<"$sections"
! grep -Eq '\((RPATH|RUNPATH|TEXTREL)\)' <<<"$dynamic"
grep -Eq '(__stack_chk_fail|__stack_chk_fail_local)' <<<"$dynsyms"
while read -r needed; do
    case "$needed" in
        libc.so.6|libm.so.6|libpthread.so) ;;
        *) echo "Unexpected runtime dependency $needed in $library" >&2; exit 1 ;;
    esac
    [[ -f "$GRAPHICS_SYSROOT/usr/local/lib/$needed" || -f "$GRAPHICS_SYSROOT/usr/lib/$needed" || -f "$BUILD_DIR/$needed" ]] || {
        echo "Missing target runtime dependency $needed" >&2; exit 1;
    }
done < <(awk '/NEEDED/ {gsub(/[][]/, "", $NF); print $NF}' <<<"$dynamic")

INCLUDE_SUBDIR="openjpeg-${VERSION%.*}"
config_header="$GRAPHICS_SYSROOT/usr/local/include/$INCLUDE_SUBDIR/opj_config.h"
for required_file in "$GRAPHICS_SYSROOT/usr/local/include/$INCLUDE_SUBDIR/openjpeg.h" \
                     "$config_header" "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/libopenjp2.pc"; do
    [[ -s "$required_file" ]] || { echo "Missing OpenJPEG install file: $required_file" >&2; exit 1; }
done
grep -Eq '^#define OPJ_VERSION_MAJOR 2$' "$config_header"
grep -Eq '^#define OPJ_VERSION_MINOR 5$' "$config_header"
grep -Eq '^#define OPJ_VERSION_BUILD 3$' "$config_header"
llvm-nm -D --defined-only "$library" | grep ' opj_version$' >/dev/null
llvm-nm -D --defined-only "$library" | grep ' opj_create_decompress$' >/dev/null
pkg-config --exists libopenjp2
[[ "$(pkg-config --modversion libopenjp2)" == "$VERSION" ]]
metadata="$(pkg-config --cflags --libs libopenjp2)"
[[ "$metadata" == *"$GRAPHICS_SYSROOT/usr/local/include/$INCLUDE_SUBDIR"* && "$metadata" == *"-lopenjp2"* ]]
[[ ! -e "$GRAPHICS_SYSROOT/usr/local/lib/libopenjp2.a" ]]
for tool in opj_compress opj_decompress opj_dump; do
    [[ ! -e "$GRAPHICS_SYSROOT/usr/local/bin/$tool" ]] || {
        echo "OpenJPEG tools must not be installed, found $tool" >&2; exit 1;
    }
done

echo "[PASS] libopenjp2.so.7: ELF64 x86_64, full RELRO/NOW, NX stack, stripped, stack protector"
echo "[PASS] pkg-config libopenjp2 $VERSION: $metadata"
echo "[DONE] Upstream OpenJPEG $VERSION installed in $GRAPHICS_SYSROOT/usr/local"

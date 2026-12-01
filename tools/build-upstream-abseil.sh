#!/usr/bin/env bash
# Cross-build upstream Abseil at PDFium's pinned revision for akaOS.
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
VERSION="head"
COMMIT="56722f9eb6f40fb1a140caffd36e8f1f61b57aaf"
ARCHIVE_SHA256="6e062b47b1996447764c3d9d97edfff37e9c5100b554381bf57e71afc23d3f13"
URL="https://chromium.googlesource.com/chromium/src/third_party/abseil-cpp/+archive/$COMMIT.tar.gz"
CACHE_DIR="${AKAOS_ABSEIL_CACHE_DIR:-$HOME/.cache/akaos/pdfium-support}"
WORKROOT="${AKAOS_ABSEIL_WORKROOT:-$CACHE_DIR/abseil-$COMMIT/x86_64-akaos}"
ARCHIVE="$CACHE_DIR/downloads/abseil-$COMMIT.tar.gz"
SOURCE_TREE="$WORKROOT/source"
BUILD_TREE="$WORKROOT/build"
CC_WRAPPER="$ROOT_DIR/tools/akaos-cc-x86_64.sh"
PATCH_FILE="$ROOT_DIR/tools/abseil-akaos.patch"
LLVM_RESOURCE_DIR="${AKAOS_LLVM_RESOURCE_DIR:-/usr/lib/llvm-21/lib/clang/21/include}"
JOBS="${AKAOS_ABSEIL_BUILD_JOBS:-2}"

fail_log() {
    local log="$1"
    echo "Abseil build failed; see $log" >&2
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
        echo "Missing Abseil build tool: $command_name" >&2
        echo "On Ubuntu: sudo apt install curl coreutils tar make patch cmake clang lld llvm pkg-config python3" >&2
        exit 2
    }
done
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || { echo "AKAOS_ABSEIL_BUILD_JOBS must be a positive integer" >&2; exit 2; }
for required_file in "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6" \
                     "$BUILD_DIR/libc++.so.1" "$BUILD_DIR/libc++abi.so.1" \
                     "$BUILD_DIR/libunwind.so.1" \
                     "$CXX_RUNTIME/include/c++/v1/cstddef" \
                     "$CXX_RUNTIME/libakaos-compiler-builtins.a" \
                     "$CC_WRAPPER" "$PATCH_FILE" "$LLVM_RESOURCE_DIR/stddef.h"; do
    [[ -f "$required_file" ]] || {
        echo "Missing akaOS x86_64 Abseil prerequisite: $required_file" >&2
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

apply_patch() {
    local marker="$SOURCE_TREE/.akaos-abseil-patched"
    if [[ -f "$marker" ]] && grep -q '!defined(__AKAOS__)' "$SOURCE_TREE/absl/base/config.h"; then
        return
    fi
    if patch --dry-run --forward --batch --fuzz=0 -p1 -d "$SOURCE_TREE" -i "$PATCH_FILE" >/dev/null 2>&1; then
        patch --forward --batch --no-backup-if-mismatch --fuzz=0 -p1 -d "$SOURCE_TREE" -i "$PATCH_FILE"
    elif ! patch --dry-run --reverse --batch --fuzz=0 -p1 -d "$SOURCE_TREE" -i "$PATCH_FILE" >/dev/null 2>&1; then
        echo "Abseil source does not match tools/abseil-akaos.patch; remove $WORKROOT and retry" >&2
        exit 1
    fi
    touch "$marker"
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
    touch "$SOURCE_STAMP"
fi
apply_patch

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
BUILD_STAMP="$BUILD_TREE/.akaos-$ARCHIVE_SHA256-$PATCH_SHA256-$SCRIPT_SHA256"
if [[ ! -f "$BUILD_TREE/CMakeCache.txt" || ! -f "$BUILD_STAMP" ]]; then
    echo "[abseil] configuring upstream Abseil $VERSION ($COMMIT) for akaOS x86_64"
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
        -DCMAKE_BUILD_TYPE=Release -DCMAKE_CXX_STANDARD=20 -DCMAKE_CXX_STANDARD_REQUIRED=ON \
        -DCMAKE_CXX_EXTENSIONS=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
        -DCMAKE_SKIP_INSTALL_RPATH=ON -DCMAKE_SKIP_RPATH=ON \
        -DCMAKE_INTERPROCEDURAL_OPTIMIZATION=OFF -DCMAKE_EXPORT_COMPILE_COMMANDS=ON \
        -DCMAKE_DISABLE_FIND_PACKAGE_GTest=ON -DBUILD_TESTING=OFF \
        -DBUILD_SHARED_LIBS=ON -DABSL_ENABLE_INSTALL=ON \
        -DABSL_BUILD_TESTING=OFF -DABSL_BUILD_TEST_HELPERS=OFF \
        -DABSL_FIND_GOOGLETEST=OFF -DABSL_BUILD_MONOLITHIC_SHARED_LIBS=OFF \
        -DABSL_PROPAGATE_CXX_STD=ON -DABSL_USE_SYSTEM_INCLUDES=ON \
        -DLIBRT= -DCMAKE_HAVE_LIBC_PTHREAD=1 -DCMAKE_THREAD_LIBS_INIT= \
        -DCMAKE_USE_PTHREADS_INIT=TRUE -DTHREADS_PREFER_PTHREAD_FLAG=OFF \
        -DCMAKE_HAVE_LIBATOMIC=ON -DATOMICS_LIBRARIES= \
        >"$WORKROOT/configure.log" 2>&1 || fail_log "$WORKROOT/configure.log"
    touch "$BUILD_STAMP"
fi

echo "[abseil] building shared libraries"
cmake --build "$BUILD_TREE" --parallel "$JOBS" >"$WORKROOT/build.log" 2>&1 || fail_log "$WORKROOT/build.log"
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
            raise SystemExit(f"Abseil compile command lacks {flag}: {entry['file']}")
    for index, arg in enumerate(args):
        include = None
        if arg in ("-I", "-isystem", "-idirafter") and index + 1 < len(args):
            include = args[index + 1]
        elif arg.startswith(("-I", "-isystem")):
            include = arg[len("-isystem"):] if arg.startswith("-isystem") else arg[2:]
        if include and os.path.isabs(include):
            real = os.path.realpath(include)
            if not any(real == base or real.startswith(base + os.sep) for base in allowed):
                raise SystemExit(f"Abseil used a non-target include path: {include}")
if not compiles:
    raise SystemExit("Abseil produced no compile commands")
print(f"[PASS] Abseil compile commands ({compiles}): PIC, stack protector, FORTIFY, isolated C/C++ includes")
PY

shopt -s nullglob
libraries=( "$GRAPHICS_SYSROOT/usr/local/lib"/libabsl_*.so.0 )
((${#libraries[@]} > 0)) || { echo "Abseil install produced no real shared libraries" >&2; exit 1; }
stack_protected=0
fortified=0
for library in "${libraries[@]}"; do
    [[ -s "$library" && ! -L "$library" ]] || { echo "Missing real Abseil DSO: $library" >&2; exit 1; }
    header="$(llvm-readelf -hW "$library")"
    programs="$(llvm-readelf -lW "$library")"
    dynamic="$(llvm-readelf -dW "$library")"
    sections="$(llvm-readelf -SW "$library")"
    dynsyms="$(llvm-readelf --dyn-syms -W "$library")"
    soname="$(basename "$library")"
    grep -Eq 'Class:[[:space:]]+ELF64' <<<"$header"
    grep -Eq 'Type:[[:space:]]+DYN' <<<"$header"
    grep -Eq 'Machine:[[:space:]]+Advanced Micro Devices X86-64' <<<"$header"
    grep -Fq "Library soname: [$soname]" <<<"$dynamic"
    grep -q 'GNU_RELRO' <<<"$programs"
    grep -Eq '\(BIND_NOW\)|\(FLAGS_1\).*[[:space:]]NOW([[:space:]]|$)' <<<"$dynamic"
    grep -Eq 'GNU_STACK.*[[:space:]]RW[[:space:]]+0x' <<<"$programs"
    ! grep -Eq '[[:space:]]\.symtab[[:space:]]' <<<"$sections"
    ! grep -Eq '\((RPATH|RUNPATH|TEXTREL)\)' <<<"$dynamic"
    grep -Eq '(__stack_chk_fail|__stack_chk_fail_local)' <<<"$dynsyms" && stack_protected=1
    grep -Eq '__(memcpy|memmove|memset|snprintf|sprintf|strcpy|strcat)_chk' <<<"$dynsyms" && fortified=1
    while read -r needed; do
        case "$needed" in
            libabsl_*.so.0|libc.so.6|libm.so.6|libpthread.so|libc++.so.1|libc++abi.so.1|libunwind.so.1) ;;
            *) echo "Unexpected runtime dependency $needed in $library" >&2; exit 1 ;;
        esac
        [[ -f "$GRAPHICS_SYSROOT/usr/local/lib/$needed" || -f "$GRAPHICS_SYSROOT/usr/lib/$needed" || -f "$BUILD_DIR/$needed" ]] || {
            echo "Missing target runtime dependency $needed" >&2; exit 1;
        }
    done < <(awk '/NEEDED/ {gsub(/[][]/, "", $NF); print $NF}' <<<"$dynamic")
done
((stack_protected == 1)) || { echo "No Abseil DSO contains a stack-protector reference" >&2; exit 1; }
((fortified == 1)) || { echo "No Abseil DSO contains a FORTIFY runtime reference" >&2; exit 1; }
echo "[PASS] ${#libraries[@]} Abseil DSOs: ELF64 x86_64, full RELRO/NOW, NX stack, stripped, target-only dependencies"
echo "[PASS] Abseil artifact references: stack protector and FORTIFY"

for required_file in "$GRAPHICS_SYSROOT/usr/local/include/absl/base/config.h" \
                     "$GRAPHICS_SYSROOT/usr/local/include/absl/container/flat_hash_set.h" \
                     "$GRAPHICS_SYSROOT/usr/local/include/absl/container/inlined_vector.h" \
                     "$GRAPHICS_SYSROOT/usr/local/include/absl/cleanup/cleanup.h" \
                     "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/absl_base.pc" \
                     "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/absl_flat_hash_set.pc" \
                     "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/absl_inlined_vector.pc" \
                     "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/absl_cleanup.pc"; do
    [[ -s "$required_file" ]] || { echo "Missing Abseil install file: $required_file" >&2; exit 1; }
done
cmp "$SOURCE_TREE/absl/base/config.h" "$GRAPHICS_SYSROOT/usr/local/include/absl/base/config.h"
cmp "$SOURCE_TREE/absl/container/flat_hash_set.h" "$GRAPHICS_SYSROOT/usr/local/include/absl/container/flat_hash_set.h"
cmp "$SOURCE_TREE/absl/container/inlined_vector.h" "$GRAPHICS_SYSROOT/usr/local/include/absl/container/inlined_vector.h"
cmp "$SOURCE_TREE/absl/cleanup/cleanup.h" "$GRAPHICS_SYSROOT/usr/local/include/absl/cleanup/cleanup.h"
absl_base_syms="$(llvm-nm -D -C --defined-only "$GRAPHICS_SYSROOT/usr/local/lib/libabsl_base.so.0")"
grep -Fq 'absl::' <<<"$absl_base_syms"
pkg-config --exists absl_base absl_flat_hash_set absl_inlined_vector absl_cleanup
for module in absl_base absl_flat_hash_set absl_inlined_vector absl_cleanup; do
    [[ "$(pkg-config --modversion "$module")" == "$VERSION" ]] || {
        echo "Unexpected Abseil pkg-config version for $module" >&2; exit 1;
    }
done
metadata="$(pkg-config --cflags --libs absl_flat_hash_set absl_inlined_vector absl_cleanup)"
[[ "$metadata" == *"$GRAPHICS_SYSROOT/usr/local/include"* && "$metadata" == *"-labsl_raw_hash_set"* && "$metadata" == *"-labsl_base"* ]]
[[ "$metadata" != *"-lstdc++"* && "$metadata" != *"-lc++"* ]]
[[ -z "$(find "$GRAPHICS_SYSROOT/usr/local/lib" -maxdepth 1 -name 'libabsl_*.a' -print -quit)" ]]
[[ -z "$(find "$GRAPHICS_SYSROOT/usr/local/bin" -maxdepth 1 -iname '*absl*' -print -quit)" ]]

echo "[PASS] pkg-config Abseil $VERSION ($COMMIT): $metadata"
echo "[DONE] Upstream Abseil $COMMIT installed in $GRAPHICS_SYSROOT/usr/local"

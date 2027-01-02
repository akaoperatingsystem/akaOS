#!/usr/bin/env bash
# Cross-build upstream XZ Utils/liblzma for the akaOS x86_64 userspace.
set -euo pipefail
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH
unset PKG_CONFIG_PATH PKG_CONFIG_LIBDIR PKG_CONFIG_SYSROOT_DIR
unset CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS LIBS AR RANLIB LD STRIP
export LC_ALL=C TZ=UTC PYTHONDONTWRITEBYTECODE=1 SOURCE_DATE_EPOCH=1792683981 ZERO_AR_DATE=1
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
SOURCE_ROOT="$BUILD_DIR/upstream-source"
WORKROOT="${AKAOS_LIBLZMA_WORKROOT:-$HOME/.cache/akaos/liblzma-5.8.1/x86_64-akaos}"
SOURCE_DIR="$WORKROOT/source"
ARCHIVE="$SOURCE_ROOT/xz-5.8.1.tar.xz"
CACHE_ARCHIVE="${AKAOS_FILEMANAGER_SOURCE_CACHE:-$HOME/.cache/akaos/filemanager-sources}/xz-5.8.1.tar.xz"
BUILD_TREE="$WORKROOT/build"
SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
VERSION=5.8.1
SHA256=0b54f79df85912504de0b14aec7971e3f964491af1812d83447005807513cd9e
URL=https://github.com/tukaani-project/xz/releases/download/v5.8.1/xz-5.8.1.tar.xz
LLVM_RESOURCE_DIR="${AKAOS_LLVM_RESOURCE_DIR:-/usr/lib/llvm-21/lib/clang/21/include}"
JOBS="${AKAOS_LIBLZMA_BUILD_JOBS:-4}"

fail() { printf '[liblzma] %s\n' "$*" >&2; exit 1; }
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || fail 'AKAOS_LIBLZMA_BUILD_JOBS must be a positive integer'
for tool in curl sha256sum tar cmake clang llvm-ar llvm-ranlib llvm-nm llvm-readelf pkg-config install; do
    command -v "$tool" >/dev/null 2>&1 || fail "missing build tool: $tool"
done
for prerequisite in "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6"; do
    [[ -f "$prerequisite" ]] || fail "missing akaOS runtime: $prerequisite"
done
[[ -f "$LLVM_RESOURCE_DIR/stddef.h" ]] || fail "missing Clang resource headers: $LLVM_RESOURCE_DIR"

mkdir -p "$SOURCE_ROOT" "$(dirname "$SOURCE_DIR")" "$BUILD_TREE" "$SYSROOT/usr/local/lib/pkgconfig"
if [[ ! -s "$ARCHIVE" ]]; then
    if [[ -s "$CACHE_ARCHIVE" ]]; then
        cp "$CACHE_ARCHIVE" "$ARCHIVE.part"
    else
        curl -fL --retry 3 --max-time 600 "$URL" -o "$ARCHIVE.part"
    fi
    mv "$ARCHIVE.part" "$ARCHIVE"
fi
printf '%s  %s\n' "$SHA256" "$ARCHIVE" | sha256sum -c - >/dev/null || fail 'archive checksum mismatch'
if [[ ! -f "$SOURCE_DIR/CMakeLists.txt" ]]; then
    rm -rf "$SOURCE_DIR"
    mkdir -p "$SOURCE_DIR"
    tar -xf "$ARCHIVE" -C "$SOURCE_DIR" --strip-components=1
fi
touch "$SOURCE_DIR/.akaos-extracted"

export PKG_CONFIG_LIBDIR="$SYSROOT/usr/local/lib/pkgconfig:$SYSROOT/usr/lib/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$SYSROOT"
CMAKE_ARGS=(
    -DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSTEM_PROCESSOR=x86_64
    -DCMAKE_C_COMPILER=clang -DCMAKE_C_COMPILER_TARGET=x86_64-unknown-none-elf
    -DCMAKE_AR="$(command -v llvm-ar)" -DCMAKE_RANLIB="$(command -v llvm-ranlib)"
    -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_FLAGS_RELEASE='-Os -DNDEBUG'
    -DCMAKE_INSTALL_PREFIX=/usr/local -DCMAKE_INSTALL_LIBDIR=lib
    -DCMAKE_INSTALL_RPATH= -DCMAKE_SKIP_RPATH=ON
    -DCMAKE_FIND_ROOT_PATH="$SYSROOT"
    -DCMAKE_FIND_ROOT_PATH_MODE_PROGRAM=NEVER
    -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY
    -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY
    -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=ONLY
    -DBUILD_SHARED_LIBS=ON -DBUILD_STATIC_LIBS=OFF -DXZ_SYMBOL_VERSIONING=no
    -DXZ_TOOLS=OFF -DXZ_TOOL_XZDEC=OFF -DXZ_TOOL_LZMADEC=OFF -DXZ_TOOL_LZMAINFO=OFF -DXZ_TESTS=OFF -DXZ_DOC=OFF -DENABLE_NLS=OFF
    "-DCMAKE_C_FLAGS=-Os -g0 -ffunction-sections -fdata-sections -ffreestanding -fno-builtin -fno-strict-aliasing -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC -mno-red-zone -mcmodel=small -nostdinc -idirafter $LLVM_RESOURCE_DIR -D__AKAOS__ -I$ROOT_DIR/sdk/include -I$ROOT_DIR/userspace/libc/include -ffile-prefix-map=$ROOT_DIR=/akaos"
    '-DCMAKE_SHARED_LINKER_FLAGS=-nostdlib -fuse-ld=lld -Wl,--no-undefined -Wl,--gc-sections -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-z,max-page-size=0x1000 -Wl,-s -Wl,--strip-all'
    "-DCMAKE_C_STANDARD_LIBRARIES=$BUILD_DIR/libm.so.6 $BUILD_DIR/libc.so.6"
)
cmake -S "$SOURCE_DIR" -B "$BUILD_TREE" "${CMAKE_ARGS[@]}" >"$BUILD_TREE/configure.log" 2>&1 || {
    tail -n 80 "$BUILD_TREE/configure.log" >&2; fail 'CMake configuration failed';
}
cmake --build "$BUILD_TREE" --target liblzma --parallel "$JOBS" >"$BUILD_TREE/build.log" 2>&1 || {
    tail -n 80 "$BUILD_TREE/build.log" >&2; fail 'liblzma compilation failed';
}
DESTDIR="$SYSROOT" cmake --install "$BUILD_TREE" >"$BUILD_TREE/install.log" 2>&1 || {
    tail -n 80 "$BUILD_TREE/install.log" >&2; fail 'liblzma installation failed';
}

verify_library() {
    local library="$1" soname="$2" symbol="$3"
    local header programs dynamic sections dynsyms needed
    [[ -f "$library" ]] || fail "missing output library: $library"
    header="$(llvm-readelf -hW "$library")"
    programs="$(llvm-readelf -lW "$library")"
    dynamic="$(llvm-readelf -dW "$library")"
    sections="$(llvm-readelf -SW "$library")"
    dynsyms="$(llvm-readelf --dyn-syms -W "$library")"
    grep -Eq 'Type:[[:space:]]+DYN' <<<"$header" || fail "$library is not a shared object"
    grep -Eq 'Machine:[[:space:]]+Advanced Micro Devices X86-64' <<<"$header" || fail "$library has the wrong architecture"
    grep -Fq "Library soname: [$soname]" <<<"$dynamic" || fail "$library has the wrong SONAME"
    grep -q 'GNU_RELRO' <<<"$programs" || fail "$library lacks GNU_RELRO"
    grep -Eq '\(BIND_NOW\)|\(FLAGS_1\).*[[:space:]]NOW([[:space:]]|$)' <<<"$dynamic" || fail "$library lacks BIND_NOW"
    grep -Eq 'GNU_STACK.*[[:space:]]RW[[:space:]]+0x' <<<"$programs" || fail "$library lacks a non-executable stack"
    if grep -Eq '[[:space:]]\.symtab[[:space:]]' <<<"$sections"; then fail "$library is not stripped"; fi
    grep -q '__stack_chk_fail' <<<"$dynsyms" || fail "$library has no stack-protector reference"
    if grep -Eq '\((RPATH|RUNPATH|TEXTREL)\)|Requesting program interpreter' <<<"$dynamic$programs"; then
        fail "$library contains an rpath, text relocation, or interpreter"
    fi
    while IFS= read -r needed; do
        [[ -n "$needed" ]] || continue
        case "$needed" in
            *'[libc.so.6]'|*'[libm.so.6]') ;;
            *) fail "$library has an unexpected dependency: $needed" ;;
        esac
    done < <(grep 'Shared library:' <<<"$dynamic" || true)
    llvm-nm -D --defined-only "$library" | grep -F " $symbol" >/dev/null || fail "$library does not export $symbol"
    printf '[PASS] %s: ELF64 x86_64, SONAME, full RELRO/NOW, NX stack, stripped, stack protector\n' "$soname"
}
verify_library "$SYSROOT/usr/local/lib/liblzma.so.5.8.1" liblzma.so.5 lzma_version_string

SMOKE="$BUILD_TREE/smoke.c"
printf '%s\n' '#include <lzma.h>' 'unsigned int akaos_liblzma_version(void) { return lzma_version_number(); }' >"$SMOKE"
clang --target=x86_64-unknown-none-elf -std=c99 -Os -ffreestanding -fno-builtin \
    -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC -nostdinc \
    -idirafter "$LLVM_RESOURCE_DIR" -D__AKAOS__ \
    -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include" \
    -I"$SYSROOT/usr/local/include" -fPIC -shared -nostdlib -fuse-ld=lld \
    -Wl,--no-undefined -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-s \
    "$SMOKE" -L"$SYSROOT/usr/local/lib" -Wl,-l:liblzma.so.5 \
    "$BUILD_DIR/libm.so.6" "$BUILD_DIR/libc.so.6" -o "$BUILD_TREE/smoke.so"

for required_file in "$SYSROOT/usr/local/include/lzma.h" "$SYSROOT/usr/local/include/lzma/bcj.h" "$SYSROOT/usr/local/lib/pkgconfig/liblzma.pc"; do
    [[ -f "$required_file" ]] || fail "missing installed development file: $required_file"
done
[[ "$(pkg-config --modversion liblzma)" == "$VERSION" ]] || fail 'liblzma pkg-config version verification failed'
printf '[DONE] Upstream liblzma %s x86_64: %s\n' "$VERSION" "$SYSROOT/usr/local/lib/liblzma.so.5.8.1"

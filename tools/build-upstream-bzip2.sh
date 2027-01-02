#!/usr/bin/env bash
# Cross-build upstream bzip2 for the akaOS x86_64 userspace.
set -euo pipefail
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH
unset PKG_CONFIG_PATH PKG_CONFIG_LIBDIR PKG_CONFIG_SYSROOT_DIR
unset CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS LIBS AR RANLIB LD STRIP
export LC_ALL=C TZ=UTC PYTHONDONTWRITEBYTECODE=1 SOURCE_DATE_EPOCH=1792683981 ZERO_AR_DATE=1
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
SOURCE_ROOT="$BUILD_DIR/upstream-source"
SOURCE_DIR="$SOURCE_ROOT/bzip2-1.0.8"
ARCHIVE="$SOURCE_ROOT/bzip2-1.0.8.tar.gz"
CACHE_ARCHIVE="${AKAOS_FILEMANAGER_SOURCE_CACHE:-$HOME/.cache/akaos/filemanager-sources}/bzip2-1.0.8.tar.gz"
BUILD_TREE="$BUILD_DIR/upstream-build/bzip2-1.0.8/x86_64-akaos"
SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
VERSION=1.0.8
SHA256=ab5a03176ee106d3f0fa90e381da478ddae405918153cca248e682cd0c4a2269
URL=https://sourceware.org/pub/bzip2/bzip2-1.0.8.tar.gz
LLVM_RESOURCE_DIR="${AKAOS_LLVM_RESOURCE_DIR:-/usr/lib/llvm-21/lib/clang/21/include}"
JOBS="${AKAOS_BZIP2_BUILD_JOBS:-4}"

fail() { printf '[bzip2] %s\n' "$*" >&2; exit 1; }
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || fail 'AKAOS_BZIP2_BUILD_JOBS must be a positive integer'
for tool in curl sha256sum tar clang ld.lld llvm-ar llvm-nm llvm-readelf pkg-config install ln; do
    command -v "$tool" >/dev/null 2>&1 || fail "missing build tool: $tool"
done
for prerequisite in "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6"; do
    [[ -f "$prerequisite" ]] || fail "missing akaOS runtime: $prerequisite"
done
[[ -f "$LLVM_RESOURCE_DIR/stddef.h" ]] || fail "missing Clang resource headers: $LLVM_RESOURCE_DIR"

mkdir -p "$SOURCE_ROOT" "$BUILD_TREE" "$SYSROOT/usr/local/lib/pkgconfig" "$SYSROOT/usr/local/include"
if [[ ! -s "$ARCHIVE" ]]; then
    if [[ -s "$CACHE_ARCHIVE" ]]; then
        cp "$CACHE_ARCHIVE" "$ARCHIVE.part"
    else
        curl -fL --retry 3 --max-time 600 "$URL" -o "$ARCHIVE.part"
    fi
    mv "$ARCHIVE.part" "$ARCHIVE"
fi
printf '%s  %s\n' "$SHA256" "$ARCHIVE" | sha256sum -c - >/dev/null || fail 'archive checksum mismatch'
if [[ ! -f "$SOURCE_DIR/bzlib.c" || ! -f "$SOURCE_DIR/bzlib.h" ]]; then
    rm -rf "$SOURCE_DIR"
    mkdir -p "$SOURCE_DIR"
    tar -xf "$ARCHIVE" -C "$SOURCE_DIR" --strip-components=1
fi
touch "$SOURCE_DIR/.akaos-extracted"

CFLAGS=(
    --target=x86_64-unknown-none-elf -std=c99 -Os -g0
    -ffreestanding -fno-builtin -fno-strict-aliasing
    -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC
    -ffunction-sections -fdata-sections -mno-red-zone -mcmodel=small
    -nostdinc -idirafter "$LLVM_RESOURCE_DIR"
    -D__AKAOS__ -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include"
    -I"$SOURCE_DIR" -Wno-implicit-function-declaration
)
objects=()
for unit in blocksort huffman crctable randtable compress decompress bzlib; do
    object="$BUILD_TREE/$unit.o"
    clang "${CFLAGS[@]}" -c "$SOURCE_DIR/$unit.c" -o "$object"
    objects+=("$object")
done

ld.lld -m elf_x86_64 -shared --hash-style=gnu -soname libbz2.so.1.0 \
    --no-undefined --gc-sections -z relro -z now -z noexecstack -s --strip-all \
    -nostdlib "${objects[@]}" "$BUILD_DIR/libm.so.6" "$BUILD_DIR/libc.so.6" \
    -o "$BUILD_TREE/libbz2.so.1.0.8"
llvm-ar rcsD "$BUILD_TREE/libbz2.a" "${objects[@]}"

install -m 0644 "$BUILD_TREE/libbz2.so.1.0.8" "$SYSROOT/usr/local/lib/libbz2.so.1.0.8"
ln -sfn libbz2.so.1.0.8 "$SYSROOT/usr/local/lib/libbz2.so.1.0"
ln -sfn libbz2.so.1.0 "$SYSROOT/usr/local/lib/libbz2.so.1"
ln -sfn libbz2.so.1 "$SYSROOT/usr/local/lib/libbz2.so"
install -m 0644 "$BUILD_TREE/libbz2.a" "$SYSROOT/usr/local/lib/libbz2.a"
install -m 0644 "$SOURCE_DIR/bzlib.h" "$SYSROOT/usr/local/include/bzlib.h"
printf '%s\n' \
    'prefix=/usr/local' \
    'execdir=${prefix}/bin' \
    'libdir=${prefix}/lib' \
    'includedir=${prefix}/include' \
    '' \
    'Name: bzip2' \
    'Description: bzip2 compression library' \
    "Version: $VERSION" \
    'Libs: -L${libdir} -lbz2' \
    'Cflags: -I${includedir}' \
    >"$SYSROOT/usr/local/lib/pkgconfig/bzip2.pc"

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
verify_library "$SYSROOT/usr/local/lib/libbz2.so.1.0.8" libbz2.so.1.0 BZ2_bzlibVersion

SMOKE="$BUILD_TREE/smoke.c"
printf '%s\n' '#include <bzlib.h>' 'const char *akaos_bzip2_version(void) { return BZ2_bzlibVersion(); }' >"$SMOKE"
clang "${CFLAGS[@]}" -fPIC -shared -nostdlib -fuse-ld=lld -Wl,--no-undefined \
    -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-s \
    "$SMOKE" -L"$SYSROOT/usr/local/lib" -Wl,-l:libbz2.so.1.0 \
    "$BUILD_DIR/libm.so.6" "$BUILD_DIR/libc.so.6" -o "$BUILD_TREE/smoke.so"

export PKG_CONFIG_LIBDIR="$SYSROOT/usr/local/lib/pkgconfig:$SYSROOT/usr/lib/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$SYSROOT"
[[ "$(pkg-config --modversion bzip2)" == "$VERSION" ]] || fail 'bzip2 pkg-config metadata verification failed'
printf '[DONE] Upstream bzip2 %s x86_64: %s\n' "$VERSION" "$SYSROOT/usr/local/lib/libbz2.so.1.0.8"

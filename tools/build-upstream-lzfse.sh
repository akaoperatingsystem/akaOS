#!/usr/bin/env bash
# Cross-build upstream LZFSE for the akaOS x86_64 userspace.
set -euo pipefail
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH
unset PKG_CONFIG_PATH PKG_CONFIG_LIBDIR PKG_CONFIG_SYSROOT_DIR
unset CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS LIBS AR RANLIB LD STRIP
export LC_ALL=C TZ=UTC PYTHONDONTWRITEBYTECODE=1 SOURCE_DATE_EPOCH=1792683981 ZERO_AR_DATE=1
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
SOURCE_ROOT="$BUILD_DIR/upstream-source"
SOURCE_DIR="$SOURCE_ROOT/lzfse-1.0"
ARCHIVE="$SOURCE_ROOT/lzfse-1.0.tar.gz"
CACHE_ARCHIVE="${AKAOS_FILEMANAGER_SOURCE_CACHE:-$HOME/.cache/akaos/filemanager-sources}/lzfse-1.0.tar.gz"
BUILD_TREE="$BUILD_DIR/upstream-build/lzfse-1.0/x86_64-akaos"
SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
VERSION=1.0
SHA256=cf85f373f09e9177c0b21dbfbb427efaedc02d035d2aade65eb58a3cbf9ad267
URL=https://archive.ubuntu.com/ubuntu/pool/universe/l/lzfse/lzfse_1.0.orig.tar.gz
LLVM_RESOURCE_DIR="${AKAOS_LLVM_RESOURCE_DIR:-/usr/lib/llvm-21/lib/clang/21/include}"
JOBS="${AKAOS_LZFSE_BUILD_JOBS:-4}"

fail() { printf '[lzfse] %s\n' "$*" >&2; exit 1; }
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || fail 'AKAOS_LZFSE_BUILD_JOBS must be a positive integer'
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
if [[ ! -f "$SOURCE_DIR/src/lzfse.h" || ! -f "$SOURCE_DIR/src/lzfse_decode.c" ]]; then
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
    -I"$SOURCE_DIR/src" -Wno-implicit-function-declaration
)
objects=()
for unit in lzfse_decode lzfse_decode_base lzfse_encode lzfse_encode_base lzfse_fse lzvn_decode_base lzvn_encode_base; do
    object="$BUILD_TREE/$unit.o"
    clang "${CFLAGS[@]}" -c "$SOURCE_DIR/src/$unit.c" -o "$object"
    objects+=("$object")
done

ld.lld -m elf_x86_64 -shared --hash-style=gnu -soname liblzfse.so.1 \
    --no-undefined --gc-sections -z relro -z now -z noexecstack -s --strip-all \
    -nostdlib "${objects[@]}" "$BUILD_DIR/libm.so.6" "$BUILD_DIR/libc.so.6" \
    -o "$BUILD_TREE/liblzfse.so.1.0.0"
llvm-ar rcsD "$BUILD_TREE/liblzfse.a" "${objects[@]}"

install -m 0644 "$BUILD_TREE/liblzfse.so.1.0.0" "$SYSROOT/usr/local/lib/liblzfse.so.1.0.0"
ln -sfn liblzfse.so.1.0.0 "$SYSROOT/usr/local/lib/liblzfse.so.1"
ln -sfn liblzfse.so.1 "$SYSROOT/usr/local/lib/liblzfse.so"
install -m 0644 "$BUILD_TREE/liblzfse.a" "$SYSROOT/usr/local/lib/liblzfse.a"
install -m 0644 "$SOURCE_DIR/src/lzfse.h" "$SYSROOT/usr/local/include/lzfse.h"
printf '%s\n' \
    'prefix=/usr/local' \
    'execdir=${prefix}/bin' \
    'libdir=${prefix}/lib' \
    'includedir=${prefix}/include' \
    '' \
    'Name: lzfse' \
    'Description: LZFSE compression library' \
    "Version: $VERSION" \
    'Libs: -L${libdir} -llzfse' \
    'Cflags: -I${includedir}' \
    >"$SYSROOT/usr/local/lib/pkgconfig/lzfse.pc"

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
verify_library "$SYSROOT/usr/local/lib/liblzfse.so.1.0.0" liblzfse.so.1 lzfse_decode_buffer

SMOKE="$BUILD_TREE/smoke.c"
printf '%s\n' '#include <lzfse.h>' 'size_t akaos_lzfse_decode(void *dst, size_t dst_size, const void *src, size_t src_size) { return lzfse_decode_buffer(dst, dst_size, src, src_size, 0); }' >"$SMOKE"
clang "${CFLAGS[@]}" -fPIC -shared -nostdlib -fuse-ld=lld -Wl,--no-undefined \
    -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-s \
    "$SMOKE" -L"$SYSROOT/usr/local/lib" -Wl,-l:liblzfse.so.1 \
    "$BUILD_DIR/libm.so.6" "$BUILD_DIR/libc.so.6" -o "$BUILD_TREE/smoke.so"

export PKG_CONFIG_LIBDIR="$SYSROOT/usr/local/lib/pkgconfig:$SYSROOT/usr/lib/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$SYSROOT"
[[ "$(pkg-config --modversion lzfse)" == "$VERSION" ]] || fail 'LZFSE pkg-config metadata verification failed'
printf '[DONE] Upstream LZFSE %s x86_64: %s\n' "$VERSION" "$SYSROOT/usr/local/lib/liblzfse.so.1.0.0"

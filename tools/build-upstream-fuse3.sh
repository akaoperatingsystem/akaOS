#!/usr/bin/env bash
# Cross-build upstream libfuse3 for the akaOS x86_64 userspace.
set -euo pipefail
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH
unset PKG_CONFIG_PATH PKG_CONFIG_LIBDIR PKG_CONFIG_SYSROOT_DIR
unset CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS LIBS AR RANLIB LD STRIP
export LC_ALL=C TZ=UTC PYTHONDONTWRITEBYTECODE=1 SOURCE_DATE_EPOCH=1792683981 ZERO_AR_DATE=1
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
SOURCE_ROOT="$BUILD_DIR/upstream-source"
SOURCE_DIR="$SOURCE_ROOT/fuse-3.17.2"
ARCHIVE="$SOURCE_ROOT/fuse-3.17.2.tar.gz"
CACHE_ARCHIVE="${AKAOS_FILEMANAGER_SOURCE_CACHE:-$HOME/.cache/akaos/filemanager-sources}/fuse-3.17.2.tar.gz"
BUILD_TREE="$BUILD_DIR/upstream-build/fuse-3.17.2/x86_64-akaos"
SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
VERSION=3.17.2
SHA256=9d34adf5bd979cd62479340d9854e6a424a7ead7ee632e4a6da104ec0796f923
URL=https://github.com/libfuse/libfuse/releases/download/fuse-3.17.2/fuse-3.17.2.tar.gz
PATCH_FILE="$ROOT_DIR/tools/fuse3-akaos.patch"
LLVM_RESOURCE_DIR="${AKAOS_LLVM_RESOURCE_DIR:-/usr/lib/llvm-21/lib/clang/21/include}"
JOBS="${AKAOS_FUSE3_BUILD_JOBS:-4}"

fail() { printf '[fuse3] %s\n' "$*" >&2; exit 1; }
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || fail 'AKAOS_FUSE3_BUILD_JOBS must be a positive integer'
for tool in curl sha256sum tar patch meson ninja clang llvm-ar llvm-nm llvm-readelf pkg-config install; do
    command -v "$tool" >/dev/null 2>&1 || fail "missing build tool: $tool"
done
for prerequisite in "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6" "$ROOT_DIR/tools/meson-akaos-x86_64.ini"; do
    [[ -f "$prerequisite" ]] || fail "missing akaOS prerequisite: $prerequisite"
done
[[ -f "$LLVM_RESOURCE_DIR/stddef.h" ]] || fail "missing Clang resource headers: $LLVM_RESOURCE_DIR"

mkdir -p "$SOURCE_ROOT" "$BUILD_TREE" "$SYSROOT/usr/local/lib/pkgconfig"
if [[ ! -s "$ARCHIVE" ]]; then
    if [[ -s "$CACHE_ARCHIVE" ]]; then
        cp "$CACHE_ARCHIVE" "$ARCHIVE.part"
    else
        curl -fL --retry 3 --max-time 600 "$URL" -o "$ARCHIVE.part"
    fi
    mv "$ARCHIVE.part" "$ARCHIVE"
fi
printf '%s  %s\n' "$SHA256" "$ARCHIVE" | sha256sum -c - >/dev/null || fail 'archive checksum mismatch'
if [[ ! -f "$SOURCE_DIR/meson.build" ]]; then
    rm -rf "$SOURCE_DIR"
    mkdir -p "$SOURCE_DIR"
    tar -xf "$ARCHIVE" -C "$SOURCE_DIR" --strip-components=1
fi
touch "$SOURCE_DIR/.akaos-extracted"
[[ -f "$PATCH_FILE" ]] || fail "missing akaOS patch: $PATCH_FILE"
if (cd "$SOURCE_DIR" && patch --dry-run --fuzz=0 --reverse -p1 < "$PATCH_FILE") >/dev/null 2>&1; then
    :
elif (cd "$SOURCE_DIR" && patch --dry-run --fuzz=0 -p1 < "$PATCH_FILE") >/dev/null 2>&1; then
    (cd "$SOURCE_DIR" && patch --no-backup-if-mismatch --fuzz=0 -p1 < "$PATCH_FILE")
else
    fail 'FUSE source does not match tools/fuse3-akaos.patch'
fi

export PKG_CONFIG_LIBDIR="$SYSROOT/usr/local/lib/pkgconfig:$SYSROOT/usr/local/share/pkgconfig:$SYSROOT/usr/lib/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$SYSROOT"
export CFLAGS="-Os -g0 -ffunction-sections -fdata-sections -ffreestanding -fno-builtin -fno-strict-aliasing -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC -mno-red-zone -mcmodel=small -nostdinc -idirafter $LLVM_RESOURCE_DIR -D__AKAOS__ -I$ROOT_DIR/sdk/include -I$ROOT_DIR/userspace/libc/include -ffile-prefix-map=$ROOT_DIR=/akaos"
export LDFLAGS="-nostdlib -fuse-ld=lld -Wl,--no-undefined -Wl,--gc-sections -Wl,--as-needed -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-z,max-page-size=0x1000 -Wl,-s -Wl,--strip-all -L$SYSROOT/usr/local/lib -L$SYSROOT/usr/lib -L$BUILD_DIR -Wl,--no-as-needed $BUILD_DIR/libm.so.6 $BUILD_DIR/libc.so.6 -Wl,--as-needed"
MESON_ARGS=(
    --cross-file "$ROOT_DIR/tools/meson-akaos-x86_64.ini"
    --prefix=/usr/local --libdir=lib --buildtype=release --wrap-mode=nofallback
    -Ddefault_library=shared -Dutils=false -Dexamples=false -Dtests=false
    -Ddisable-libc-symbol-version=true -Duseroot=false -Dudevrulesdir=/usr/lib/udev/rules.d
)
if [[ -f "$BUILD_TREE/meson-private/coredata.dat" ]]; then
    meson setup --reconfigure "${MESON_ARGS[@]}" "$BUILD_TREE" "$SOURCE_DIR" >"$BUILD_TREE/configure.log" 2>&1 || {
        tail -n 80 "$BUILD_TREE/configure.log" >&2; fail 'Meson configuration failed';
    }
else
    meson setup "${MESON_ARGS[@]}" "$BUILD_TREE" "$SOURCE_DIR" >"$BUILD_TREE/configure.log" 2>&1 || {
        tail -n 80 "$BUILD_TREE/configure.log" >&2; fail 'Meson configuration failed';
    }
fi
meson compile -C "$BUILD_TREE" --jobs "$JOBS" fuse3 >"$BUILD_TREE/build.log" 2>&1 || {
    tail -n 80 "$BUILD_TREE/build.log" >&2; fail 'libfuse3 compilation failed';
}
DESTDIR="$SYSROOT" meson install -C "$BUILD_TREE" --no-rebuild >"$BUILD_TREE/install.log" 2>&1 || {
    tail -n 80 "$BUILD_TREE/install.log" >&2; fail 'libfuse3 installation failed';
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
verify_library "$SYSROOT/usr/local/lib/libfuse3.so.$VERSION" libfuse3.so.4 fuse_version

SMOKE="$BUILD_TREE/smoke.c"
printf '%s\n' '#include <fuse.h>' 'int akaos_fuse_version(void) { return fuse_version(); }' >"$SMOKE"
clang --target=x86_64-unknown-none-elf -std=c99 -Os -ffreestanding -fno-builtin \
    -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC -mno-red-zone \
    -nostdinc -idirafter "$LLVM_RESOURCE_DIR" -D__AKAOS__ -D_FILE_OFFSET_BITS=64 -DFUSE_USE_VERSION=317 \
    -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include" \
    -I"$SYSROOT/usr/local/include/fuse3" -fPIC -shared -nostdlib -fuse-ld=lld \
    -Wl,--no-undefined -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-s \
    "$SMOKE" -L"$SYSROOT/usr/local/lib" -Wl,-l:libfuse3.so.4 \
    "$BUILD_DIR/libm.so.6" "$BUILD_DIR/libc.so.6" -o "$BUILD_TREE/smoke.so"

for required_file in "$SYSROOT/usr/local/include/fuse3/fuse.h" "$SYSROOT/usr/local/lib/pkgconfig/fuse3.pc"; do
    [[ -f "$required_file" ]] || fail "missing installed development file: $required_file"
done
[[ "$(pkg-config --modversion fuse3)" == "$VERSION" ]] || fail 'fuse3 pkg-config version verification failed'
if [[ "$(pkg-config --libs --static fuse3)" == *'-ldl'* || "$(pkg-config --libs --static fuse3)" == *'-lrt'* || "$(pkg-config --libs --static fuse3)" == *'-lpthread'* ]]; then
    fail 'fuse3 pkg-config metadata refers to unavailable glibc compatibility libraries'
fi
printf '[DONE] Upstream libfuse3 %s x86_64: %s\n' "$VERSION" "$SYSROOT/usr/local/lib/libfuse3.so.$VERSION"

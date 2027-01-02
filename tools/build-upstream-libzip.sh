#!/usr/bin/env bash
# Cross-build upstream libzip for the akaOS x86_64 userspace.
set -Eeuo pipefail
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH
unset PKG_CONFIG_PATH PKG_CONFIG_LIBDIR PKG_CONFIG_SYSROOT_DIR
unset CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS LIBS AR RANLIB LD STRIP
export LC_ALL=C TZ=UTC PYTHONDONTWRITEBYTECODE=1 SOURCE_DATE_EPOCH=1792683981 ZERO_AR_DATE=1
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
SOURCE_ROOT="$BUILD_DIR/upstream-source"
SOURCE_DIR="$SOURCE_ROOT/libzip-1.11.4"
ARCHIVE="$SOURCE_ROOT/libzip-1.11.4.tar.xz"
CACHE_ARCHIVE="${AKAOS_FILEMANAGER_SOURCE_CACHE:-$HOME/.cache/akaos/filemanager-sources}/libzip-1.11.4.tar.xz"
BUILD_TREE="$BUILD_DIR/upstream-build/libzip-1.11.4/x86_64-akaos"
SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
VERSION=1.11.4
SHA256=8a247f57d1e3e6f6d11413b12a6f28a9d388de110adc0ec608d893180ed7097b
URL=https://github.com/nih-at/libzip/releases/download/v1.11.4/libzip-1.11.4.tar.xz
PATCH_FILE="$ROOT_DIR/tools/libzip-akaos.patch"
LLVM_RESOURCE_DIR="${AKAOS_LLVM_RESOURCE_DIR:-/usr/lib/llvm-21/lib/clang/21/include}"
JOBS="${AKAOS_LIBZIP_BUILD_JOBS:-2}"

fail() { printf '[libzip] %s\n' "$*" >&2; exit 1; }
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || fail 'AKAOS_LIBZIP_BUILD_JOBS must be a positive integer'
for tool in curl sha256sum tar patch cmake clang ld.lld llvm-ar llvm-ranlib llvm-nm llvm-readelf pkg-config install; do
    command -v "$tool" >/dev/null 2>&1 || fail "missing build tool: $tool"
done
for prerequisite in "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6" "$PATCH_FILE" \
    "$SYSROOT/usr/local/lib/libz.so" "$SYSROOT/usr/local/lib/libbz2.so" \
    "$SYSROOT/usr/local/include/zlib.h" "$SYSROOT/usr/local/include/bzlib.h"; do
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
if [[ ! -f "$SOURCE_DIR/CMakeLists.txt" || ! -f "$SOURCE_DIR/lib/zip.h" ]]; then
    rm -rf "$SOURCE_DIR"
    mkdir -p "$SOURCE_DIR"
    tar -xf "$ARCHIVE" -C "$SOURCE_DIR" --strip-components=1
fi
touch "$SOURCE_DIR/.akaos-extracted"

export PKG_CONFIG_LIBDIR="$SYSROOT/usr/local/lib/pkgconfig:$SYSROOT/usr/local/share/pkgconfig:$SYSROOT/usr/lib/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$SYSROOT"
CMAKE_ARGS=(
    -DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSTEM_PROCESSOR=x86_64
    -DCMAKE_C_COMPILER=clang -DCMAKE_C_COMPILER_TARGET=x86_64-unknown-none-elf
    -DCMAKE_AR="$(command -v llvm-ar)" -DCMAKE_RANLIB="$(command -v llvm-ranlib)"
    -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_FLAGS_RELEASE='-Os -DNDEBUG'
    -DCMAKE_INSTALL_PREFIX=/usr/local -DCMAKE_INSTALL_LIBDIR=lib
    -DCMAKE_INSTALL_RPATH= -DCMAKE_SKIP_RPATH=ON
    -DCMAKE_PREFIX_PATH="$SYSROOT/usr/local;$SYSROOT/usr"
    -DCMAKE_FIND_ROOT_PATH="$SYSROOT"
    -DCMAKE_FIND_ROOT_PATH_MODE_PROGRAM=NEVER
    -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY
    -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY
    -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=ONLY
    -DBUILD_SHARED_LIBS=ON -DSHARED_LIB_VERSIONNING=ON -DLIBZIP_DO_INSTALL=ON
    -DENABLE_COMMONCRYPTO=OFF -DENABLE_GNUTLS=OFF -DENABLE_MBEDTLS=OFF
    -DENABLE_OPENSSL=OFF -DENABLE_WINDOWS_CRYPTO=OFF
    -DENABLE_BZIP2=ON -DENABLE_LZMA=OFF -DENABLE_ZSTD=OFF -DENABLE_FDOPEN=ON
    # Static-library try_compile probes cannot detect these optional libc
    # functions; akaOS uses libzip's portable fallbacks instead.
    -DHAVE__CLOSE=OFF -DHAVE__DUP=OFF -DHAVE__FDOPEN=OFF -DHAVE__FILENO=OFF
    -DHAVE__FSEEKI64=OFF -DHAVE__FSTAT64=OFF -DHAVE__SETMODE=OFF -DHAVE__STAT64=OFF
    -DHAVE__STRDUP=OFF -DHAVE__STRTOI64=OFF -DHAVE__STRTOUI64=OFF -DHAVE__UNLINK=OFF
    -DHAVE_ARC4RANDOM=OFF -DHAVE_CLONEFILE=OFF -DHAVE_EXPLICIT_BZERO=OFF
    -DHAVE_EXPLICIT_MEMSET=OFF -DHAVE_GETPROGNAME=OFF -DHAVE_GETSECURITYINFO=OFF
    -DHAVE_LOCALTIME_S=OFF -DHAVE_MEMCPY_S=OFF -DHAVE_SETMODE=OFF
    -DHAVE__SNPRINTF_S=OFF -DHAVE__SNWPRINTF_S=OFF -DHAVE__STRICMP=OFF -DHAVE_STRICMP=OFF
    -DHAVE_STRERROR_S=OFF -DHAVE_STRERRORLEN_S=OFF -DHAVE_STRNCPY_S=OFF
    -DBUILD_TOOLS=OFF -DBUILD_REGRESS=OFF -DBUILD_OSSFUZZ=OFF
    -DBUILD_EXAMPLES=OFF -DBUILD_DOC=OFF
    "-DZLIB_INCLUDE_DIR=$SYSROOT/usr/local/include"
    "-DZLIB_LIBRARY=$SYSROOT/usr/local/lib/libz.so"
    "-DBZIP2_INCLUDE_DIR=$SYSROOT/usr/local/include"
    "-DBZIP2_LIBRARY_RELEASE=$SYSROOT/usr/local/lib/libbz2.so"
    "-DCMAKE_C_FLAGS=-Os -g0 -ffunction-sections -fdata-sections -ffreestanding -fno-builtin -fno-strict-aliasing -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC -mno-red-zone -mcmodel=small -nostdinc -idirafter $LLVM_RESOURCE_DIR -D__AKAOS__ -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE -I$ROOT_DIR/sdk/include -I$ROOT_DIR/userspace/libc/include -I$SYSROOT/usr/local/include -ffile-prefix-map=$ROOT_DIR=/akaos"
    '-DCMAKE_SHARED_LINKER_FLAGS=-nostdlib -fuse-ld=lld -Wl,--no-undefined -Wl,--gc-sections -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-z,max-page-size=0x1000 -Wl,-s -Wl,--strip-all'
    "-DCMAKE_C_STANDARD_LIBRARIES=$BUILD_DIR/libm.so.6 $BUILD_DIR/libc.so.6"
)
cmake -S "$SOURCE_DIR" -B "$BUILD_TREE" "${CMAKE_ARGS[@]}" >"$BUILD_TREE/configure.log" 2>&1 || {
    tail -n 100 "$BUILD_TREE/configure.log" >&2; fail 'CMake configuration failed';
}
cmake --build "$BUILD_TREE" --target zip --parallel "$JOBS" >"$BUILD_TREE/build.log" 2>&1 || {
    tail -n 120 "$BUILD_TREE/build.log" >&2; fail 'libzip compilation failed';
}
DESTDIR="$SYSROOT" cmake --install "$BUILD_TREE" >"$BUILD_TREE/install.log" 2>&1 || {
    tail -n 100 "$BUILD_TREE/install.log" >&2; fail 'libzip installation failed';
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
            *'[libc.so.6]'|*'[libm.so.6]'|*'[libz.so.1]'|*'[libbz2.so.1.0]') ;;
            *) fail "$library has an unexpected dependency: $needed" ;;
        esac
    done < <(grep 'Shared library:' <<<"$dynamic" || true)
    llvm-nm -D --defined-only "$library" | grep -F " $symbol" >/dev/null || fail "$library does not export $symbol"
    printf '[PASS] %s: ELF64 x86_64, SONAME, full RELRO/NOW, NX stack, stripped, stack protector\n' "$soname"
}
verify_library "$SYSROOT/usr/local/lib/libzip.so.5.5.1" libzip.so.5 zip_open

SMOKE="$BUILD_TREE/smoke.c"
printf '%s\n' '#include <zip.h>' \
    'const char *akaos_libzip_version(void) { return zip_libzip_version(); }' \
    'void *akaos_zip_open(const char *path) { return zip_open(path, ZIP_CREATE | ZIP_TRUNCATE, 0); }' >"$SMOKE"
clang --target=x86_64-unknown-none-elf -std=c99 -Os -ffreestanding -fno-builtin \
    -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC -mno-red-zone \
    -nostdinc -idirafter "$LLVM_RESOURCE_DIR" -D__AKAOS__ -D_FILE_OFFSET_BITS=64 \
    -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include" \
    -I"$SYSROOT/usr/local/include" -fPIC -shared -nostdlib -fuse-ld=lld \
    -Wl,--no-undefined -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-s \
    "$SMOKE" -L"$SYSROOT/usr/local/lib" -Wl,-l:libzip.so.5 \
    "$BUILD_DIR/libm.so.6" "$BUILD_DIR/libc.so.6" -o "$BUILD_TREE/smoke.so"

for required_file in "$SYSROOT/usr/local/include/zip.h" "$SYSROOT/usr/local/include/zipconf.h" \
    "$SYSROOT/usr/local/lib/pkgconfig/libzip.pc"; do
    [[ -f "$required_file" ]] || fail "missing installed development file: $required_file"
done
[[ "$(pkg-config --modversion libzip)" == "$VERSION" ]] || fail 'libzip pkg-config version verification failed'
if [[ "$(pkg-config --libs --static libzip)" == *'-lstdc++'* || "$(pkg-config --libs --static libzip)" == *'-ldl'* || "$(pkg-config --libs --static libzip)" == *'-lrt'* ]]; then
    fail 'libzip pkg-config metadata refers to unavailable host compatibility libraries'
fi
printf '[DONE] Upstream libzip %s x86_64: %s\n' "$VERSION" "$SYSROOT/usr/local/lib/libzip.so.5.5.1"

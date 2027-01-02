#!/usr/bin/env bash
# Cross-build upstream libseat for the akaOS x86_64 userspace in Ubuntu WSL.
set -Eeuo pipefail
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH
unset PKG_CONFIG_PATH PKG_CONFIG_LIBDIR PKG_CONFIG_SYSROOT_DIR
unset CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS LIBS AR RANLIB LD STRIP
export LC_ALL=C TZ=UTC PYTHONDONTWRITEBYTECODE=1 SOURCE_DATE_EPOCH=1792683981 ZERO_AR_DATE=1
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

if [[ "$(uname -s)" != Linux ]]; then
    printf '[libseat] run this script on Linux or Ubuntu WSL\n' >&2
    exit 2
fi

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/tools/host-common.sh"
BUILD_DIR="$ROOT_DIR/build"
SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
VERSION=0.8.0
SHA256=a562a44ee33ccb20954a1c1ec9a90ecb2db7a07ad6b18d0ac904328efbcf65a0
URL=https://git.sr.ht/~kennylevinsen/seatd/archive/0.8.0.tar.gz
WORKROOT="${AKAOS_LIBSEAT_WORKROOT:-$HOME/.cache/akaos/libseat-$VERSION/x86_64-akaos}"
SOURCE_CACHE="${AKAOS_FILEMANAGER_SOURCE_CACHE:-$HOME/.cache/akaos/filemanager-sources}"
ARCHIVE="$WORKROOT/src/seatd-$VERSION.tar.gz"
SOURCE_DIR="$WORKROOT/src/seatd-$VERSION"
TARGET_BUILD="$WORKROOT/build"
STAGE="$WORKROOT/stage"
LOG_DIR="$WORKROOT/logs"
CROSS_FILE="$WORKROOT/meson-akaos-x86_64.ini"
TARGET_LIBS="$WORKROOT/target-libs"
LLVM_RESOURCE_DIR="$(akaos_clang_resource_include || printf '%s' /usr/lib/llvm-21/lib/clang/21/include)"
JOBS="${AKAOS_LIBSEAT_BUILD_JOBS:-2}"

fail() { printf '[libseat] %s\n' "$*" >&2; exit 1; }
fail_log() {
    local log="$1" label="$2"
    printf '[libseat] %s failed; see %s\n' "$label" "$log" >&2
    tail -n 140 "$log" >&2 || true
    exit 1
}
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || fail 'AKAOS_LIBSEAT_BUILD_JOBS must be a positive integer'
for tool in curl sha256sum tar meson ninja python3 clang ld.lld llvm-ar llvm-ranlib \
    llvm-nm llvm-readelf llvm-strip pkg-config install readlink; do
    command -v "$tool" >/dev/null 2>&1 || fail "missing build tool: $tool"
done
for prerequisite in "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6" "$LLVM_RESOURCE_DIR/stddef.h"; do
    [[ -f "$prerequisite" ]] || fail "missing akaOS prerequisite: $prerequisite"
done

mkdir -p "$WORKROOT/src" "$TARGET_BUILD" "$STAGE" "$LOG_DIR" "$TARGET_LIBS" \
    "$SYSROOT/usr/local/lib/pkgconfig" "$SYSROOT/usr/local/include"
if [[ ! -s "$ARCHIVE" ]]; then
    if [[ -s "$SOURCE_CACHE/seatd-$VERSION.tar.gz" ]]; then
        cp "$SOURCE_CACHE/seatd-$VERSION.tar.gz" "$ARCHIVE.part"
    else
        curl -fL --retry 3 --connect-timeout 30 --max-time 600 "$URL" -o "$ARCHIVE.part" || \
            fail "download failed: $URL"
    fi
    mv "$ARCHIVE.part" "$ARCHIVE"
fi
printf '%s  %s\n' "$SHA256" "$ARCHIVE" | sha256sum -c - >/dev/null || fail 'archive checksum mismatch'
if [[ ! -f "$SOURCE_DIR/meson.build" || ! -f "$SOURCE_DIR/libseat/libseat.c" ]]; then
    rm -rf "$SOURCE_DIR"
    mkdir -p "$SOURCE_DIR"
    tar -xf "$ARCHIVE" -C "$SOURCE_DIR" --strip-components=1
fi
touch "$SOURCE_DIR/.akaos-extracted"
grep -Fq "version: '0.8.0'" "$SOURCE_DIR/meson.build" || fail 'source version does not match the pinned release'

# akaOS implements the POSIX realtime entry points in libc.so.6.  These private
# linker-name aliases satisfy upstream probes without publishing host libraries.
ln -sfn "$BUILD_DIR/libc.so.6" "$TARGET_LIBS/libc.so"
ln -sfn "$BUILD_DIR/libm.so.6" "$TARGET_LIBS/libm.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$TARGET_LIBS/librt.so"

cat >"$CROSS_FILE" <<EOF
[binaries]
c = ['clang', '--target=x86_64-unknown-none-elf']
ar = 'llvm-ar'
strip = 'llvm-strip'
pkg-config = 'pkg-config'

[host_machine]
system = 'linux'
cpu_family = 'x86_64'
cpu = 'x86_64'
endian = 'little'

[properties]
needs_exe_wrapper = true
EOF

export PKG_CONFIG_LIBDIR="$SYSROOT/usr/local/lib/pkgconfig:$SYSROOT/usr/local/share/pkgconfig:$SYSROOT/usr/lib/pkgconfig:$SYSROOT/usr/share/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$SYSROOT"
export CFLAGS="-O2 -g0 -ffunction-sections -fdata-sections -ffreestanding -fno-builtin -fno-strict-aliasing -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC -mno-red-zone -mcmodel=small -nostdinc -idirafter $LLVM_RESOURCE_DIR -D__AKAOS__ -D__linux__ -D_GNU_SOURCE -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE -DO_NOCTTY=0x100 -I$SYSROOT/usr/local/include -I$SYSROOT/usr/include -I$ROOT_DIR/sdk/include -I$ROOT_DIR/userspace/libc/include -ffile-prefix-map=$ROOT_DIR=/akaos -ffile-prefix-map=$WORKROOT=/akaos-libseat-build"
export LDFLAGS="-nostdlib -fuse-ld=lld -Wl,--no-undefined -Wl,--gc-sections -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-z,max-page-size=0x1000 -Wl,-s -Wl,--strip-all -L$TARGET_LIBS -L$SYSROOT/usr/local/lib -L$SYSROOT/usr/lib -L$BUILD_DIR -Wl,--no-as-needed $BUILD_DIR/libm.so.6 $BUILD_DIR/libc.so.6 -Wl,--as-needed"
MESON_ARGS=(
    --cross-file "$CROSS_FILE"
    --prefix=/usr/local --libdir=lib --buildtype=release --wrap-mode=nofallback
    --auto-features=disabled
    -Dlibseat-logind=disabled -Dlibseat-seatd=enabled -Dlibseat-builtin=disabled
    -Dserver=disabled -Dexamples=disabled -Dman-pages=disabled
)
if [[ -f "$TARGET_BUILD/meson-private/coredata.dat" ]]; then
    meson setup --reconfigure "${MESON_ARGS[@]}" "$TARGET_BUILD" "$SOURCE_DIR" >"$LOG_DIR/configure.log" 2>&1 || \
        fail_log "$LOG_DIR/configure.log" 'Meson configuration'
else
    meson setup "${MESON_ARGS[@]}" "$TARGET_BUILD" "$SOURCE_DIR" >"$LOG_DIR/configure.log" 2>&1 || \
        fail_log "$LOG_DIR/configure.log" 'Meson configuration'
fi
ninja -C "$TARGET_BUILD" -j "$JOBS" libseat.so.1 >"$LOG_DIR/build.log" 2>&1 || \
    fail_log "$LOG_DIR/build.log" 'libseat compilation'
DESTDIR="$STAGE" meson install --no-rebuild -C "$TARGET_BUILD" >"$LOG_DIR/install.log" 2>&1 || \
    fail_log "$LOG_DIR/install.log" 'libseat staging'

for subtree in include lib; do
    [[ -d "$STAGE/usr/local/$subtree" ]] || fail "staging did not produce usr/local/$subtree"
    mkdir -p "$SYSROOT/usr/local/$subtree"
    cp -a "$STAGE/usr/local/$subtree/." "$SYSROOT/usr/local/$subtree/"
done

# Keep the development metadata independent of private linker aliases.
cat >"$SYSROOT/usr/local/lib/pkgconfig/libseat.pc" <<EOF
prefix=/usr/local
execdir=\${prefix}/bin
libdir=\${prefix}/lib
includedir=\${prefix}/include

Name: libseat
Description: Seat management library
Version: $VERSION
Libs: -L\${libdir} -lseat
Cflags: -I\${includedir}
have_seatd=true
have_logind=false
have_builtin=false
EOF

verify_build_flags() {
    grep -Fq -- '-fstack-protector-strong' "$TARGET_BUILD/build.ninja" || fail 'stack protector is absent from the configured build'
    grep -Fq -- '-D_FORTIFY_SOURCE=2' "$TARGET_BUILD/build.ninja" || fail 'FORTIFY is absent from the configured build'
    grep -Fq -- '-fPIC' "$TARGET_BUILD/build.ninja" || fail 'PIC is absent from the configured build'
}
verify_library() {
    local library="$1" soname="$2" symbol="$3"
    local header programs dynamic sections dynsyms line needed
    [[ -f "$library" ]] || fail "missing installed library: $library"
    header="$(llvm-readelf -hW "$library")"
    programs="$(llvm-readelf -lW "$library")"
    dynamic="$(llvm-readelf -dW "$library")"
    sections="$(llvm-readelf -SW "$library")"
    dynsyms="$(llvm-readelf --dyn-syms -W "$library")"
    grep -Eq 'Class:[[:space:]]+ELF64' <<<"$header" || fail "$library is not ELF64"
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
    while IFS= read -r line; do
        if [[ "$line" =~ Shared\ library:\ \[([^]]+)\] ]]; then
            needed="${BASH_REMATCH[1]}"
            case "$needed" in
                libc.so.6|libm.so.6) ;;
                *) fail "$library has an unexpected dependency: $needed" ;;
            esac
        fi
    done <<<"$dynamic"
    llvm-nm -D --defined-only "$library" | grep -F " $symbol" >/dev/null || fail "$library does not export $symbol"
    printf '[PASS] %s: ELF64 x86_64, SONAME, PIC, full RELRO/NOW, NX stack, stripped, stack protector, FORTIFY flags\n' "$soname"
}
verify_build_flags
LIBRARY="$SYSROOT/usr/local/lib/libseat.so.1"
[[ -f "$LIBRARY" ]] || fail 'installation did not produce libseat.so.1'
verify_library "$LIBRARY" libseat.so.1 libseat_open_seat

SMOKE="$WORKROOT/smoke.c"
printf '%s\n' '#include <libseat.h>' \
    'void akaos_libseat_smoke(void) { libseat_set_log_level(LIBSEAT_LOG_LEVEL_ERROR); }' >"$SMOKE"
clang --target=x86_64-unknown-none-elf -std=c11 -Os -ffreestanding -fno-builtin \
    -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC -mno-red-zone \
    -nostdinc -idirafter "$LLVM_RESOURCE_DIR" -D__AKAOS__ -D__linux__ -D_GNU_SOURCE \
    -I"$SYSROOT/usr/local/include" -I"$SYSROOT/usr/include" \
    -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include" \
    -fPIC -shared -nostdlib -fuse-ld=lld -Wl,--no-undefined \
    -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-s \
    "$SMOKE" -L"$SYSROOT/usr/local/lib" -Wl,-l:libseat.so.1 \
    "$BUILD_DIR/libm.so.6" "$BUILD_DIR/libc.so.6" -o "$WORKROOT/smoke.so"

[[ -f "$SYSROOT/usr/local/include/libseat.h" ]] || fail 'missing installed libseat header'
[[ "$(pkg-config --modversion libseat)" == "$VERSION" ]] || fail 'libseat pkg-config version verification failed'
[[ "$(pkg-config --variable=have_seatd libseat)" == true ]] || fail 'libseat pkg-config metadata lost the seatd backend'
if [[ "$(pkg-config --libs --static libseat)" == *'-lpthread'* || \
      "$(pkg-config --libs --static libseat)" == *'-lrt'* || \
      "$(pkg-config --libs --static libseat)" == *'-ldl'* ]]; then
    fail 'libseat pkg-config metadata refers to unavailable host compatibility libraries'
fi
printf '[DONE] Upstream libseat %s x86_64: %s\n' "$VERSION" "$(readlink -f "$LIBRARY")"

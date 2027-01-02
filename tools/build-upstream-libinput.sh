#!/usr/bin/env bash
# Cross-build libinput and its pinned libevdev/mtdev prerequisites for akaOS x86_64.
set -Eeuo pipefail
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH
unset PKG_CONFIG_PATH PKG_CONFIG_LIBDIR PKG_CONFIG_SYSROOT_DIR
unset CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS LIBS AR RANLIB LD STRIP
export LC_ALL=C TZ=UTC PYTHONDONTWRITEBYTECODE=1 SOURCE_DATE_EPOCH=1792683981 ZERO_AR_DATE=1
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

if [[ "$(uname -s)" != Linux ]]; then
    printf '[libinput] run this script on Linux (or Ubuntu WSL)\n' >&2
    exit 2
fi

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/tools/host-common.sh"
BUILD_DIR="$ROOT_DIR/build"
SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
SOURCE_CACHE="${AKAOS_FILEMANAGER_SOURCE_CACHE:-$HOME/.cache/akaos/filemanager-sources}"
LLVM_RESOURCE_DIR="$(akaos_clang_resource_include || printf '%s' /usr/lib/llvm-21/lib/clang/21/include)"
JOBS="${AKAOS_LIBINPUT_BUILD_JOBS:-2}"

LIBEVDEV_VERSION=1.13.3
LIBEVDEV_SHA256=abf1aace86208eebdd5d3550ffded4c8d73bb405b796d51c389c9d0604cbcfbf
LIBEVDEV_URL=https://www.freedesktop.org/software/libevdev/libevdev-1.13.3.tar.xz
MTDEV_VERSION=1.1.6
MTDEV_SHA256=15d7b28da8ac71d8bc8c9287c2045fd174267bc740bec10cfda332dc1204e0e0
MTDEV_URL=https://bitmath.org/code/mtdev/mtdev-1.1.6.tar.bz2
LIBINPUT_VERSION=1.28.0
LIBINPUT_SHA256=d4719ff614835b305f9649899c5c2966f47e9295fa1b3925787d00171f869c21
LIBINPUT_URL=https://gitlab.freedesktop.org/libinput/libinput/-/archive/1.28.0/libinput-1.28.0.tar.gz

WORKROOT="${AKAOS_LIBINPUT_WORKROOT:-$HOME/.cache/akaos/libinput-$LIBINPUT_VERSION/x86_64-akaos}"
LIBEVDEV_ARCHIVE="$WORKROOT/src/libevdev-$LIBEVDEV_VERSION.tar.xz"
LIBEVDEV_SOURCE="$WORKROOT/src/libevdev-$LIBEVDEV_VERSION"
LIBEVDEV_BUILD="$WORKROOT/libevdev-build"
LIBEVDEV_STAGE="$WORKROOT/libevdev-stage"
MTDEV_ARCHIVE="$WORKROOT/src/mtdev-$MTDEV_VERSION.tar.bz2"
MTDEV_SOURCE="$WORKROOT/src/mtdev-$MTDEV_VERSION"
MTDEV_BUILD="$WORKROOT/mtdev-build"
MTDEV_STAGE="$WORKROOT/mtdev-stage"
LIBINPUT_ARCHIVE="$WORKROOT/src/libinput-$LIBINPUT_VERSION.tar.gz"
LIBINPUT_SOURCE="$WORKROOT/src/libinput-$LIBINPUT_VERSION"
LIBINPUT_BUILD="$WORKROOT/libinput-build"
LOG_DIR="$WORKROOT/logs"
CROSS_FILE="$WORKROOT/meson-akaos-x86_64.ini"
TARGET_LIBS="$WORKROOT/target-libs"
PRIVATE_INCLUDE="$WORKROOT/target-include"
LIBEVDEV_PATCH="$ROOT_DIR/tools/libevdev-akaos.patch"
LIBINPUT_PATCH="$ROOT_DIR/tools/libinput-akaos.patch"

fail() { printf '[libinput] %s\n' "$*" >&2; exit 1; }
fail_log() {
    local log="$1" label="$2"
    printf '[libinput] %s failed; see %s\n' "$label" "$log" >&2
    tail -n 160 "$log" >&2 || true
    exit 1
}
fetch_archive() {
    local archive="$1" name="$2" url="$3" expected="$4"
    if [[ ! -s "$archive" ]]; then
        if [[ -s "$SOURCE_CACHE/$name" ]]; then
            cp "$SOURCE_CACHE/$name" "$archive.part"
        else
            curl -fL --retry 3 --connect-timeout 30 --max-time 600 "$url" -o "$archive.part" || \
                fail "download failed: $url"
        fi
        mv "$archive.part" "$archive"
    fi
    printf '%s  %s\n' "$expected" "$archive" | sha256sum -c - >/dev/null || \
        fail "archive checksum mismatch: $archive"
}
extract_archive() {
    local archive="$1" source="$2" required="$3"
    if [[ ! -f "$source/$required" ]]; then
        rm -rf "$source"
        mkdir -p "$source"
        tar -xf "$archive" -C "$source" --strip-components=1
    fi
    touch "$source/.akaos-extracted"
}
apply_patch() {
    local source="$1" patch="$2" label="$3"
    if (cd "$source" && patch --dry-run --fuzz=0 --reverse -p1 < "$patch") >/dev/null 2>&1; then
        printf '[libinput] %s akaOS patch already applied\n' "$label"
    elif (cd "$source" && patch --dry-run --fuzz=0 -p1 < "$patch") >/dev/null 2>&1; then
        (cd "$source" && patch --no-backup-if-mismatch --fuzz=0 -p1 < "$patch")
    else
        fail "$label source does not match $patch"
    fi
}

[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || fail 'AKAOS_LIBINPUT_BUILD_JOBS must be a positive integer'
for tool in curl sha256sum tar patch make meson ninja python3 clang ld.lld llvm-ar \
    llvm-ranlib llvm-nm llvm-readelf llvm-strip pkg-config install readlink; do
    command -v "$tool" >/dev/null 2>&1 || fail "missing build tool: $tool"
done
for prerequisite in "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6" \
    "$LLVM_RESOURCE_DIR/stddef.h" "$LIBEVDEV_PATCH" "$LIBINPUT_PATCH"; do
    [[ -f "$prerequisite" ]] || fail "missing akaOS prerequisite: $prerequisite"
done

mkdir -p "$WORKROOT/src" "$LIBEVDEV_BUILD" "$MTDEV_BUILD" "$LIBINPUT_BUILD" \
    "$LIBEVDEV_STAGE" "$MTDEV_STAGE" "$LOG_DIR" "$TARGET_LIBS" \
    "$SYSROOT/usr/local/lib/pkgconfig" "$SYSROOT/usr/local/include"
export PKG_CONFIG_LIBDIR="$SYSROOT/usr/local/lib/pkgconfig:$SYSROOT/usr/local/share/pkgconfig:$SYSROOT/usr/lib/pkgconfig:$SYSROOT/usr/share/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$SYSROOT"

# libudev is owned by tools/build-upstream-libudev.sh.  Reuse its installed
# target artifacts and never configure or build a second copy here.
for prerequisite in "$SYSROOT/usr/local/lib/libudev.so.1" \
    "$SYSROOT/usr/local/include/libudev.h" "$SYSROOT/usr/local/lib/pkgconfig/libudev.pc"; do
    [[ -f "$prerequisite" ]] || fail "missing installed libudev prerequisite: $prerequisite; run tools/build-upstream-libudev.sh first"
done
pkg-config --exists libudev || fail 'installed libudev pkg-config metadata is not usable'
llvm-nm -D --defined-only "$SYSROOT/usr/local/lib/libudev.so.1" | grep -F ' udev_new' >/dev/null || \
    fail 'installed libudev does not export udev_new'

fetch_archive "$LIBEVDEV_ARCHIVE" "libevdev-$LIBEVDEV_VERSION.tar.xz" "$LIBEVDEV_URL" "$LIBEVDEV_SHA256"
fetch_archive "$MTDEV_ARCHIVE" "mtdev-$MTDEV_VERSION.tar.bz2" "$MTDEV_URL" "$MTDEV_SHA256"
fetch_archive "$LIBINPUT_ARCHIVE" "libinput-$LIBINPUT_VERSION.tar.gz" "$LIBINPUT_URL" "$LIBINPUT_SHA256"
extract_archive "$LIBEVDEV_ARCHIVE" "$LIBEVDEV_SOURCE" meson.build
extract_archive "$MTDEV_ARCHIVE" "$MTDEV_SOURCE" configure
extract_archive "$LIBINPUT_ARCHIVE" "$LIBINPUT_SOURCE" meson.build
grep -Fq "version: '1.13.3'" "$LIBEVDEV_SOURCE/meson.build" || fail 'libevdev source version mismatch'
grep -Fq '[1.1.6]' "$MTDEV_SOURCE/configure.ac" || fail 'mtdev source version mismatch'
grep -Fq "version : '1.28.0'" "$LIBINPUT_SOURCE/meson.build" || fail 'libinput source version mismatch'
apply_patch "$LIBEVDEV_SOURCE" "$LIBEVDEV_PATCH" libevdev
apply_patch "$LIBINPUT_SOURCE" "$LIBINPUT_PATCH" libinput

# The akaOS libc does not install Linux UAPI headers.  libevdev ships the input
# headers it consumes; provide only the small types/ioctl support they require.
mkdir -p "$PRIVATE_INCLUDE/linux" "$PRIVATE_INCLUDE/asm" "$PRIVATE_INCLUDE/asm-generic"
cat >"$PRIVATE_INCLUDE/linux/types.h" <<'EOF'
#ifndef AKAOS_LIBINPUT_LINUX_TYPES_H
#define AKAOS_LIBINPUT_LINUX_TYPES_H
#include <stddef.h>
#include <stdint.h>
typedef int8_t __s8;
typedef uint8_t __u8;
typedef int16_t __s16;
typedef uint16_t __u16;
typedef int32_t __s32;
typedef uint32_t __u32;
typedef int64_t __s64;
typedef uint64_t __u64;
typedef __UINTPTR_TYPE__ __kernel_ulong_t;
typedef __UINTPTR_TYPE__ __kernel_size_t;
#if defined(__x86_64__) && !defined(__BITS_PER_LONG)
#define __BITS_PER_LONG 64
#elif defined(__i386__) && !defined(__BITS_PER_LONG)
#define __BITS_PER_LONG 32
#endif
#endif
EOF
cat >"$PRIVATE_INCLUDE/asm-generic/ioctl.h" <<'EOF'
#ifndef AKAOS_LIBINPUT_ASM_GENERIC_IOCTL_H
#define AKAOS_LIBINPUT_ASM_GENERIC_IOCTL_H
#define _IOC_NRBITS 8
#define _IOC_TYPEBITS 8
#define _IOC_SIZEBITS 14
#define _IOC_DIRBITS 2
#define _IOC_NRMASK ((1 << _IOC_NRBITS) - 1)
#define _IOC_TYPEMASK ((1 << _IOC_TYPEBITS) - 1)
#define _IOC_SIZEMASK ((1 << _IOC_SIZEBITS) - 1)
#define _IOC_DIRMASK ((1 << _IOC_DIRBITS) - 1)
#define _IOC_NRSHIFT 0
#define _IOC_TYPESHIFT (_IOC_NRSHIFT + _IOC_NRBITS)
#define _IOC_SIZESHIFT (_IOC_TYPESHIFT + _IOC_TYPEBITS)
#define _IOC_DIRSHIFT (_IOC_SIZESHIFT + _IOC_SIZEBITS)
#define _IOC_NONE 0U
#define _IOC_WRITE 1U
#define _IOC_READ 2U
#define _IOC(dir, type, nr, size) \
    (((dir) << _IOC_DIRSHIFT) | ((type) << _IOC_TYPESHIFT) | \
     ((nr) << _IOC_NRSHIFT) | ((size) << _IOC_SIZESHIFT))
#define _IOC_TYPECHECK(type) (sizeof(type))
#define _IO(type, nr) _IOC(_IOC_NONE, type, nr, 0)
#define _IOR(type, nr, argtype) _IOC(_IOC_READ, type, nr, _IOC_TYPECHECK(argtype))
#define _IOW(type, nr, argtype) _IOC(_IOC_WRITE, type, nr, _IOC_TYPECHECK(argtype))
#define _IOWR(type, nr, argtype) _IOC(_IOC_READ | _IOC_WRITE, type, nr, _IOC_TYPECHECK(argtype))
#define _IOR_BAD(type, nr, argtype) _IOC(_IOC_READ, type, nr, sizeof(argtype))
#define _IOW_BAD(type, nr, argtype) _IOC(_IOC_WRITE, type, nr, sizeof(argtype))
#define _IOWR_BAD(type, nr, argtype) _IOC(_IOC_READ | _IOC_WRITE, type, nr, sizeof(argtype))
#define _IOC_DIR(nr) (((nr) >> _IOC_DIRSHIFT) & _IOC_DIRMASK)
#define _IOC_TYPE(nr) (((nr) >> _IOC_TYPESHIFT) & _IOC_TYPEMASK)
#define _IOC_NR(nr) (((nr) >> _IOC_NRSHIFT) & _IOC_NRMASK)
#define _IOC_SIZE(nr) (((nr) >> _IOC_SIZESHIFT) & _IOC_SIZEMASK)
#define IOC_IN (_IOC_WRITE << _IOC_DIRSHIFT)
#define IOC_OUT (_IOC_READ << _IOC_DIRSHIFT)
#define IOC_INOUT ((_IOC_WRITE | _IOC_READ) << _IOC_DIRSHIFT)
#define IOCSIZE_MASK (_IOC_SIZEMASK << _IOC_SIZESHIFT)
#define IOCSIZE_SHIFT (_IOC_SIZESHIFT)
#endif
EOF
cat >"$PRIVATE_INCLUDE/asm/ioctl.h" <<'EOF'
#ifndef AKAOS_LIBINPUT_ASM_IOCTL_H
#define AKAOS_LIBINPUT_ASM_IOCTL_H
#include <asm-generic/ioctl.h>
#endif
EOF
mkdir -p "$PRIVATE_INCLUDE/sys"
cat >"$PRIVATE_INCLUDE/sys/syscall.h" <<'EOF'
#ifndef AKAOS_LIBINPUT_SYS_SYSCALL_H
#define AKAOS_LIBINPUT_SYS_SYSCALL_H
#endif
EOF
cat >"$PRIVATE_INCLUDE/sys/ptrace.h" <<'EOF'
#ifndef AKAOS_LIBINPUT_SYS_PTRACE_H
#define AKAOS_LIBINPUT_SYS_PTRACE_H
#define PTRACE_ATTACH 16
#define PTRACE_CONT   7
#define PTRACE_DETACH 17
#endif
EOF

# akaOS implements pthread, dl and rt entry points in libc.so.6.  Private
# aliases satisfy upstream dependency probes; none are published in the sysroot.
ln -sfn "$BUILD_DIR/libc.so.6" "$TARGET_LIBS/libc.so"
ln -sfn "$BUILD_DIR/libm.so.6" "$TARGET_LIBS/libm.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$TARGET_LIBS/librt.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$TARGET_LIBS/libpthread.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$TARGET_LIBS/libdl.so"

MESON_CC="$WORKROOT/libinput-meson-cc.sh"
cat >"$MESON_CC" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
args=()
skip_next=0
for arg in "$@"; do
    if (( skip_next )); then
        skip_next=0
        continue
    fi
    case "$arg" in
        -Wl,-rpath) skip_next=1 ;;
        -Wl,-rpath,*|-Wl,-rpath-link,*|-Wl,-rpath=*)
            IFS=',' read -r -a pieces <<<"${arg#-Wl,}"
            skip_wl=0
            for piece in "${pieces[@]}"; do
                [[ -n "$piece" ]] || continue
                if (( skip_wl )); then skip_wl=0; continue; fi
                if [[ "$piece" == "-rpath" || "$piece" == "-rpath-link" ]]; then skip_wl=1; continue; fi
                [[ "$piece" == -rpath=* || "$piece" == -rpath-link=* ]] || args+=("-Wl,$piece")
            done
            ;;
        *) args+=("$arg") ;;
    esac
done
exec clang --target=x86_64-unknown-none-elf "${args[@]}"
EOF
chmod +x "$MESON_CC"

cat >"$CROSS_FILE" <<EOF
[binaries]
c = ['$MESON_CC']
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

COMMON_CFLAGS="-O2 -g0 -ffunction-sections -fdata-sections -ffreestanding -fno-builtin -fno-strict-aliasing -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC -mno-red-zone -mcmodel=small -nostdinc -idirafter $LLVM_RESOURCE_DIR -D__AKAOS__ -D__linux__ -D_GNU_SOURCE -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE -I$PRIVATE_INCLUDE -I$SYSROOT/usr/local/include -I$SYSROOT/usr/include -I$ROOT_DIR/sdk/include -I$ROOT_DIR/userspace/libc/include -ffile-prefix-map=$ROOT_DIR=/akaos -ffile-prefix-map=$WORKROOT=/akaos-libinput-build"
COMMON_LDFLAGS="-nostdlib -fuse-ld=lld -Wl,--no-undefined -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-z,max-page-size=0x1000 -Wl,-s -Wl,--strip-all -L$TARGET_LIBS -L$SYSROOT/usr/local/lib -L$SYSROOT/usr/lib -L$BUILD_DIR -Wl,--no-as-needed $BUILD_DIR/libm.so.6 $BUILD_DIR/libc.so.6 -Wl,--as-needed"
export CFLAGS="$COMMON_CFLAGS"
export LDFLAGS="$COMMON_LDFLAGS"

printf '[libinput] building libevdev %s\n' "$LIBEVDEV_VERSION"
LIBEVDEV_ARGS=(
    --cross-file "$CROSS_FILE"
    --prefix=/usr/local --libdir=lib --default-library=shared
    --buildtype=release --wrap-mode=nofallback --auto-features=disabled
    -Dtests=disabled -Dtools=disabled -Ddocumentation=disabled
)
if [[ -f "$LIBEVDEV_BUILD/meson-private/coredata.dat" ]]; then
    meson setup --reconfigure "${LIBEVDEV_ARGS[@]}" "$LIBEVDEV_BUILD" "$LIBEVDEV_SOURCE" >"$LOG_DIR/libevdev-configure.log" 2>&1 || \
        fail_log "$LOG_DIR/libevdev-configure.log" 'libevdev configuration'
else
    meson setup "${LIBEVDEV_ARGS[@]}" "$LIBEVDEV_BUILD" "$LIBEVDEV_SOURCE" >"$LOG_DIR/libevdev-configure.log" 2>&1 || \
        fail_log "$LOG_DIR/libevdev-configure.log" 'libevdev configuration'
fi
meson compile -C "$LIBEVDEV_BUILD" --jobs "$JOBS" >"$LOG_DIR/libevdev-build.log" 2>&1 || \
    fail_log "$LOG_DIR/libevdev-build.log" 'libevdev compilation'
DESTDIR="$LIBEVDEV_STAGE" meson install --no-rebuild -C "$LIBEVDEV_BUILD" >"$LOG_DIR/libevdev-install.log" 2>&1 || \
    fail_log "$LOG_DIR/libevdev-install.log" 'libevdev staging'
for subtree in include lib; do
    mkdir -p "$SYSROOT/usr/local/$subtree"
    cp -a "$LIBEVDEV_STAGE/usr/local/$subtree/." "$SYSROOT/usr/local/$subtree/"
done
cat >"$SYSROOT/usr/local/lib/pkgconfig/libevdev.pc" <<EOF
prefix=/usr/local
execdir=\${prefix}/bin
libdir=\${prefix}/lib
includedir=\${prefix}/include

Name: libevdev
Description: Handler library for evdev events
Version: $LIBEVDEV_VERSION
Libs: -L\${libdir} -levdev
Cflags: -I\${includedir}/libevdev-1.0
EOF
mkdir -p "$SYSROOT/usr/local/include/linux" "$SYSROOT/usr/local/include/asm" \
    "$SYSROOT/usr/local/include/asm-generic"
install -m 0644 "$LIBEVDEV_SOURCE/include/linux/linux/input.h" "$SYSROOT/usr/local/include/linux/input.h"
install -m 0644 "$LIBEVDEV_SOURCE/include/linux/linux/input-event-codes.h" "$SYSROOT/usr/local/include/linux/input-event-codes.h"
install -m 0644 "$LIBEVDEV_SOURCE/include/linux/linux/uinput.h" "$SYSROOT/usr/local/include/linux/uinput.h"
install -m 0644 "$PRIVATE_INCLUDE/linux/types.h" "$SYSROOT/usr/local/include/linux/types.h"
install -m 0644 "$PRIVATE_INCLUDE/asm/ioctl.h" "$SYSROOT/usr/local/include/asm/ioctl.h"
install -m 0644 "$PRIVATE_INCLUDE/asm-generic/ioctl.h" "$SYSROOT/usr/local/include/asm-generic/ioctl.h"

# Autoconf must link compile-only probes without receiving library startup
# objects, while executable probes need the akaOS CRT and dynamic loader.
CONFIGURE_CC="$WORKROOT/mtdev-configure-cc.sh"
cat >"$CONFIGURE_CC" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
compile_only=0
shared_link=0
for arg in "$@"; do
    case "$arg" in
        -c|-E|-S|-M|-MM|--version|-dumpversion|-v|-V|-qversion) compile_only=1 ;;
        -shared) shared_link=1 ;;
    esac
done
if (( compile_only || shared_link )); then
    exec "$AKAOS_CC_WRAPPER" "$@"
fi
exec "$AKAOS_CC_WRAPPER" -nostdlib -pie \
    -Wl,--dynamic-linker=/lib/ld-akaos.so -T "$AKAOS_LINKER_SCRIPT" \
    "$AKAOS_USER_CRT0" "$@" \
    -Wl,--no-as-needed "$AKAOS_LIBM" "$AKAOS_LIBC" -Wl,--as-needed
EOF
chmod +x "$CONFIGURE_CC"
export AKAOS_CC_WRAPPER="$ROOT_DIR/tools/akaos-cc-x86_64.sh"
export AKAOS_LINKER_SCRIPT="$ROOT_DIR/userspace/linker/user-dynamic.ld"
export AKAOS_USER_CRT0="$BUILD_DIR/user-dynamic-crt0.o"
export AKAOS_LIBM="$BUILD_DIR/libm.so.6"
export AKAOS_LIBC="$BUILD_DIR/libc.so.6"
for prerequisite in "$AKAOS_CC_WRAPPER" "$AKAOS_LINKER_SCRIPT" "$AKAOS_USER_CRT0"; do
    [[ -f "$prerequisite" ]] || fail "missing akaOS prerequisite: $prerequisite"
done

printf '[libinput] building mtdev %s\n' "$MTDEV_VERSION"
(
    cd "$MTDEV_BUILD"
    env CC="$CONFIGURE_CC" AR=llvm-ar RANLIB=llvm-ranlib \
        CFLAGS="$COMMON_CFLAGS" CPPFLAGS="-I$PRIVATE_INCLUDE" LDFLAGS="$COMMON_LDFLAGS" \
        "$MTDEV_SOURCE/configure" --build=x86_64-pc-linux-gnu --host=x86_64-akaos-linux-gnu \
        --prefix=/usr/local --libdir=/usr/local/lib --includedir=/usr/local/include \
        --enable-shared --disable-static
) >"$LOG_DIR/mtdev-configure.log" 2>&1 || fail_log "$LOG_DIR/mtdev-configure.log" 'mtdev configuration'
make -C "$MTDEV_BUILD/src" -j "$JOBS" >"$LOG_DIR/mtdev-build.log" 2>&1 || \
    fail_log "$LOG_DIR/mtdev-build.log" 'mtdev compilation'
DESTDIR="$MTDEV_STAGE" make -C "$MTDEV_BUILD/src" install >"$LOG_DIR/mtdev-install.log" 2>&1 || \
    fail_log "$LOG_DIR/mtdev-install.log" 'mtdev staging'
for subtree in include lib; do
    mkdir -p "$SYSROOT/usr/local/$subtree"
    cp -a "$MTDEV_STAGE/usr/local/$subtree/." "$SYSROOT/usr/local/$subtree/"
done
cat >"$SYSROOT/usr/local/lib/pkgconfig/mtdev.pc" <<EOF
prefix=/usr/local
execdir=\${prefix}/bin
libdir=\${prefix}/lib
includedir=\${prefix}/include

Name: mtdev
Description: Multitouch Protocol Translation Library
Version: $MTDEV_VERSION
Libs: -L\${libdir} -lmtdev
Cflags: -I\${includedir}
EOF

printf '[libinput] building libinput %s\n' "$LIBINPUT_VERSION"
LIBINPUT_ARGS=(
    --cross-file "$CROSS_FILE"
    --prefix=/usr/local --libdir=lib --default-library=shared
    --buildtype=release --wrap-mode=nofallback --auto-features=disabled
    -Dtests=false -Dinstall-tests=false -Ddebug-gui=false -Dlibwacom=false
    -Ddocumentation=false
)
rm -rf "$LIBINPUT_BUILD" && mkdir -p "$LIBINPUT_BUILD"
meson setup "${LIBINPUT_ARGS[@]}" "$LIBINPUT_BUILD" "$LIBINPUT_SOURCE" >"$LOG_DIR/libinput-configure.log" 2>&1 || \
    fail_log "$LOG_DIR/libinput-configure.log" 'libinput configuration'
ninja -C "$LIBINPUT_BUILD" -j "$JOBS" libinput.so.10.13.0 >"$LOG_DIR/libinput-build.log" 2>&1 || \
    fail_log "$LOG_DIR/libinput-build.log" 'libinput compilation'
[[ -f "$LIBINPUT_BUILD/libinput.so.10.13.0" ]] || fail 'Meson did not produce libinput.so.10.13.0'
install -m 0755 "$LIBINPUT_BUILD/libinput.so.10.13.0" "$SYSROOT/usr/local/lib/libinput.so.10.13.0"
ln -sfn libinput.so.10.13.0 "$SYSROOT/usr/local/lib/libinput.so.10"
ln -sfn libinput.so.10 "$SYSROOT/usr/local/lib/libinput.so"
install -m 0644 "$LIBINPUT_SOURCE/src/libinput.h" "$SYSROOT/usr/local/include/libinput.h"
mkdir -p "$SYSROOT/usr/local/share/libinput/quirks"
cp -a "$LIBINPUT_SOURCE/quirks/." "$SYSROOT/usr/local/share/libinput/quirks/"
cat >"$SYSROOT/usr/local/lib/pkgconfig/libinput.pc" <<EOF
prefix=/usr/local
execdir=\${prefix}/bin
libdir=\${prefix}/lib
includedir=\${prefix}/include
datadir=\${prefix}/share

Name: Libinput
Description: Input device library
Version: $LIBINPUT_VERSION
Requires.private: libevdev mtdev libudev
Libs: -L\${libdir} -linput
Cflags: -I\${includedir}
EOF

verify_build_flags() {
    local file="$1" label="$2"
    grep -Fq -- '-fstack-protector-strong' "$file" || fail "$label stack protector is absent from the configured build"
    grep -Fq -- '-D_FORTIFY_SOURCE=2' "$file" || fail "$label FORTIFY is absent from the configured build"
    grep -Fq -- '-fPIC' "$file" || fail "$label PIC is absent from the configured build"
}
verify_library() {
    local label="$1" library="$2" soname="$3" symbol="$4" allowed="$5"
    local header programs dynamic sections dynsyms line needed
    [[ -f "$library" ]] || fail "$label installation did not produce $library"
    header="$(llvm-readelf -hW "$library")"
    programs="$(llvm-readelf -lW "$library")"
    dynamic="$(llvm-readelf -dW "$library")"
    sections="$(llvm-readelf -SW "$library")"
    dynsyms="$(llvm-readelf --dyn-syms -W "$library")"
    grep -Eq 'Class:[[:space:]]+ELF64' <<<"$header" || fail "$label is not ELF64"
    grep -Eq 'Type:[[:space:]]+DYN' <<<"$header" || fail "$label is not a shared object"
    grep -Eq 'Machine:[[:space:]]+Advanced Micro Devices X86-64' <<<"$header" || fail "$label has the wrong architecture"
    grep -Fq "Library soname: [$soname]" <<<"$dynamic" || fail "$label has the wrong SONAME"
    grep -q 'GNU_RELRO' <<<"$programs" || fail "$label lacks GNU_RELRO"
    grep -Eq '\(BIND_NOW\)|\(FLAGS_1\).*[[:space:]]NOW([[:space:]]|$)' <<<"$dynamic" || fail "$label lacks BIND_NOW"
    grep -Eq 'GNU_STACK.*[[:space:]]RW[[:space:]]+0x' <<<"$programs" || fail "$label lacks a non-executable stack"
    if grep -Eq '[[:space:]]\.symtab[[:space:]]' <<<"$sections"; then fail "$label is not stripped"; fi
    grep -q '__stack_chk_fail' <<<"$dynsyms" || fail "$label has no stack-protector reference"
    if grep -Eq '\((RPATH|RUNPATH|TEXTREL)\)|Requesting program interpreter' <<<"$dynamic$programs"; then
        fail "$label contains an rpath, text relocation, or interpreter"
    fi
    while IFS= read -r line; do
        if [[ "$line" =~ Shared\ library:\ \[([^]]+)\] ]]; then
            needed="${BASH_REMATCH[1]}"
            case " $allowed " in
                *" $needed "*) ;;
                *) fail "$label has an unexpected dependency: $needed" ;;
            esac
        fi
    done <<<"$dynamic"
    local syms
    syms="$(llvm-nm -D --defined-only "$library")"
    grep -Eq "[[:space:]]$symbol(@@|$)" <<<"$syms" || fail "$label does not export $symbol"
    printf '[PASS] %s %s: ELF64 x86_64, SONAME, PIC, full RELRO/NOW, NX stack, stripped, stack protector, FORTIFY flags\n' "$label" "$soname"
}
compile_smoke() {
    local source="$1" output="$2"
    shift 2
    clang --target=x86_64-unknown-none-elf -std=c11 -Os -ffreestanding -fno-builtin \
        -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC -mno-red-zone \
        -nostdinc -idirafter "$LLVM_RESOURCE_DIR" -D__AKAOS__ -D__linux__ -D_GNU_SOURCE \
        -I"$SYSROOT/usr/local/include" -I"$SYSROOT/usr/local/include/libevdev-1.0" -I"$SYSROOT/usr/include" \
        -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include" \
        -fPIC -shared -nostdlib -fuse-ld=lld -Wl,--no-undefined \
        -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-s \
        "$source" "$@" -L"$SYSROOT/usr/local/lib" \
        "$BUILD_DIR/libm.so.6" "$BUILD_DIR/libc.so.6" -o "$output"
}

verify_build_flags "$LIBEVDEV_BUILD/build.ninja" libevdev
verify_build_flags "$MTDEV_BUILD/src/Makefile" mtdev
verify_build_flags "$LIBINPUT_BUILD/build.ninja" libinput
verify_library libevdev "$SYSROOT/usr/local/lib/libevdev.so.2" libevdev.so.2 libevdev_new_from_fd 'libc.so.6 libm.so.6'
verify_library mtdev "$SYSROOT/usr/local/lib/libmtdev.so.1" libmtdev.so.1 mtdev_new_open 'libc.so.6 libm.so.6'
verify_library libinput "$SYSROOT/usr/local/lib/libinput.so.10" libinput.so.10 libinput_path_create_context \
    'libc.so.6 libm.so.6 libevdev.so.2 libmtdev.so.1 libudev.so.1'

LIBEVDEV_SMOKE="$WORKROOT/libevdev-smoke.c"
printf '%s\n' '#include <libevdev/libevdev.h>' \
    '_Static_assert(sizeof(struct input_event) == 24, "unexpected Linux input event ABI");' \
    'void *akaos_libevdev_smoke(void) { struct libevdev *dev = libevdev_new(); libevdev_free(dev); return 0; }' >"$LIBEVDEV_SMOKE"
compile_smoke "$LIBEVDEV_SMOKE" "$WORKROOT/libevdev-smoke.so" -Wl,-l:libevdev.so.2
MTDEV_SMOKE="$WORKROOT/mtdev-smoke.c"
printf '%s\n' '#include <mtdev.h>' \
    'void akaos_mtdev_smoke(void) {' \
    '    struct mtdev *dev = mtdev_new_open(-1);' \
    '    if (dev) mtdev_close_delete(dev);' \
    '}' >"$MTDEV_SMOKE"
compile_smoke "$MTDEV_SMOKE" "$WORKROOT/mtdev-smoke.so" -Wl,-l:libmtdev.so.1
LIBINPUT_SMOKE="$WORKROOT/libinput-smoke.c"
printf '%s\n' '#include <libinput.h>' \
    'void *akaos_libinput_smoke(void) {' \
    '    struct libinput *context = libinput_path_create_context(0, 0);' \
    '    if (context) libinput_unref(context);' \
    '    return 0;' \
    '}' >"$LIBINPUT_SMOKE"
compile_smoke "$LIBINPUT_SMOKE" "$WORKROOT/libinput-smoke.so" -Wl,-l:libinput.so.10

for required_file in "$SYSROOT/usr/local/include/libevdev-1.0/libevdev/libevdev.h" \
    "$SYSROOT/usr/local/include/mtdev.h" "$SYSROOT/usr/local/include/libinput.h" \
    "$SYSROOT/usr/local/include/linux/input.h" \
    "$SYSROOT/usr/local/lib/pkgconfig/libevdev.pc" \
    "$SYSROOT/usr/local/lib/pkgconfig/mtdev.pc" \
    "$SYSROOT/usr/local/lib/pkgconfig/libinput.pc"; do
    [[ -f "$required_file" ]] || fail "missing installed development file: $required_file"
done
[[ "$(pkg-config --modversion libevdev)" == "$LIBEVDEV_VERSION" ]] || fail 'libevdev pkg-config version verification failed'
[[ "$(pkg-config --modversion mtdev)" == "$MTDEV_VERSION" ]] || fail 'mtdev pkg-config version verification failed'
[[ "$(pkg-config --modversion libinput)" == "$LIBINPUT_VERSION" ]] || fail 'libinput pkg-config version verification failed'
for package in libevdev mtdev libinput; do
    pkg_cflags="$(pkg-config --cflags "$package")"
    pkg_libs="$(pkg-config --libs --static "$package")"
    [[ "$pkg_cflags" == *"$SYSROOT/usr/local/include"* ]] || fail "$package pkg-config metadata does not use target headers"
    if [[ "$pkg_libs" == *'-lpthread'* || "$pkg_libs" == *'-lrt'* || "$pkg_libs" == *'-ldl'* || \
          "$pkg_libs" == *libstdc++* || "$pkg_libs" == *libgcc_s* || "$pkg_libs" == *"$WORKROOT"* ]]; then
        fail "$package pkg-config metadata refers to host or private libraries"
    fi
done
printf '[DONE] Upstream libinput %s x86_64 with libevdev %s and mtdev %s: %s\n' \
    "$LIBINPUT_VERSION" "$LIBEVDEV_VERSION" "$MTDEV_VERSION" \
    "$(readlink -f "$SYSROOT/usr/local/lib/libinput.so.10")"

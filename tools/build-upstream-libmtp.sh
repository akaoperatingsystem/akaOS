#!/usr/bin/env bash
# Cross-build libmtp and its pinned libusb prerequisite for akaOS x86_64.
set -Eeuo pipefail
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH
unset PKG_CONFIG_PATH PKG_CONFIG_LIBDIR PKG_CONFIG_SYSROOT_DIR
unset CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS LIBS AR RANLIB LD STRIP
export LC_ALL=C TZ=UTC PYTHONDONTWRITEBYTECODE=1 SOURCE_DATE_EPOCH=1792683981 ZERO_AR_DATE=1
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
SOURCE_ROOT="$BUILD_DIR/upstream-source"
SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
SOURCE_CACHE="${AKAOS_FILEMANAGER_SOURCE_CACHE:-$HOME/.cache/akaos/filemanager-sources}"
LLVM_RESOURCE_DIR="${AKAOS_LLVM_RESOURCE_DIR:-/usr/lib/llvm-21/lib/clang/21/include}"
JOBS="${AKAOS_LIBMTP_BUILD_JOBS:-2}"
CC_WRAPPER="$ROOT_DIR/tools/akaos-cc-x86_64.sh"

LIBUSB_VERSION=1.0.29
LIBUSB_SHA256=5977fc950f8d1395ccea9bd48c06b3f808fd3c2c961b44b0c2e6e29fc3a70a85
LIBUSB_ARCHIVE="$SOURCE_ROOT/libusb-$LIBUSB_VERSION.tar.bz2"
LIBUSB_SOURCE="$SOURCE_ROOT/libusb-$LIBUSB_VERSION"
LIBMTP_VERSION=1.1.22
WORKROOT="${AKAOS_LIBMTP_WORKROOT:-$HOME/.cache/akaos/libmtp-$LIBMTP_VERSION/x86_64-akaos}"
LIBUSB_BUILD="$WORKROOT/libusb-build"
LIBUSB_URL=https://github.com/libusb/libusb/releases/download/v1.0.29/libusb-1.0.29.tar.bz2

LIBMTP_SHA256=c3fcf411aea9cb9643590cbc9df99fa5fe30adcac695024442973d76fa5f87bc
LIBMTP_ARCHIVE="$SOURCE_ROOT/libmtp-$LIBMTP_VERSION.tar.gz"
LIBMTP_SOURCE="$SOURCE_ROOT/libmtp-$LIBMTP_VERSION"
LIBMTP_BUILD="$WORKROOT/libmtp-build"
LIBMTP_URL=https://downloads.sourceforge.net/project/libmtp/libmtp/1.1.22/libmtp-1.1.22.tar.gz

fail() { printf '[libmtp] %s\n' "$*" >&2; exit 1; }
fail_log() {
    local log="$1" label="$2"
    printf '[libmtp] %s failed; see %s\n' "$label" "$log" >&2
    tail -n 120 "$log" >&2 || true
    exit 1
}
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || fail 'AKAOS_LIBMTP_BUILD_JOBS must be a positive integer'
for tool in curl sha256sum tar make patch clang ld.lld llvm-ar llvm-ranlib llvm-nm llvm-readelf pkg-config install; do
    command -v "$tool" >/dev/null 2>&1 || fail "missing build tool: $tool"
done
for prerequisite in "$CC_WRAPPER" "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6" \
    "$BUILD_DIR/user-dynamic-crt0.o" "$ROOT_DIR/userspace/linker/user-dynamic.ld"; do
    [[ -f "$prerequisite" ]] || fail "missing akaOS prerequisite: $prerequisite"
done
[[ -f "$LLVM_RESOURCE_DIR/stddef.h" ]] || fail "missing Clang resource headers: $LLVM_RESOURCE_DIR"

fetch_archive() {
    local archive="$1" cache_name="$2" url="$3" expected="$4"
    if [[ ! -s "$archive" ]]; then
        if [[ -s "$SOURCE_CACHE/$cache_name" ]]; then
            cp "$SOURCE_CACHE/$cache_name" "$archive.part"
        else
            curl -fL --retry 3 --max-time 600 "$url" -o "$archive.part"
        fi
        mv "$archive.part" "$archive"
    fi
    printf '%s  %s\n' "$expected" "$archive" | sha256sum -c - >/dev/null || fail "archive checksum mismatch: $archive"
}
extract_archive() {
    local archive="$1" source_dir="$2" required="$3"
    if [[ ! -f "$source_dir/$required" ]]; then
        rm -rf "$source_dir"
        mkdir -p "$source_dir"
        tar -xf "$archive" -C "$source_dir" --strip-components=1
    fi
    touch "$source_dir/.akaos-extracted"
}

PRIVATE_INCLUDE="$WORKROOT/private-include"
PRIVATE_LIB_DIR="$WORKROOT/target-libs"
mkdir -p "$SOURCE_ROOT" "$LIBUSB_BUILD" "$LIBMTP_BUILD" "$PRIVATE_INCLUDE/asm" "$PRIVATE_INCLUDE/linux" "$PRIVATE_INCLUDE/sys" "$PRIVATE_LIB_DIR" "$SYSROOT/usr/local/lib/pkgconfig"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/libc.so"
ln -sfn "$BUILD_DIR/libm.so.6" "$PRIVATE_LIB_DIR/libm.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/libpthread.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/libdl.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/librt.so"
cat >"$PRIVATE_INCLUDE/asm/types.h" <<'EOF'
#ifndef AKAOS_LIBUSB_ASM_TYPES_H
#define AKAOS_LIBUSB_ASM_TYPES_H
#include <stdint.h>
typedef int8_t __s8;
typedef uint8_t __u8;
typedef int16_t __s16;
typedef uint16_t __u16;
typedef int32_t __s32;
typedef uint32_t __u32;
typedef int64_t __s64;
typedef uint64_t __u64;
#endif
EOF
cat >"$PRIVATE_INCLUDE/linux/types.h" <<'EOF'
#ifndef AKAOS_LIBUSB_LINUX_TYPES_H
#define AKAOS_LIBUSB_LINUX_TYPES_H
#include <asm/types.h>
typedef __u16 __le16;
typedef __u16 __be16;
typedef __u32 __le32;
typedef __u32 __be32;
typedef __u64 __le64;
typedef __u64 __be64;
#endif
EOF
cat >"$PRIVATE_INCLUDE/sys/vfs.h" <<'EOF'
#ifndef AKAOS_LIBUSB_SYS_VFS_H
#define AKAOS_LIBUSB_SYS_VFS_H
#include <sys/statfs.h>
#endif
EOF
cat >"$PRIVATE_INCLUDE/linux/netlink.h" <<'EOF'
#ifndef AKAOS_LIBUSB_LINUX_NETLINK_H
#define AKAOS_LIBUSB_LINUX_NETLINK_H
#include <stdint.h>
#include <sys/socket.h>
#define NETLINK_KOBJECT_UEVENT 15
struct sockaddr_nl {
    sa_family_t nl_family;
    unsigned short nl_pad;
    uint32_t nl_pid;
    uint32_t nl_groups;
};
struct nlmsghdr {
    uint32_t nlmsg_len;
    uint16_t nlmsg_type;
    uint16_t nlmsg_flags;
    uint32_t nlmsg_seq;
    uint32_t nlmsg_pid;
};
#endif
EOF
fetch_archive "$LIBUSB_ARCHIVE" "libusb-$LIBUSB_VERSION.tar.bz2" "$LIBUSB_URL" "$LIBUSB_SHA256"
fetch_archive "$LIBMTP_ARCHIVE" "libmtp-$LIBMTP_VERSION.tar.gz" "$LIBMTP_URL" "$LIBMTP_SHA256"
extract_archive "$LIBUSB_ARCHIVE" "$LIBUSB_SOURCE" configure
extract_archive "$LIBMTP_ARCHIVE" "$LIBMTP_SOURCE" configure

# Autoconf must be able to link its compile-only probes, while libtool must
# not receive the executable startup objects when producing shared libraries.
CONFIGURE_CC="$BUILD_DIR/upstream-build/libmtp-autoconf-cc.sh"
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
if (( compile_only )); then
    exec "$AKAOS_CC_WRAPPER" "$@"
fi
if (( shared_link )); then
    args=()
    skip_next=0
    for arg in "$@"; do
        if (( skip_next )); then
            skip_next=0
            continue
        fi
        case "$arg" in
            -Wl,-rpath) skip_next=1 ;;
            -Wl,-rpath,*|-Wl,-rpath-link,*|-Wl,-rpath=*) ;;
            *) args+=("$arg") ;;
        esac
    done
    exec "$AKAOS_CC_WRAPPER" "${args[@]}"
fi
exec "$AKAOS_CC_WRAPPER" -nostdlib -pie \
    -Wl,--dynamic-linker=/lib/ld-akaos.so -T "$AKAOS_LINKER_SCRIPT" \
    "$AKAOS_USER_CRT0" "$@" \
    -Wl,--no-as-needed "$AKAOS_LIBM" "$AKAOS_LIBC" -Wl,--as-needed
EOF
chmod +x "$CONFIGURE_CC"
export AKAOS_CC_WRAPPER="$CC_WRAPPER"
export AKAOS_LINKER_SCRIPT="$ROOT_DIR/userspace/linker/user-dynamic.ld"
export AKAOS_USER_CRT0="$BUILD_DIR/user-dynamic-crt0.o"
export AKAOS_LIBM="$BUILD_DIR/libm.so.6"
export AKAOS_LIBC="$BUILD_DIR/libc.so.6"

COMMON_CFLAGS="-Os -g0 -ffunction-sections -fdata-sections -ffreestanding -fno-builtin -fno-strict-aliasing -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC -mno-red-zone -mcmodel=small -nostdinc -idirafter $LLVM_RESOURCE_DIR -idirafter $PRIVATE_INCLUDE -D__AKAOS__ -D__linux__ -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE -D_GNU_SOURCE -I$ROOT_DIR/sdk/include -I$ROOT_DIR/userspace/libc/include -ffile-prefix-map=$ROOT_DIR=/akaos"
COMMON_LDFLAGS="-nostdlib -fuse-ld=lld -Wl,--no-undefined -Wl,--gc-sections -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-z,max-page-size=0x1000 -Wl,-s -Wl,--strip-all -L$PRIVATE_LIB_DIR -L$SYSROOT/usr/local/lib -L$BUILD_DIR -Wl,--no-as-needed $BUILD_DIR/libm.so.6 $BUILD_DIR/libc.so.6 -Wl,--as-needed"

export PKG_CONFIG_LIBDIR="$SYSROOT/usr/local/lib/pkgconfig:$SYSROOT/usr/local/share/pkgconfig:$SYSROOT/usr/lib/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$SYSROOT"
printf '[libmtp] Configuring libusb %s\n' "$LIBUSB_VERSION"
(
    cd "$LIBUSB_BUILD"
    env CC="$CONFIGURE_CC" CXX=clang++ AR=llvm-ar RANLIB=llvm-ranlib \
        CFLAGS="$COMMON_CFLAGS" CPPFLAGS="-I$LIBUSB_SOURCE" LDFLAGS="$COMMON_LDFLAGS" \
        "$LIBUSB_SOURCE/configure" --build=x86_64-pc-linux-gnu --host=x86_64-akaos-linux-gnu \
        --prefix=/usr/local --libdir=/usr/local/lib --includedir=/usr/local/include \
        --enable-shared --disable-static --disable-udev \
        --disable-examples-build --disable-tests-build
) >"$LIBUSB_BUILD/configure.log" 2>&1 || fail_log "$LIBUSB_BUILD/configure.log" 'libusb configuration'
make -C "$LIBUSB_BUILD/libusb" -j "$JOBS" >"$LIBUSB_BUILD/build.log" 2>&1 || fail_log "$LIBUSB_BUILD/build.log" 'libusb compilation'
make -C "$LIBUSB_BUILD/libusb" install DESTDIR="$SYSROOT" >"$LIBUSB_BUILD/install.log" 2>&1 || fail_log "$LIBUSB_BUILD/install.log" 'libusb installation'
install -m 0644 "$LIBUSB_BUILD/libusb-1.0.pc" "$SYSROOT/usr/local/lib/pkgconfig/libusb-1.0.pc"

printf '[libmtp] Configuring libmtp %s\n' "$LIBMTP_VERSION"
(
    cd "$LIBMTP_BUILD"
    env CC="$CONFIGURE_CC" CXX=clang++ AR=llvm-ar RANLIB=llvm-ranlib \
        CFLAGS="$COMMON_CFLAGS" CPPFLAGS="-I$LIBMTP_BUILD -I$LIBMTP_SOURCE/src" \
        LDFLAGS="$COMMON_LDFLAGS -L$SYSROOT/usr/local/lib" \
        "$LIBMTP_SOURCE/configure" --build=x86_64-pc-linux-gnu --host=x86_64-akaos-linux-gnu \
        --prefix=/usr/local --libdir=/usr/local/lib --includedir=/usr/local/include \
        --enable-shared --disable-static --disable-mtpz --disable-doxygen --disable-rpath \
        --with-udev=/usr/lib/udev
) >"$LIBMTP_BUILD/configure.log" 2>&1 || fail_log "$LIBMTP_BUILD/configure.log" 'libmtp configuration'
make -C "$LIBMTP_BUILD/src" -j "$JOBS" >"$LIBMTP_BUILD/build.log" 2>&1 || fail_log "$LIBMTP_BUILD/build.log" 'libmtp compilation'
make -C "$LIBMTP_BUILD/src" install DESTDIR="$SYSROOT" >"$LIBMTP_BUILD/install.log" 2>&1 || fail_log "$LIBMTP_BUILD/install.log" 'libmtp installation'
install -m 0644 "$LIBMTP_BUILD/libmtp.pc" "$SYSROOT/usr/local/lib/pkgconfig/libmtp.pc"

verify_library() {
    local label="$1" library="$2" soname="$3" symbol="$4"
    local header programs dynamic sections dynsyms needed
    [[ -f "$library" ]] || fail "$label installation did not produce $library"
    header="$(llvm-readelf -hW "$library")"
    programs="$(llvm-readelf -lW "$library")"
    dynamic="$(llvm-readelf -dW "$library")"
    sections="$(llvm-readelf -SW "$library")"
    dynsyms="$(llvm-readelf --dyn-syms -W "$library")"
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
    while IFS= read -r needed; do
        [[ -n "$needed" ]] || continue
        case "$needed" in
            *'[libc.so.6]'|*'[libm.so.6]') ;;
            *'[libusb-1.0.so.0]') [[ "$label" == libmtp ]] || fail "$label has an unexpected dependency: $needed" ;;
            *) fail "$label has an unexpected dependency: $needed" ;;
        esac
    done < <(grep 'Shared library:' <<<"$dynamic" || true)
    local syms
    syms="$(llvm-nm -D --defined-only "$library")"
    grep -Eq "[[:space:]]$symbol(@@|$)" <<<"$syms" || fail "$label does not export $symbol"
    printf '[PASS] %s %s: ELF64 x86_64, SONAME, full RELRO/NOW, NX stack, stripped, stack protector\n' "$label" "$soname"
}
verify_library libusb "$SYSROOT/usr/local/lib/libusb-1.0.so.0.5.0" libusb-1.0.so.0 libusb_get_version
verify_library libmtp "$SYSROOT/usr/local/lib/libmtp.so.9.4.0" libmtp.so.9 LIBMTP_Init

LIBUSB_SMOKE="$LIBUSB_BUILD/smoke.c"
printf '%s\n' '#include <libusb-1.0/libusb.h>' \
    'const void *akaos_libusb_version(void) { return libusb_get_version(); }' >"$LIBUSB_SMOKE"
clang --target=x86_64-unknown-none-elf -std=c11 -Os -ffreestanding -fno-builtin \
    -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC -mno-red-zone \
    -nostdinc -idirafter "$LLVM_RESOURCE_DIR" -D__AKAOS__ \
    -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include" \
    -I"$SYSROOT/usr/local/include" -fPIC -shared -nostdlib -fuse-ld=lld \
    -Wl,--no-undefined -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-s \
    "$LIBUSB_SMOKE" -L"$SYSROOT/usr/local/lib" -Wl,-l:libusb-1.0.so.0 \
    "$BUILD_DIR/libm.so.6" "$BUILD_DIR/libc.so.6" -o "$LIBUSB_BUILD/smoke.so"

LIBMTP_SMOKE="$LIBMTP_BUILD/smoke.c"
printf '%s\n' '#include <libmtp.h>' \
    '_Static_assert(sizeof(LIBMTP_VERSION_STRING) == sizeof("1.1.22"), "unexpected libmtp version");' \
    'const char *akaos_libmtp_version(void) { return LIBMTP_VERSION_STRING; }' \
    'void akaos_libmtp_init(void) { LIBMTP_Init(); }' >"$LIBMTP_SMOKE"
clang --target=x86_64-unknown-none-elf -std=c11 -Os -ffreestanding -fno-builtin \
    -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC -mno-red-zone \
    -nostdinc -idirafter "$LLVM_RESOURCE_DIR" -D__AKAOS__ \
    -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include" \
    -I"$SYSROOT/usr/local/include" -fPIC -shared -nostdlib -fuse-ld=lld \
    -Wl,--no-undefined -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-s \
    "$LIBMTP_SMOKE" -L"$SYSROOT/usr/local/lib" -Wl,-l:libmtp.so.9 \
    -Wl,-l:libusb-1.0.so.0 "$BUILD_DIR/libm.so.6" "$BUILD_DIR/libc.so.6" \
    -o "$LIBMTP_BUILD/smoke.so"

for required_file in "$SYSROOT/usr/local/include/libusb-1.0/libusb.h" \
    "$SYSROOT/usr/local/lib/pkgconfig/libusb-1.0.pc" "$SYSROOT/usr/local/include/libmtp.h" \
    "$SYSROOT/usr/local/lib/pkgconfig/libmtp.pc"; do
    [[ -f "$required_file" ]] || fail "missing installed development file: $required_file"
done
[[ "$(pkg-config --modversion libusb-1.0)" == "$LIBUSB_VERSION" ]] || fail 'libusb pkg-config version verification failed'
[[ "$(pkg-config --modversion libmtp)" == "$LIBMTP_VERSION" ]] || fail 'libmtp pkg-config version verification failed'
if [[ "$(pkg-config --libs --static libmtp)" == *'-lpthread'* || "$(pkg-config --libs --static libmtp)" == *'-lrt'* || "$(pkg-config --libs --static libmtp)" == *'-ldl'* ]]; then
    fail 'libmtp pkg-config metadata refers to unavailable host compatibility libraries'
fi
printf '[DONE] Upstream libmtp %s x86_64 with libusb %s: %s\n' \
    "$LIBMTP_VERSION" "$LIBUSB_VERSION" "$SYSROOT/usr/local/lib/libmtp.so.9.0.13"

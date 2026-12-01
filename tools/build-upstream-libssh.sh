#!/usr/bin/env bash
# Cross-build libssh and its pinned OpenSSL crypto prerequisite for akaOS.
set -euo pipefail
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
JOBS="${AKAOS_LIBSSH_BUILD_JOBS:-4}"

LIBSSH_VERSION=0.11.3
OPENSSL_VERSION=3.5.4
OPENSSL_SHA256=967311f84955316969bdb1d8d4b983718ef42338639c621ec4c34fddef355e99
OPENSSL_ARCHIVE="$SOURCE_ROOT/openssl-$OPENSSL_VERSION.tar.gz"
OPENSSL_SOURCE="${AKAOS_OPENSSL_SOURCE:-$HOME/.cache/akaos/libssh-$LIBSSH_VERSION/openssl-$OPENSSL_VERSION}"
OPENSSL_BUILD="${AKAOS_OPENSSL_BUILD:-$HOME/.cache/akaos/libssh-$LIBSSH_VERSION/openssl-build}"
OPENSSL_URL=https://github.com/openssl/openssl/releases/download/openssl-3.5.4/openssl-3.5.4.tar.gz
OPENSSL_PATCH="$ROOT_DIR/tools/openssl-akaos.patch"
LIBSSH_SHA256=7d8a1361bb094ec3f511964e78a5a4dba689b5986e112afabe4f4d0d6c6125c3
LIBSSH_ARCHIVE="$SOURCE_ROOT/libssh-$LIBSSH_VERSION.tar.xz"
LIBSSH_SOURCE="${AKAOS_LIBSSH_SOURCE:-$HOME/.cache/akaos/libssh-$LIBSSH_VERSION/source}"
LIBSSH_BUILD="${AKAOS_LIBSSH_BUILD:-$HOME/.cache/akaos/libssh-$LIBSSH_VERSION/build}"
LIBSSH_URL=https://www.libssh.org/files/0.11/libssh-0.11.3.tar.xz

fail() { printf '[libssh] %s\n' "$*" >&2; exit 1; }
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || fail 'AKAOS_LIBSSH_BUILD_JOBS must be a positive integer'
for tool in curl sha256sum tar patch make perl cmake ninja clang clang++ llvm-ar llvm-ranlib llvm-nm llvm-objdump llvm-readelf pkg-config install; do
    command -v "$tool" >/dev/null 2>&1 || fail "missing build tool: $tool"
done
for prerequisite in "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6" "$SYSROOT/usr/lib/libz.so.1.3.1"; do
    [[ -f "$prerequisite" ]] || fail "missing akaOS prerequisite: $prerequisite"
done
[[ -f "$LLVM_RESOURCE_DIR/stddef.h" ]] || fail "missing Clang resource headers: $LLVM_RESOURCE_DIR"
# Apply tools/openssl-akaos.patch if present

fetch_archive() {
    local archive="$1" cache_name="$2" url="$3" expected="$4"
    if [[ ! -s "$archive" ]]; then
        if [[ -s "$SOURCE_CACHE/$cache_name" ]]; then
            cp "$SOURCE_CACHE/$cache_name" "$archive.part"
        else
            curl -fL --retry 3 --max-time 900 "$url" -o "$archive.part"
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
apply_patch() {
    local source_dir="$1" patch_file="$2" label="$3"
    if (cd "$source_dir" && patch --dry-run --fuzz=0 --reverse -p1 < "$patch_file") >/dev/null 2>&1; then
        :
    elif (cd "$source_dir" && patch --dry-run --fuzz=0 -p1 < "$patch_file") >/dev/null 2>&1; then
        (cd "$source_dir" && patch --no-backup-if-mismatch --fuzz=0 -p1 < "$patch_file")
    else
        fail "$label source does not match $(basename "$patch_file")"
    fi
}

mkdir -p "$SOURCE_ROOT" "$OPENSSL_BUILD" "$LIBSSH_BUILD" "$SYSROOT/usr/local/lib/pkgconfig"
fetch_archive "$OPENSSL_ARCHIVE" "openssl-$OPENSSL_VERSION.tar.gz" "$OPENSSL_URL" "$OPENSSL_SHA256"
extract_archive "$OPENSSL_ARCHIVE" "$OPENSSL_SOURCE" Configure
OPENSSL_PATCH_HASH=none
if [[ -f "$OPENSSL_PATCH" ]]; then
    apply_patch "$OPENSSL_SOURCE" "$OPENSSL_PATCH" OpenSSL
    OPENSSL_PATCH_HASH="$(sha256sum "$OPENSSL_PATCH" | cut -d' ' -f1)"
fi

OPENSSL_CFLAGS="-Os -g0 -ffunction-sections -fdata-sections -ffreestanding -fno-builtin -fno-strict-aliasing -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC -mno-red-zone -mcmodel=small -nostdinc -idirafter $LLVM_RESOURCE_DIR -D__AKAOS__ -D__linux__ -D_REENTRANT -I$ROOT_DIR/sdk/include -I$ROOT_DIR/userspace/libc/include -ffile-prefix-map=$ROOT_DIR=/akaos"
OPENSSL_SIGNATURE="$OPENSSL_SHA256:$OPENSSL_PATCH_HASH:$(sha256sum "${BASH_SOURCE[0]}" | cut -d' ' -f1)"
OPENSSL_STAMP="$OPENSSL_BUILD/.akaos-openssl-$OPENSSL_SIGNATURE"
if [[ ! -f "$OPENSSL_STAMP" || ! -f "$SYSROOT/usr/local/lib/libcrypto.a" || ! -f "$SYSROOT/usr/local/lib/libssl.a" || ! -f "$SYSROOT/usr/local/include/openssl/ssl.h" ]]; then
    printf '[libssh] Configuring static OpenSSL %s for akaOS x86_64\n' "$OPENSSL_VERSION"
    rm -rf "$OPENSSL_BUILD"
    mkdir -p "$OPENSSL_BUILD"
    (
        cd "$OPENSSL_BUILD"
        env CC=clang AR=llvm-ar RANLIB=llvm-ranlib CFLAGS="$OPENSSL_CFLAGS" \
            "$OPENSSL_SOURCE/Configure" linux-x86_64 \
                no-asm no-shared no-tests no-docs no-module no-afalgeng \
                --prefix=/usr/local --libdir=lib --openssldir=/etc/ssl
    ) >"$OPENSSL_BUILD/configure.log" 2>&1 || {
        tail -n 100 "$OPENSSL_BUILD/configure.log" >&2; fail 'OpenSSL configuration failed';
    }
    make -C "$OPENSSL_BUILD" -j "$JOBS" build_libs >"$OPENSSL_BUILD/build.log" 2>&1 || {
        tail -n 100 "$OPENSSL_BUILD/build.log" >&2; fail 'OpenSSL static library build failed';
    }
    make -C "$OPENSSL_BUILD" install_dev DESTDIR="$SYSROOT" >"$OPENSSL_BUILD/install.log" 2>&1 || {
        tail -n 100 "$OPENSSL_BUILD/install.log" >&2; fail 'OpenSSL development-file installation failed';
    }
    touch "$OPENSSL_STAMP"
else
    printf '[libssh] Reusing static OpenSSL %s\n' "$OPENSSL_VERSION"
fi

for required_file in "$SYSROOT/usr/local/lib/libcrypto.a" "$SYSROOT/usr/local/lib/libssl.a" "$SYSROOT/usr/local/include/openssl/evp.h" "$SYSROOT/usr/local/lib/pkgconfig/openssl.pc"; do
    [[ -f "$required_file" ]] || fail "OpenSSL installation is missing $required_file"
done
crypto_syms="$(llvm-nm --defined-only "$SYSROOT/usr/local/lib/libcrypto.a")"
grep -Fq ' EVP_EncryptInit_ex' <<<"$crypto_syms" || fail 'target libcrypto.a lacks EVP_EncryptInit_ex'
grep -Fq ' RAND_bytes' <<<"$crypto_syms" || fail 'target libcrypto.a lacks RAND_bytes'
ssl_syms="$(llvm-nm --defined-only "$SYSROOT/usr/local/lib/libssl.a")"
grep -Fq ' SSL_new' <<<"$ssl_syms" || fail 'target libssl.a lacks SSL_new'
obj_fmt="$(llvm-objdump -f "$SYSROOT/usr/local/lib/libcrypto.a")"
if grep -Fq 'file format ' <<<"$obj_fmt" && grep 'file format ' <<<"$obj_fmt" | grep -vq 'elf64-x86-64'; then
    fail 'OpenSSL archive contains a non-x86_64 object'
fi
printf '[PASS] OpenSSL %s static target archives and headers\n' "$OPENSSL_VERSION"

LIBSSH_PRIV_INC="$HOME/.cache/akaos/libssh-$LIBSSH_VERSION/private-include"
LIBSSH_COMPAT_OBJ="$HOME/.cache/akaos/libssh-$LIBSSH_VERSION/ssh-compat.o"
mkdir -p "$LIBSSH_PRIV_INC"
cat >"$LIBSSH_PRIV_INC/termios.h" <<'EOF'
#ifndef AKAOS_SSH_TERMIOS_H
#define AKAOS_SSH_TERMIOS_H
#define termios __akaos_raw_termios
#define tcgetattr __akaos_raw_tcgetattr
#define tcsetattr __akaos_raw_tcsetattr
#define cfmakeraw __akaos_raw_cfmakeraw
#include_next <termios.h>
#undef termios
#undef tcgetattr
#undef tcsetattr
#undef cfmakeraw
#undef NCCS
#define NCCS 32
typedef unsigned int speed_t;
struct termios {
    tcflag_t c_iflag, c_oflag, c_cflag, c_lflag;
    cc_t c_line;
    cc_t c_cc[NCCS];
    speed_t c_ispeed, c_ospeed;
};
#define B0      0000000
#define B50     0000001
#define B75     0000002
#define B110    0000003
#define B134    0000004
#define B150    0000005
#define B200    0000006
#define B300    0000007
#define B600    0000010
#define B1200   0000011
#define B1800   0000012
#define B2400   0000013
#define B4800   0000014
#define B9600   0000015
#define B19200  0000016
#define B38400  0000017
#define B57600  0010001
#define B115200 0010002
#define B230400 0010003
#define IGNBRK  0000001
#define BRKINT  0000002
#define IGNPAR  0000004
#define PARMRK  0000010
#define INPCK   0000020
#define ISTRIP  0000040
#define INLCR   0000100
#define IGNCR   0000200
#define IUCLC   0001000
#define IXON    0002000
#define IXANY   0004000
#define IXOFF   0010000
#define IMAXBEL 0020000
#define IUTF8   0040000
#define OCRNL   0000010
#define ONOCR   0000020
#define ONLRET  0000040
#define CSIZE   0000060
#define CS7     0000040
#define CS8     0000060
#define CREAD   0000200
#define PARENB  0000400
#define PARODD  0001000
#define ECHOK   0000040
#define ECHONL  0000100
#define NOFLSH  0000200
#define TOSTOP  0000400
#define ECHOKE  0004000
#define IEXTEN  0100000
#define VSTART  8
#define VSTOP   9
#define VEOL    11
#define VREPRINT 12
#define VDISCARD 13
#define VWERASE 14
#define VLNEXT  15
#define VEOL2   16
int __akaos_ssh_tcgetattr(int fd, struct termios *t);
int __akaos_ssh_tcsetattr(int fd, int actions, const struct termios *t);
static inline int tcgetattr(int fd, struct termios *t) { return __akaos_ssh_tcgetattr(fd, t); }
static inline int tcsetattr(int fd, int a, const struct termios *t) { return __akaos_ssh_tcsetattr(fd, a, t); }
static inline speed_t cfgetispeed(const struct termios *t) { return t ? t->c_ispeed : B38400; }
static inline speed_t cfgetospeed(const struct termios *t) { return t ? t->c_ospeed : B38400; }
static inline void cfmakeraw(struct termios *t) {
    if (!t) return;
    t->c_iflag &= ~(IGNBRK | BRKINT | PARMRK | ISTRIP | INLCR | IGNCR | ICRNL | IXON);
    t->c_oflag &= ~OPOST;
    t->c_lflag &= ~(ECHO | ECHONL | ICANON | ISIG | IEXTEN);
    t->c_cflag &= ~(CSIZE | PARENB);
    t->c_cflag |= CS8;
    t->c_cc[VMIN] = 1;
    t->c_cc[VTIME] = 0;
}
#endif
EOF
cat >"$HOME/.cache/akaos/libssh-$LIBSSH_VERSION/ssh-compat.c" <<'EOF'
#include <errno.h>
struct ssh_termios {
    unsigned int c_iflag, c_oflag, c_cflag, c_lflag;
    unsigned char c_line;
    unsigned char c_cc[32];
    unsigned int c_ispeed, c_ospeed;
};
struct akaos_raw_termios {
    unsigned int c_iflag, c_oflag, c_cflag, c_lflag;
    unsigned char c_cc[8];
};
int __akaos_ssh_tcgetattr(int fd, struct ssh_termios *t) {
    extern int tcgetattr(int, void *);
    struct akaos_raw_termios raw;
    int rc = tcgetattr(fd, &raw);
    if (rc == 0 && t) {
        t->c_iflag = raw.c_iflag; t->c_oflag = raw.c_oflag;
        t->c_cflag = raw.c_cflag; t->c_lflag = raw.c_lflag;
        t->c_line = 0;
        for (int i = 0; i < 32; ++i) t->c_cc[i] = i < 8 ? raw.c_cc[i] : 0;
        t->c_ispeed = 0000017; t->c_ospeed = 0000017;
    }
    return rc;
}
int __akaos_ssh_tcsetattr(int fd, int actions, const struct ssh_termios *t) {
    extern int tcsetattr(int, int, const void *);
    if (!t) { errno = EINVAL; return -1; }
    struct akaos_raw_termios raw;
    raw.c_iflag = t->c_iflag; raw.c_oflag = t->c_oflag;
    raw.c_cflag = t->c_cflag; raw.c_lflag = t->c_lflag;
    for (int i = 0; i < 8; ++i) raw.c_cc[i] = t->c_cc[i];
    return tcsetattr(fd, actions, &raw);
}
EOF
clang --target=x86_64-unknown-none-elf -Os -g0 -fPIC -fstack-protector-strong -D_FORTIFY_SOURCE=2 \
    -ffreestanding -fno-builtin -nostdinc -idirafter "$LLVM_RESOURCE_DIR" \
    -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include" \
    -c "$HOME/.cache/akaos/libssh-$LIBSSH_VERSION/ssh-compat.c" -o "$LIBSSH_COMPAT_OBJ"

fetch_archive "$LIBSSH_ARCHIVE" "libssh-$LIBSSH_VERSION.tar.xz" "$LIBSSH_URL" "$LIBSSH_SHA256"
extract_archive "$LIBSSH_ARCHIVE" "$LIBSSH_SOURCE" CMakeLists.txt

EXT4_DEPS="$HOME/.cache/akaos/libssh-$LIBSSH_VERSION/ext4-deps"
rm -rf "$EXT4_DEPS"
mkdir -p "$EXT4_DEPS/sysroot/usr/local/include" "$EXT4_DEPS/sysroot/usr/local/lib" "$EXT4_DEPS/sysroot/usr/include" "$EXT4_DEPS/sysroot/usr/lib" "$EXT4_DEPS/akaos-inc"
cp -a "$SYSROOT/usr/local/include/openssl" "$EXT4_DEPS/sysroot/usr/local/include/"
cp -a "$SYSROOT/usr/local/lib/libcrypto.a" "$SYSROOT/usr/local/lib/libssl.a" "$EXT4_DEPS/sysroot/usr/local/lib/"
cp -a "$SYSROOT/usr/include/zlib.h" "$SYSROOT/usr/include/zconf.h" "$EXT4_DEPS/sysroot/usr/include/"
cp -a "$SYSROOT/usr/lib/libz.so"* "$EXT4_DEPS/sysroot/usr/lib/"
cp -a "$ROOT_DIR/sdk/include" "$EXT4_DEPS/akaos-inc/sdk"
cp -a "$ROOT_DIR/userspace/libc/include" "$EXT4_DEPS/akaos-inc/libc"
cp -a "$BUILD_DIR/libm.so.6" "$BUILD_DIR/libc.so.6" "$EXT4_DEPS/sysroot/usr/lib/"

export PKG_CONFIG_LIBDIR="$SYSROOT/usr/local/lib/pkgconfig:$SYSROOT/usr/lib/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$SYSROOT"
CMAKE_ARGS=(
    -G Ninja
    -DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSTEM_PROCESSOR=x86_64
    -DCMAKE_C_COMPILER=clang -DCMAKE_C_COMPILER_TARGET=x86_64-unknown-none-elf
    -DCMAKE_AR="$(command -v llvm-ar)" -DCMAKE_RANLIB="$(command -v llvm-ranlib)"
    -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_FLAGS_RELEASE='-Os -DNDEBUG'
    -DCMAKE_INSTALL_PREFIX=/usr/local -DCMAKE_INSTALL_LIBDIR=lib
    -DCMAKE_INSTALL_RPATH= -DCMAKE_SKIP_RPATH=ON
    -DCMAKE_PREFIX_PATH="$EXT4_DEPS/sysroot/usr/local;$EXT4_DEPS/sysroot/usr"
    -DCMAKE_FIND_ROOT_PATH="$EXT4_DEPS/sysroot"
    -DCMAKE_FIND_ROOT_PATH_MODE_PROGRAM=NEVER
    -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY
    -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY
    -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=ONLY
    -DOPENSSL_USE_STATIC_LIBS=ON
    "-DOPENSSL_ROOT_DIR=$EXT4_DEPS/sysroot/usr/local"
    "-DOPENSSL_INCLUDE_DIR=$EXT4_DEPS/sysroot/usr/local/include"
    "-DOPENSSL_CRYPTO_LIBRARY=$EXT4_DEPS/sysroot/usr/local/lib/libcrypto.a"
    "-DOPENSSL_SSL_LIBRARY=$EXT4_DEPS/sysroot/usr/local/lib/libssl.a"
    "-DZLIB_LIBRARY=$EXT4_DEPS/sysroot/usr/lib/libz.so.1.3.1" "-DZLIB_INCLUDE_DIR=$EXT4_DEPS/sysroot/usr/include"
    -DWITH_GSSAPI=OFF -DWITH_ZLIB=ON -DWITH_SFTP=ON -DWITH_SERVER=OFF
    -DWITH_GCRYPT=OFF -DWITH_MBEDTLS=OFF -DWITH_NACL=OFF -DWITH_PCAP=OFF
    -DWITH_EXAMPLES=OFF -DUNIT_TESTING=OFF -DCLIENT_TESTING=OFF -DSERVER_TESTING=OFF
    -DWITH_BENCHMARKS=OFF -DWITH_SYMBOL_VERSIONING=OFF -DWITH_EXEC=OFF
    -DWITH_DEBUG_CRYPTO=OFF -DWITH_DEBUG_PACKET=OFF -DWITH_DEBUG_CALLTRACE=OFF
    -DHAVE_OPENSSL_FIPS_MODE:INTERNAL=0
    -DHAVE_MEMSET_S:INTERNAL=0
    -DHAVE___STRTOULL:INTERNAL=0
    "-DCMAKE_C_FLAGS=-Os -g0 -ffunction-sections -fdata-sections -ffreestanding -fno-builtin -fno-strict-aliasing -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC -mno-red-zone -mcmodel=small -nostdinc -I$LIBSSH_PRIV_INC -I$EXT4_DEPS/akaos-inc/sdk -I$EXT4_DEPS/akaos-inc/libc -idirafter $LLVM_RESOURCE_DIR -D__AKAOS__ -D_GNU_SOURCE -D_REENTRANT -ffile-prefix-map=$ROOT_DIR=/akaos"
    "-DCMAKE_SHARED_LINKER_FLAGS=-nostdlib -fuse-ld=lld -Wl,--no-undefined -Wl,--gc-sections -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-z,max-page-size=0x1000 -Wl,-s -Wl,--strip-all $LIBSSH_COMPAT_OBJ"
    "-DCMAKE_C_STANDARD_LIBRARIES=$EXT4_DEPS/sysroot/usr/lib/libm.so.6 $EXT4_DEPS/sysroot/usr/lib/libc.so.6"
)
rm -rf "$LIBSSH_BUILD" && mkdir -p "$LIBSSH_BUILD"
cmake -S "$LIBSSH_SOURCE" -B "$LIBSSH_BUILD" "${CMAKE_ARGS[@]}" >"$LIBSSH_BUILD/configure.log" 2>&1 || {
    tail -n 100 "$LIBSSH_BUILD/configure.log" >&2; fail 'libssh CMake configuration failed';
}
cmake --build "$LIBSSH_BUILD" --target ssh --parallel "$JOBS" >"$LIBSSH_BUILD/build.log" 2>&1 || {
    tail -n 120 "$LIBSSH_BUILD/build.log" >&2; fail 'libssh compilation failed';
}
DESTDIR="$SYSROOT" cmake --install "$LIBSSH_BUILD" >"$LIBSSH_BUILD/install.log" 2>&1 || {
    tail -n 100 "$LIBSSH_BUILD/install.log" >&2; fail 'libssh installation failed';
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
            *'[libc.so.6]'|*'[libm.so.6]'|*'[libz.so.1]') ;;
            *) fail "$library has an unexpected dependency: $needed" ;;
        esac
    done < <(grep 'Shared library:' <<<"$dynamic" || true)
    local syms
    syms="$(llvm-nm -D --defined-only "$library")"
    grep -Eq "[[:space:]]$symbol(@@|$)" <<<"$syms" || fail "$library does not export $symbol"
    printf '[PASS] %s: ELF64 x86_64, SONAME, full RELRO/NOW, NX stack, stripped, stack protector\n' "$soname"
}
verify_library "$SYSROOT/usr/local/lib/libssh.so.4.10.3" libssh.so.4 sftp_init

SMOKE="$LIBSSH_BUILD/smoke.c"
printf '%s\n' '#include <libssh/libssh.h>' '#include <libssh/sftp.h>' \
    'void *akaos_ssh_session(void) { ssh_session s = ssh_new(); sftp_session f = sftp_new(s); sftp_free(f); ssh_free(s); return 0; }' >"$SMOKE"
clang --target=x86_64-unknown-none-elf -std=c99 -Os -ffreestanding -fno-builtin \
    -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC -mno-red-zone \
    -nostdinc -idirafter "$LLVM_RESOURCE_DIR" -D__AKAOS__ -D_GNU_SOURCE \
    -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include" \
    -I"$SYSROOT/usr/local/include" -fPIC -shared -nostdlib -fuse-ld=lld \
    -Wl,--no-undefined -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-s \
    "$SMOKE" -L"$SYSROOT/usr/local/lib" -Wl,-l:libssh.so.4 \
    -L"$SYSROOT/usr/lib" -Wl,-l:libz.so.1 \
    "$BUILD_DIR/libm.so.6" "$BUILD_DIR/libc.so.6" -o "$LIBSSH_BUILD/smoke.so"

for required_file in "$SYSROOT/usr/local/include/libssh/libssh.h" "$SYSROOT/usr/local/include/libssh/sftp.h" "$SYSROOT/usr/local/lib/pkgconfig/libssh.pc"; do
    [[ -f "$required_file" ]] || fail "missing installed development file: $required_file"
done
[[ "$(pkg-config --modversion libssh)" == "$LIBSSH_VERSION" ]] || fail 'libssh pkg-config version verification failed'
LIBSSH_STATIC_LIBS="$(pkg-config --libs --static libssh)"
if [[ "$LIBSSH_STATIC_LIBS" == *'-lstdc++'* || "$LIBSSH_STATIC_LIBS" == *'-ldl'* || "$LIBSSH_STATIC_LIBS" == *'-lrt'* || "$LIBSSH_STATIC_LIBS" == *'/usr/lib/'* ]]; then
    fail "libssh pkg-config metadata is not self-contained: $LIBSSH_STATIC_LIBS"
fi
printf '[DONE] Upstream libssh %s x86_64 with static OpenSSL %s: %s\n' \
    "$LIBSSH_VERSION" "$OPENSSL_VERSION" "$SYSROOT/usr/local/lib/libssh.so.4.10.3"

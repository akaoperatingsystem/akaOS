#!/usr/bin/env bash
# Cross-build upstream librsvg-2.0 for the akaOS x86_64 userspace in Ubuntu WSL.
set -Eeuo pipefail
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH
unset PKG_CONFIG_PATH PKG_CONFIG_LIBDIR PKG_CONFIG_SYSROOT_DIR
unset CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS LIBS AR RANLIB LD STRIP
export LC_ALL=C TZ=UTC PYTHONDONTWRITEBYTECODE=1 SOURCE_DATE_EPOCH=1792683981 ZERO_AR_DATE=1
export PATH="$HOME/.cargo/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

if [[ "$(uname -s)" != Linux ]]; then
    printf '[librsvg] run this script on Linux (or Ubuntu WSL)\n' >&2
    exit 2
fi

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/tools/host-common.sh"
BUILD_DIR="$ROOT_DIR/build"
GRAPHICS_SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
CXX_RUNTIME="$BUILD_DIR/cxx-runtime/llvm-21.1.8/x86_64"
CACHE_ROOT="${AKAOS_DESKTOP_SUPPORT_CACHE:-$HOME/.cache/akaos/desktop-support}"
VERSION=2.60.0
SHA256=0b6ffccdf6e70afc9876882f5d2ce9ffcf2c713cbaaf1ad90170daa752e1eec3
URL=https://download.gnome.org/sources/librsvg/2.60/librsvg-2.60.0.tar.xz
ARCHIVE="$CACHE_ROOT/downloads/librsvg-$VERSION.tar.xz"
SOURCE_ROOT="$CACHE_ROOT/source"
SOURCE_DIR="$SOURCE_ROOT/librsvg-$VERSION"
WORKROOT="${AKAOS_LIBRSVG_WORKROOT:-$CACHE_ROOT/librsvg-$VERSION/x86_64-akaos}"
TARGET_BUILD="$WORKROOT/build"
STAGE="$WORKROOT/stage"
LOG_DIR="$WORKROOT/logs"
CROSS_FILE="$WORKROOT/meson-akaos-x86_64.ini"
PRIVATE_LIB_DIR="$WORKROOT/target-libs"
PATCH_FILE="$ROOT_DIR/tools/librsvg-akaos.patch"
CC_WRAPPER="$ROOT_DIR/tools/akaos-cc-x86_64.sh"
LLVM_RESOURCE_DIR="$(akaos_clang_resource_include || printf '%s' /usr/lib/llvm-21/lib/clang/21/include)"
RUST_TARGET="x86_64-unknown-linux-musl"
JOBS="${AKAOS_LIBRSVG_BUILD_JOBS:-2}"

fail() { printf '[librsvg] %s\n' "$*" >&2; exit 1; }
fail_log() {
    local log="$1" label="$2"
    printf '[librsvg] %s failed; see %s\n' "$label" "$log" >&2
    tail -n 160 "$log" >&2 || true
    exit 1
}

[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || fail 'AKAOS_LIBRSVG_BUILD_JOBS must be a positive integer'
for tool in curl sha256sum tar patch meson ninja python3 clang ld.lld llvm-ar llvm-ranlib \
    llvm-nm llvm-readelf llvm-strip pkg-config install cargo rustc rustup; do
    command -v "$tool" >/dev/null 2>&1 || fail "missing build tool: $tool"
done
for prerequisite in "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6" \
    "$CXX_RUNTIME/libakaos-compiler-builtins.a" "$CC_WRAPPER" "$PATCH_FILE" \
    "$LLVM_RESOURCE_DIR/stddef.h" \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/cairo.pc" \
    "$GRAPHICS_SYSROOT/usr/lib/pkgconfig/glib-2.0.pc" \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/gdk-pixbuf-2.0.pc" \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/pangocairo.pc" \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/libxml-2.0.pc"; do
    [[ -f "$prerequisite" ]] || fail "missing akaOS prerequisite: $prerequisite"
done

if ! rustup target list --installed | grep -Fxq "$RUST_TARGET"; then
    rustup target add "$RUST_TARGET" >/dev/null
fi

mkdir -p "$CACHE_ROOT/downloads" "$SOURCE_ROOT" "$TARGET_BUILD" "$STAGE" "$LOG_DIR" "$PRIVATE_LIB_DIR"
if [[ ! -s "$ARCHIVE" ]]; then
    curl -fL --retry 3 --connect-timeout 30 --max-time 900 "$URL" -o "$ARCHIVE.part" || \
        fail "download failed: $URL"
    mv "$ARCHIVE.part" "$ARCHIVE"
fi
printf '%s  %s\n' "$SHA256" "$ARCHIVE" | sha256sum -c - >/dev/null || fail 'archive checksum mismatch'

PATCH_SHA256="$(sha256sum "$PATCH_FILE" | cut -d' ' -f1)"
SOURCE_STAMP="$SOURCE_ROOT/.librsvg-$SHA256-$PATCH_SHA256"
if [[ ! -f "$SOURCE_DIR/meson.build" || ! -f "$SOURCE_STAMP" ]]; then
    rm -rf "$SOURCE_DIR"
    mkdir -p "$SOURCE_DIR"
    tar -xf "$ARCHIVE" -C "$SOURCE_DIR" --strip-components=1
    (cd "$SOURCE_DIR" && patch --no-backup-if-mismatch --fuzz=0 -p1 < "$PATCH_FILE")
    touch "$SOURCE_STAMP"
fi

ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/libc.so"
ln -sfn "$BUILD_DIR/libm.so.6" "$PRIVATE_LIB_DIR/libm.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/libpthread.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/libdl.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/librt.so"

# Compile a small target-only runtime shim for Rust std's Linux syscall(2)
# futex/getrandom calls, backed directly by akaOS futex and getrandom APIs.
COMPAT_SRC="$WORKROOT/akaos-rust-compat.c"
COMPAT_OBJ="$WORKROOT/akaos-rust-compat.o"
cat >"$COMPAT_SRC" <<'EOF'
#include <akaos/futex.h>
#include <errno.h>
#include <pthread.h>
#include <signal.h>
#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include <sys/random.h>
#include <time.h>
#include <unistd.h>

#define AKAOS_LINUX_SYS_gettid 186L
#define AKAOS_LINUX_SYS_futex 202L
#define AKAOS_LINUX_SYS_getrandom 318L
#define LINUX_FUTEX_WAIT 0
#define LINUX_FUTEX_WAKE 1
#define LINUX_FUTEX_PRIVATE_FLAG 128
#define LINUX_FUTEX_WAIT_BITSET 9
#define LINUX_FUTEX_WAKE_BITSET 10
#define LINUX_FUTEX_CLOCK_REALTIME 256

long syscall(long number, ...) {
    va_list ap;
    va_start(ap, number);
    if (number == AKAOS_LINUX_SYS_futex) {
        volatile uint32_t *uaddr = va_arg(ap, volatile uint32_t *);
        int op = va_arg(ap, int);
        uint32_t val = va_arg(ap, uint32_t);
        const struct timespec *timeout = va_arg(ap, const struct timespec *);
        va_end(ap);
        int cmd = op & ~(LINUX_FUTEX_PRIVATE_FLAG | LINUX_FUTEX_CLOCK_REALTIME);
        uint32_t private_bit = (op & LINUX_FUTEX_PRIVATE_FLAG) ? AKAOS_FUTEX_PRIVATE_FLAG : 0U;
        if (cmd == LINUX_FUTEX_WAIT || cmd == LINUX_FUTEX_WAIT_BITSET) {
            long rc = timeout
                ? akaos_futex_timed(uaddr, AKAOS_FUTEX_WAIT | private_bit, val, timeout)
                : akaos_futex(uaddr, AKAOS_FUTEX_WAIT | private_bit, val);
            if (rc < 0) {
                errno = (int)-rc;
                return -1L;
            }
            return 0L;
        }
        if (cmd == LINUX_FUTEX_WAKE || cmd == LINUX_FUTEX_WAKE_BITSET) {
            long rc = akaos_futex(uaddr, AKAOS_FUTEX_WAKE | private_bit, val);
            if (rc < 0) {
                errno = (int)-rc;
                return -1L;
            }
            return rc;
        }
        errno = ENOSYS;
        return -1L;
    }
    if (number == AKAOS_LINUX_SYS_getrandom) {
        void *buf = va_arg(ap, void *);
        size_t len = va_arg(ap, size_t);
        unsigned int flags = va_arg(ap, unsigned int);
        va_end(ap);
        return (long)getrandom(buf, len, flags);
    }
    if (number == AKAOS_LINUX_SYS_gettid) {
        va_end(ap);
        return (long)getpid();
    }
    va_end(ap);
    errno = ENOSYS;
    return -1L;
}

int __xpg_strerror_r(int errnum, char *buf, size_t buflen) {
    return strerror_r(errnum, buf, buflen);
}

unsigned long getauxval(unsigned long type) {
    (void)type;
    errno = ENOENT;
    return 0UL;
}

int pthread_attr_getguardsize(const pthread_attr_t *attr, size_t *guardsize) {
    (void)attr;
    if (guardsize) *guardsize = 4096U;
    return 0;
}

int pthread_setname_np(pthread_t thread, const char *name) {
    (void)thread;
    (void)name;
    return 0;
}

int sched_getaffinity(pid_t pid, size_t cpusetsize, void *mask) {
    (void)pid;
    if (!mask || cpusetsize == 0U) {
        errno = EINVAL;
        return -1;
    }
    memset(mask, 0, cpusetsize);
    ((unsigned char *)mask)[0] = 1U;
    return 0;
}

int sigaltstack(const void *ss, void *old_ss) {
    (void)ss;
    (void)old_ss;
    return 0;
}

__attribute__((weak))
int akaos_rsvg_stack_guard_probe(const char *s) {
    char buf[32];
    size_t i = 0;
    while (s && s[i] && i + 1 < sizeof(buf)) {
        buf[i] = s[i];
        ++i;
    }
    buf[i] = '\0';
    return (int)buf[0];
}
EOF

"$CC_WRAPPER" -O2 -g0 -fPIC -fno-omit-frame-pointer -D_GNU_SOURCE \
    -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include" \
    -c "$COMPAT_SRC" -o "$COMPAT_OBJ"

RSVG_CC="$WORKROOT/rsvg-cc.sh"
cat >"$RSVG_CC" <<EOF
#!/usr/bin/env bash
set -euo pipefail
if [[ \$# -eq 1 && ( "\$1" == "--version" || "\$1" == "-dumpversion" || "\$1" == "-dumpmachine" || "\$1" == "-v" ) ]]; then
    exec "$CC_WRAPPER" "\$1"
fi
compile_only=0
shared_link=0
relocatable_link=0
has_entry=0
has_input=0
args=()
while ((\$#)); do
    arg="\$1"; shift
    case "\$arg" in
        -c|-E|-S|-M|-MM) compile_only=1; args+=("\$arg") ;;
        -shared) shared_link=1; args+=("\$arg") ;;
        -r) relocatable_link=1; args+=("\$arg") ;;
        -Wl,-e,*|-e) has_entry=1; args+=("\$arg") ;;
        -Wl,-rpath,*) ;;
        -rpath) shift ;;
        *.c|*.cc|*.cpp|*.o|*.a) has_input=1; args+=("\$arg") ;;
        *) args+=("\$arg") ;;
    esac
done
if (( has_input && ! compile_only && ! shared_link && ! relocatable_link && ! has_entry )); then
    args+=(-Wl,-e,main)
fi
exec "$CC_WRAPPER" "\${args[@]}"
EOF
chmod +x "$RSVG_CC"

cat >"$CROSS_FILE" <<EOF
[binaries]
c = ['$RSVG_CC']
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

export PKG_CONFIG_LIBDIR="$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig:$GRAPHICS_SYSROOT/usr/local/share/pkgconfig:$GRAPHICS_SYSROOT/usr/lib/pkgconfig:$GRAPHICS_SYSROOT/usr/share/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$GRAPHICS_SYSROOT"
export PKG_CONFIG_ALLOW_CROSS=1
export CC_x86_64_unknown_linux_musl="$CC_WRAPPER"
export AR_x86_64_unknown_linux_musl=llvm-ar
export CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_RUSTFLAGS="-C target-feature=-crt-static -C panic=abort -C relocation-model=pic -C code-model=small"

export CFLAGS="-O2 -g0 -ffunction-sections -fdata-sections -fno-strict-aliasing -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC -mno-red-zone -mcmodel=small -ffreestanding -fno-builtin -nostdinc -idirafter $LLVM_RESOURCE_DIR -D__AKAOS__ -D__linux__ -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE -I$ROOT_DIR/sdk/include -I$ROOT_DIR/userspace/libc/include -I$GRAPHICS_SYSROOT/usr/local/include -I$GRAPHICS_SYSROOT/usr/include -ffile-prefix-map=$ROOT_DIR=/akaos -ffile-prefix-map=$WORKROOT=/akaos-rsvg-build"
export LDFLAGS="-nostdlib -fuse-ld=lld -Wl,--no-undefined -Wl,--undefined-version -Wl,--gc-sections -Wl,--as-needed -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-z,max-page-size=0x1000 -Wl,-s -Wl,--strip-all $COMPAT_OBJ -L$PRIVATE_LIB_DIR -L$GRAPHICS_SYSROOT/usr/local/lib -L$GRAPHICS_SYSROOT/usr/lib -L$BUILD_DIR -Wl,--no-as-needed $BUILD_DIR/libunwind.so.1 $BUILD_DIR/libm.so.6 $BUILD_DIR/libc.so.6 $CXX_RUNTIME/libakaos-compiler-builtins.a -Wl,--as-needed"

MESON_ARGS=(
    --cross-file "$CROSS_FILE"
    --prefix=/usr/local --libdir=lib --includedir=include
    --default-library=shared --buildtype=release --optimization=2 --wrap-mode=nofallback
    -Dtriplet="$RUST_TARGET"
    -Drsvg-convert=false -Dpixbuf=enabled -Dpixbuf-loader=disabled
    -Ddocs=disabled -Dintrospection=disabled -Dvala=disabled
    -Dtests=false -Davif=disabled
)
SCRIPT_SHA256="$(sha256sum "${BASH_SOURCE[0]}" | cut -d' ' -f1)"
WRAPPER_SHA256="$(sha256sum "$CC_WRAPPER" | cut -d' ' -f1)"
BUILD_SIGNATURE="$(printf '%s\n' "$SHA256" "$PATCH_SHA256" "$SCRIPT_SHA256" "$WRAPPER_SHA256" | sha256sum | cut -d' ' -f1)"
BUILD_STAMP="$TARGET_BUILD/.akaos-$BUILD_SIGNATURE"
if [[ ! -f "$TARGET_BUILD/build.ninja" || ! -f "$BUILD_STAMP" ]]; then
    echo "[librsvg] configuring librsvg $VERSION for akaOS x86_64"
    rm -rf "$WORKROOT/cargo-target.bak"
    if [[ -d "$TARGET_BUILD/target" ]]; then
        mv "$TARGET_BUILD/target" "$WORKROOT/cargo-target.bak"
    fi
    rm -rf "$TARGET_BUILD"
    mkdir -p "$TARGET_BUILD"
    if [[ -d "$WORKROOT/cargo-target.bak" ]]; then
        mv "$WORKROOT/cargo-target.bak" "$TARGET_BUILD/target"
    fi
    meson setup "${MESON_ARGS[@]}" "$TARGET_BUILD" "$SOURCE_DIR" >"$LOG_DIR/configure.log" 2>&1 || fail_log "$LOG_DIR/configure.log" 'Meson configuration'
    touch "$BUILD_STAMP"
fi

echo "[librsvg] building librsvg $VERSION with $JOBS jobs"
meson compile -C "$TARGET_BUILD" --jobs "$JOBS" >"$LOG_DIR/build.log" 2>&1 || fail_log "$LOG_DIR/build.log" 'librsvg compilation'
DESTDIR="$STAGE" meson install --no-rebuild -C "$TARGET_BUILD" >"$LOG_DIR/install.log" 2>&1 || fail_log "$LOG_DIR/install.log" 'librsvg staging'

mkdir -p "$GRAPHICS_SYSROOT/usr/local"
for subtree in include lib; do
    if [[ -d "$STAGE/usr/local/$subtree" ]]; then
        mkdir -p "$GRAPHICS_SYSROOT/usr/local/$subtree"
        cp -a "$STAGE/usr/local/$subtree/." "$GRAPHICS_SYSROOT/usr/local/$subtree/"
    fi
done

LIBRARY="$GRAPHICS_SYSROOT/usr/local/lib/librsvg-2.so.2"
[[ -s "$LIBRARY" ]] || fail "missing installed librsvg library: $LIBRARY"
REAL_LIBRARY="$(readlink -f "$LIBRARY")"
header="$(llvm-readelf -hW "$REAL_LIBRARY")"
programs="$(llvm-readelf -lW "$REAL_LIBRARY")"
dynamic="$(llvm-readelf -dW "$REAL_LIBRARY")"
sections="$(llvm-readelf -SW "$REAL_LIBRARY")"
grep -Eq 'Class:[[:space:]]+ELF64' <<<"$header" || fail "$REAL_LIBRARY is not ELF64"
grep -Eq 'Type:[[:space:]]+DYN' <<<"$header" || fail "$REAL_LIBRARY is not a shared object"
grep -Eq 'Machine:[[:space:]]+Advanced Micro Devices X86-64' <<<"$header" || fail "$REAL_LIBRARY has the wrong architecture"
grep -Fq 'Library soname: [librsvg-2.so.2]' <<<"$dynamic" || fail "$REAL_LIBRARY has an invalid SONAME"
grep -q 'GNU_RELRO' <<<"$programs" || fail "$REAL_LIBRARY lacks GNU_RELRO"
grep -Eq '\(BIND_NOW\)|\(FLAGS_1\).*[[:space:]]NOW([[:space:]]|$)' <<<"$dynamic" || fail "$REAL_LIBRARY lacks BIND_NOW"
grep -Eq 'GNU_STACK.*[[:space:]]RW[[:space:]]+0x' <<<"$programs" || fail "$REAL_LIBRARY has an executable stack"
! grep -Eq '[[:space:]]\.symtab[[:space:]]' <<<"$sections" || fail "$REAL_LIBRARY is not stripped"
! grep -Eq '\((RPATH|RUNPATH|TEXTREL)\)|Requesting program interpreter' <<<"$dynamic$programs" || fail "$REAL_LIBRARY contains rpath, textrel, or interpreter"
llvm-nm -D --defined-only "$REAL_LIBRARY" | grep -E '[[:space:]]rsvg_handle_new_from_data$' >/dev/null || fail 'librsvg does not export rsvg_handle_new_from_data'
llvm-nm -D --defined-only "$REAL_LIBRARY" | grep -E '[[:space:]]rsvg_handle_render_document$' >/dev/null || fail 'librsvg does not export rsvg_handle_render_document'
pkg-config --exists librsvg-2.0 || fail 'pkg-config cannot find librsvg-2.0'
[[ "$(pkg-config --modversion librsvg-2.0)" == "$VERSION" ]] || fail 'librsvg pkg-config version mismatch'

printf '[PASS] librsvg-2.so.2 (%s): ELF64 x86_64, full RELRO/NOW, NX stack, stripped\n' "$VERSION"
printf '[DONE] Upstream librsvg %s x86_64 installed in %s/usr/local\n' "$VERSION" "$GRAPHICS_SYSROOT"

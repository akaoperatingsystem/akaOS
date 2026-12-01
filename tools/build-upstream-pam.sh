#!/usr/bin/env bash
# Cross-build Linux-PAM and a target-only libxcrypt for akaOS x86_64.
set -Eeuo pipefail

unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH
unset PKG_CONFIG_PATH PKG_CONFIG_LIBDIR PKG_CONFIG_SYSROOT_DIR
unset CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS LIBS AR RANLIB LD STRIP
export LC_ALL=C TZ=UTC PYTHONDONTWRITEBYTECODE=1
export SOURCE_DATE_EPOCH=1792683981 ZERO_AR_DATE=1
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
GRAPHICS_SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
PAM_VERSION="1.7.1"
PAM_SHA256="21dbcec6e01dd578f14789eac9024a18941e6f2702a05cf91b28c232eeb26ab0"
PAM_URL="https://github.com/linux-pam/linux-pam/releases/download/v$PAM_VERSION/Linux-PAM-$PAM_VERSION.tar.xz"
CRYPT_VERSION="4.4.38"
CRYPT_SHA256="80304b9c306ea799327f01d9a7549bdb28317789182631f1b54f4511b4206dd6"
CRYPT_URL="https://github.com/besser82/libxcrypt/releases/download/v$CRYPT_VERSION/libxcrypt-$CRYPT_VERSION.tar.xz"
CACHE_ROOT="${AKAOS_PAM_CACHE_ROOT:-$HOME/.cache/akaos/desktop-support}"
WORKROOT="${AKAOS_PAM_WORKROOT:-$CACHE_ROOT/pam-$PAM_VERSION/x86_64-akaos}"
PAM_ARCHIVE="${AKAOS_PAM_ARCHIVE:-$CACHE_ROOT/downloads/Linux-PAM-$PAM_VERSION.tar.xz}"
CRYPT_ARCHIVE="${AKAOS_LIBXCRYPT_ARCHIVE:-$CACHE_ROOT/downloads/libxcrypt-$CRYPT_VERSION.tar.xz}"
PAM_SOURCE_ROOT="$WORKROOT/source"
PAM_SOURCE_DIR="$PAM_SOURCE_ROOT/Linux-PAM-$PAM_VERSION"
CRYPT_SOURCE_ROOT="$WORKROOT/libxcrypt-source"
CRYPT_SOURCE_DIR="$CRYPT_SOURCE_ROOT/libxcrypt-$CRYPT_VERSION"
PAM_BUILD="$WORKROOT/build"
CRYPT_BUILD="$WORKROOT/libxcrypt-build"
STAGE="$WORKROOT/stage"
CRYPT_STAGE="$WORKROOT/libxcrypt-stage"
LOG_DIR="$WORKROOT/logs"
CC_WRAPPER="$ROOT_DIR/tools/akaos-cc-x86_64.sh"
CROSS_FILE="$WORKROOT/meson-akaos-x86_64.ini"
PATCH_FILE="$ROOT_DIR/tools/pam-akaos.patch"
PRIVATE_LIB_DIR="$WORKROOT/target-libs"
LLVM_RESOURCE_DIR="${AKAOS_LLVM_RESOURCE_DIR:-/usr/lib/llvm-21/lib/clang/21/include}"
JOBS="${AKAOS_PAM_BUILD_JOBS:-2}"

fail() { printf '[pam] %s\n' "$*" >&2; exit 1; }
fail_log() {
    local log="$1"
    printf '[pam] build failed; see %s\n' "$log" >&2
    tail -n 100 "$log" >&2
    exit 1
}
fetch_archive() {
    local url="$1" expected="$2" destination="$3" temporary="$3.part"
    if [[ -s "$destination" ]] && printf '%s  %s\n' "$expected" "$destination" | sha256sum -c - >/dev/null 2>&1; then
        return
    fi
    if [[ ! -s "$temporary" && -s "$destination" ]]; then
        cp "$destination" "$temporary"
    fi
    local resume=()
    [[ ! -s "$temporary" ]] || resume=(-C -)
    curl -fL --retry 3 --connect-timeout 30 --max-time 600 "${resume[@]}" "$url" -o "$temporary" ||
        fail "download failed: $url"
    printf '%s  %s\n' "$expected" "$temporary" | sha256sum -c - || fail "checksum mismatch: $url"
    mv "$temporary" "$destination"
}

[[ "$(uname -s)" == Linux ]] || fail 'run this cross-build in Ubuntu WSL'
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || fail 'AKAOS_PAM_BUILD_JOBS must be a positive integer'
for tool in curl sha256sum tar patch make clang llvm-ar llvm-strip llvm-nm llvm-readelf \
    meson ninja pkg-config python3 install; do
    command -v "$tool" >/dev/null 2>&1 || fail "missing build tool: $tool"
done
for prerequisite in "$CC_WRAPPER" "$PATCH_FILE" "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6" \
    "$LLVM_RESOURCE_DIR/stddef.h"; do
    [[ -f "$prerequisite" ]] || fail "missing akaOS prerequisite: $prerequisite"
done
PRIVATE_INCLUDE="$WORKROOT/private-include"
mkdir -p "$PAM_SOURCE_ROOT" "$CRYPT_SOURCE_ROOT" "$PAM_BUILD" "$STAGE" "$CRYPT_STAGE" \
    "$LOG_DIR" "$PRIVATE_LIB_DIR" "$PRIVATE_INCLUDE/linux" "$PRIVATE_INCLUDE/sys" "$(dirname "$PAM_ARCHIVE")" "$(dirname "$CRYPT_ARCHIVE")"
cat >"$PRIVATE_INCLUDE/sys/syscall.h" <<'EOF'
#ifndef AKAOS_PAM_SYS_SYSCALL_H
#define AKAOS_PAM_SYS_SYSCALL_H
#endif
EOF
cat >"$PRIVATE_INCLUDE/sys/fsuid.h" <<'EOF'
#ifndef AKAOS_PAM_SYS_FSUID_H
#define AKAOS_PAM_SYS_FSUID_H
#include <sys/types.h>
int setfsuid(uid_t fsuid);
int setfsgid(gid_t fsgid);
#endif
EOF
cat >"$PRIVATE_INCLUDE/utmp.h" <<'EOF'
#ifndef AKAOS_PAM_UTMP_H
#define AKAOS_PAM_UTMP_H
#define UTMP_FILE "/var/run/utmp"
#endif
EOF
cat >"$WORKROOT/pam-compat.c" <<'EOF'
#include <unistd.h>
int setfsuid(uid_t fsuid) { (void)fsuid; return (int)geteuid(); }
int setfsgid(gid_t fsgid) { (void)fsgid; return (int)getegid(); }
EOF
clang --target=x86_64-unknown-none-elf -Os -g0 -fPIC -fstack-protector-strong -D_FORTIFY_SOURCE=2 \
    -ffreestanding -fno-builtin -nostdinc -idirafter "$LLVM_RESOURCE_DIR" \
    -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include" \
    -c "$WORKROOT/pam-compat.c" -o "$WORKROOT/pam-compat.o"
cat >"$PRIVATE_INCLUDE/linux/mman.h" <<'EOF'
#ifndef AKAOS_PAM_LINUX_MMAN_H
#define AKAOS_PAM_LINUX_MMAN_H
#include <sys/mman.h>
#endif
EOF

COMMON_CFLAGS=(
    -O2 -g0 -ffunction-sections -fdata-sections -fno-strict-aliasing
    -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC -mno-red-zone -mcmodel=small
    -ffreestanding -fno-builtin -nostdinc -idirafter "$LLVM_RESOURCE_DIR"
    -D__AKAOS__ -D__linux__ -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE
    -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include" -idirafter "$PRIVATE_INCLUDE"
    -ffile-prefix-map="$ROOT_DIR"=/akaos -ffile-prefix-map="$WORKROOT"=/akaos-pam-build
)
COMMON_LDFLAGS=(
    -nostdlib -fuse-ld=lld -Wl,--no-undefined -Wl,--as-needed
    -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-z,max-page-size=0x1000
    -Wl,-s -Wl,--strip-all
)
export PKG_CONFIG_LIBDIR="$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig:$GRAPHICS_SYSROOT/usr/local/share/pkgconfig:$GRAPHICS_SYSROOT/usr/lib/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$GRAPHICS_SYSROOT"

ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/libc.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/libdl.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/libpthread.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/librt.so"
ln -sfn "$BUILD_DIR/libm.so.6" "$PRIVATE_LIB_DIR/libm.so"

CRYPT_LIBRARY="$GRAPHICS_SYSROOT/usr/local/lib/libcrypt.so.1.1.0"
if [[ ! -s "$CRYPT_LIBRARY" || ! -s "$GRAPHICS_SYSROOT/usr/local/include/crypt.h" ||
      ! -s "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/libcrypt.pc" ]]; then
    echo "[pam] building target-only libxcrypt $CRYPT_VERSION"
    fetch_archive "$CRYPT_URL" "$CRYPT_SHA256" "$CRYPT_ARCHIVE"
    CRYPT_STAMP="$CRYPT_SOURCE_ROOT/.akaos-$CRYPT_SHA256"
    if [[ ! -f "$CRYPT_SOURCE_DIR/configure" || ! -f "$CRYPT_STAMP" ]]; then
        rm -rf "$CRYPT_SOURCE_DIR"
        mkdir -p "$CRYPT_SOURCE_DIR"
        tar -xf "$CRYPT_ARCHIVE" -C "$CRYPT_SOURCE_DIR" --strip-components=1
        touch "$CRYPT_STAMP"
    fi
    CRYPT_BUILD_STAMP="$CRYPT_BUILD/.akaos-$CRYPT_SHA256-$(sha256sum "$CC_WRAPPER" "${BASH_SOURCE[0]}" | sha256sum | cut -d' ' -f1)"
    if [[ ! -f "$CRYPT_BUILD/Makefile" || ! -f "$CRYPT_BUILD_STAMP" ]]; then
        rm -rf "$CRYPT_BUILD"
        mkdir -p "$CRYPT_BUILD"
        (
            cd "$CRYPT_BUILD"
            env CC="$CC_WRAPPER" CFLAGS="${COMMON_CFLAGS[*]}" \
                LDFLAGS="${COMMON_LDFLAGS[*]} -L$PRIVATE_LIB_DIR -L$BUILD_DIR -Wl,--no-as-needed $BUILD_DIR/libm.so.6 $BUILD_DIR/libc.so.6 -Wl,--as-needed" \
                LIBS="" "$CRYPT_SOURCE_DIR/configure" \
                    --build=x86_64-pc-linux-gnu --host=x86_64-akaos-linux-gnu \
                    --prefix=/usr/local --libdir=/usr/local/lib \
                    --enable-shared --disable-static --disable-symvers --disable-werror \
                    --enable-hashes=all --with-pkgconfigdir=/usr/local/lib/pkgconfig
        ) >"$LOG_DIR/libxcrypt-configure.log" 2>&1 || fail_log "$LOG_DIR/libxcrypt-configure.log"
        touch "$CRYPT_BUILD_STAMP"
    fi
    make -C "$CRYPT_BUILD" -j"$JOBS" >"$LOG_DIR/libxcrypt-build.log" 2>&1 || fail_log "$LOG_DIR/libxcrypt-build.log"
    DESTDIR="$CRYPT_STAGE" make -C "$CRYPT_BUILD" install >"$LOG_DIR/libxcrypt-install.log" 2>&1 || fail_log "$LOG_DIR/libxcrypt-install.log"
    mkdir -p "$GRAPHICS_SYSROOT/usr/local/include" "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig"
    cp -a "$CRYPT_STAGE/usr/local/include/." "$GRAPHICS_SYSROOT/usr/local/include/"
    cp -a "$CRYPT_STAGE/usr/local/lib/." "$GRAPHICS_SYSROOT/usr/local/lib/"
else
    echo '[pam] reusing complete target libxcrypt installation'
fi
[[ -s "$CRYPT_LIBRARY" ]] || fail 'libxcrypt did not install libcrypt.so.1.1.0'
ln -sfn libcrypt.so.1.1.0 "$GRAPHICS_SYSROOT/usr/local/lib/libcrypt.so.1"
ln -sfn libcrypt.so.1 "$GRAPHICS_SYSROOT/usr/local/lib/libcrypt.so"
ln -sfn "$GRAPHICS_SYSROOT/usr/local/lib/libcrypt.so.1" "$PRIVATE_LIB_DIR/libcrypt.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/libdl.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/libpthread.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/librt.so"
ln -sfn "$BUILD_DIR/libm.so.6" "$PRIVATE_LIB_DIR/libm.so"

fetch_archive "$PAM_URL" "$PAM_SHA256" "$PAM_ARCHIVE"
PATCH_SHA256="$(sha256sum "$PATCH_FILE" | cut -d' ' -f1)"
PAM_SOURCE_STAMP="$PAM_SOURCE_ROOT/.akaos-$PAM_SHA256-$PATCH_SHA256"
if [[ ! -f "$PAM_SOURCE_DIR/meson.build" || ! -f "$PAM_SOURCE_STAMP" ]]; then
    echo "[pam] extracting Linux-PAM $PAM_VERSION"
    rm -rf "$PAM_SOURCE_DIR"
    mkdir -p "$PAM_SOURCE_DIR"
    tar -xf "$PAM_ARCHIVE" -C "$PAM_SOURCE_DIR" --strip-components=1
    touch "$PAM_SOURCE_STAMP"
fi
if (cd "$PAM_SOURCE_DIR" && patch --dry-run --fuzz=0 --reverse -p1 < "$PATCH_FILE") >/dev/null 2>&1; then
    echo '[pam] akaOS login-name patch already applied'
elif (cd "$PAM_SOURCE_DIR" && patch --dry-run --fuzz=0 -p1 < "$PATCH_FILE") >/dev/null 2>&1; then
    (cd "$PAM_SOURCE_DIR" && patch --no-backup-if-mismatch --fuzz=0 -p1 < "$PATCH_FILE")
else
    fail "source does not match $PATCH_FILE; remove $PAM_SOURCE_ROOT and retry"
fi
grep -q 'pam_get_item(pamh, PAM_USER, &logname)' "$PAM_SOURCE_DIR/libpam/pam_modutil_getlogin.c" || fail 'akaOS PAM login-name port is missing'

PAM_MESON_CC="$WORKROOT/pam-meson-cc.sh"
cat >"$PAM_MESON_CC" <<'EOF'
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
exec "$AKAOS_PAM_CC_WRAPPER" "${args[@]}"
EOF
chmod +x "$PAM_MESON_CC"
export AKAOS_PAM_CC_WRAPPER="$CC_WRAPPER"

cat >"$CROSS_FILE" <<EOF
[binaries]
c = ['$PAM_MESON_CC']
ar = 'llvm-ar'
strip = 'llvm-strip'
pkg-config = 'pkg-config'

[host_machine]
system = 'akaos'
cpu_family = 'x86_64'
cpu = 'x86_64'
endian = 'little'

[properties]
needs_exe_wrapper = true
EOF

export CFLAGS="${COMMON_CFLAGS[*]} -I$GRAPHICS_SYSROOT/usr/local/include -I$GRAPHICS_SYSROOT/usr/include"
export LDFLAGS="${COMMON_LDFLAGS[*]} $WORKROOT/pam-compat.o -L$PRIVATE_LIB_DIR -L$GRAPHICS_SYSROOT/usr/local/lib -L$GRAPHICS_SYSROOT/usr/lib -L$BUILD_DIR -Wl,--no-as-needed $BUILD_DIR/libm.so.6 $BUILD_DIR/libc.so.6 -Wl,--as-needed"
MESON_ARGS=(
    --cross-file "$CROSS_FILE"
    --prefix=/usr/local --libdir=lib --includedir=include
    --default-library=shared --buildtype=release --optimization=2 --wrap-mode=nofallback
    -Dsecuredir=/usr/local/lib/security -Dsconfigdir=/etc/security -Dmailspool=/var/mail
    -Di18n=disabled -Ddocs=disabled -Daudit=disabled -Deconf=disabled
    -Dlogind=disabled -Delogind=disabled -Dopenssl=disabled -Dselinux=disabled -Dnis=disabled
    -Dexamples=false -Dxtests=false -Dpamlocking=false -Dlckpwdf=false
    -Dpam_unix=enabled -Dpam_userdb=disabled -Dpam_lastlog=disabled
)
SCRIPT_SHA256="$(sha256sum "${BASH_SOURCE[0]}" | cut -d' ' -f1)"
WRAPPER_SHA256="$(sha256sum "$CC_WRAPPER" | cut -d' ' -f1)"
PAM_BUILD_SIGNATURE="$(printf '%s\n' "$PAM_SHA256" "$PATCH_SHA256" "$CRYPT_VERSION" "$SCRIPT_SHA256" "$WRAPPER_SHA256" | sha256sum | cut -d' ' -f1)"
PAM_BUILD_STAMP="$PAM_BUILD/.akaos-$PAM_BUILD_SIGNATURE"
if [[ ! -f "$PAM_BUILD/build.ninja" || ! -f "$PAM_BUILD_STAMP" ]]; then
    echo "[pam] configuring Linux-PAM $PAM_VERSION for akaOS x86_64"
    rm -rf "$PAM_BUILD"
    mkdir -p "$PAM_BUILD"
    meson setup "${MESON_ARGS[@]}" "$PAM_BUILD" "$PAM_SOURCE_DIR" >"$LOG_DIR/configure.log" 2>&1 || fail_log "$LOG_DIR/configure.log"
    touch "$PAM_BUILD_STAMP"
fi

echo "[pam] building libpam, pam_misc, and authentication modules with $JOBS jobs"
ninja -C "$PAM_BUILD" -j"$JOBS" libpam/libpam.so.0.85.1 libpam_misc/libpam_misc.so.0.82.1 \
    modules/pam_unix/pam_unix.so modules/pam_env/pam_env.so \
    modules/pam_permit/pam_permit.so modules/pam_deny/pam_deny.so \
    >"$LOG_DIR/build.log" 2>&1 || fail_log "$LOG_DIR/build.log"

PAM_LIB="$GRAPHICS_SYSROOT/usr/local/lib/libpam.so.0.85.1"
PAM_MISC_LIB="$GRAPHICS_SYSROOT/usr/local/lib/libpam_misc.so.0.82.1"
MODULE_DIR="$GRAPHICS_SYSROOT/usr/local/lib/security"
mkdir -p "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig" "$GRAPHICS_SYSROOT/usr/local/include/security" "$MODULE_DIR"
install -m 0755 "$PAM_BUILD/libpam/libpam.so.0.85.1" "$PAM_LIB"
ln -sfn libpam.so.0.85.1 "$GRAPHICS_SYSROOT/usr/local/lib/libpam.so.0"
ln -sfn libpam.so.0 "$GRAPHICS_SYSROOT/usr/local/lib/libpam.so"
install -m 0755 "$PAM_BUILD/libpam_misc/libpam_misc.so.0.82.1" "$PAM_MISC_LIB"
ln -sfn libpam_misc.so.0.82.1 "$GRAPHICS_SYSROOT/usr/local/lib/libpam_misc.so.0"
ln -sfn libpam_misc.so.0 "$GRAPHICS_SYSROOT/usr/local/lib/libpam_misc.so"
for module in pam_unix pam_env pam_permit pam_deny; do
    install -m 0755 "$PAM_BUILD/modules/$module/$module.so" "$MODULE_DIR/$module.so"
done
for header in _pam_compat.h _pam_macros.h _pam_types.h pam_appl.h pam_ext.h pam_modules.h pam_modutil.h; do
    install -m 0644 "$PAM_SOURCE_DIR/libpam/include/security/$header" "$GRAPHICS_SYSROOT/usr/local/include/security/$header"
done
install -m 0644 "$PAM_SOURCE_DIR/libpam_misc/include/security/pam_misc.h" "$GRAPHICS_SYSROOT/usr/local/include/security/pam_misc.h"
for package in pam pam_misc; do
    descriptor="$(find "$PAM_BUILD" -type f -name "$package.pc" -print -quit)"
    [[ -n "$descriptor" ]] || fail "Meson did not generate $package.pc"
    install -m 0644 "$descriptor" "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/$package.pc"
done

verify_library() {
    local library="$1" expected_soname="$2" require_stack_chk="${3:-yes}"
    local header programs dynamic sections versions dependency
    [[ -s "$library" && ! -L "$library" ]] || fail "missing real target DSO: $library"
    header="$(llvm-readelf -hW "$library")"
    programs="$(llvm-readelf -lW "$library")"
    dynamic="$(llvm-readelf -dW "$library")"
    sections="$(llvm-readelf -SW "$library")"
    versions="$(llvm-readelf --version-info -W "$library")"
    grep -Eq 'Class:[[:space:]]+ELF64' <<<"$header" || fail "$library is not ELF64"
    grep -Eq 'Type:[[:space:]]+DYN' <<<"$header" || fail "$library is not a shared object"
    grep -Eq 'Machine:[[:space:]]+Advanced Micro Devices X86-64' <<<"$header" || fail "$library is not x86_64"
    if [[ -n "$expected_soname" ]]; then
        grep -Fq "Library soname: [$expected_soname]" <<<"$dynamic" || fail "$library has an invalid SONAME"
    fi
    grep -q 'GNU_RELRO' <<<"$programs" || fail "$library lacks GNU_RELRO"
    grep -Eq '\(BIND_NOW\)|\(FLAGS_1\).*[[:space:]]NOW([[:space:]]|$)' <<<"$dynamic" || fail "$library lacks BIND_NOW"
    grep -Eq 'GNU_STACK.*[[:space:]]RW[[:space:]]+0x' <<<"$programs" || fail "$library has an executable stack"
    ! grep -Eq '[[:space:]]\.symtab[[:space:]]' <<<"$sections" || fail "$library is not stripped"
    ! grep -Eq '\((RPATH|RUNPATH|TEXTREL)\)|Requesting program interpreter' <<<"$dynamic$programs" || fail "$library contains an rpath, text relocation, or interpreter"
    ! grep -Eq 'GLIBC_|GLIBCXX_' <<<"$versions" || fail "$library contains glibc symbol versions"
    if [[ "$require_stack_chk" == yes ]]; then
        local und_syms
        und_syms="$(llvm-nm -D --undefined-only "$library")"
        grep -Eq '[[:space:]](__stack_chk_fail|__stack_chk_fail_local)$' <<<"$und_syms" ||
            fail "$library has no stack-protector reference"
    fi
    while IFS= read -r dependency; do
        [[ -n "$dependency" ]] || continue
        case "$dependency" in
            *libstdc++*|*libgcc_s*|*libpthread.so.0*|*libdl.so.2*|*librt.so.1*|*libaudit*|*libselinux*|/*)
                fail "$library has a host runtime dependency: $dependency" ;;
        esac
        if [[ ! -f "$GRAPHICS_SYSROOT/usr/local/lib/$dependency" &&
              ! -f "$GRAPHICS_SYSROOT/usr/lib/$dependency" &&
              ! -f "$BUILD_DIR/$dependency" ]]; then
            fail "$library dependency is absent from the akaOS sysroot: $dependency"
        fi
    done < <(sed -n 's/.*Shared library: \[\(.*\)\]/\1/p' <<<"$dynamic")
    printf '[PASS] %s: ELF64 x86_64, full RELRO/NOW, NX stack, stripped, target-only dependencies\n' "${library##*/}"
}
verify_library "$CRYPT_LIBRARY" libcrypt.so.1 yes
crypt_syms="$(llvm-nm -D --defined-only "$CRYPT_LIBRARY")"
grep -Eq '[[:space:]]crypt(@@.*)?$' <<<"$crypt_syms" || fail 'libcrypt does not export crypt'
grep -Eq '[[:space:]]crypt_r(@@.*)?$' <<<"$crypt_syms" || fail 'libcrypt does not export crypt_r'
verify_library "$PAM_LIB" libpam.so.0 yes
verify_library "$PAM_MISC_LIB" libpam_misc.so.0 yes
for module in pam_unix pam_env; do
    verify_library "$MODULE_DIR/$module.so" '' yes
done
for module in pam_permit pam_deny; do
    verify_library "$MODULE_DIR/$module.so" '' no
done
pam_syms="$(llvm-nm -D --defined-only "$PAM_LIB")"
for symbol in pam_start pam_authenticate pam_acct_mgmt pam_end; do
    grep -Eq "[[:space:]]$symbol(@@.*)?$" <<<"$pam_syms" || fail "libpam does not export $symbol"
done
misc_syms="$(llvm-nm -D --defined-only "$PAM_MISC_LIB")"
grep -Eq '[[:space:]]misc_conv(@@.*)?$' <<<"$misc_syms" || fail 'libpam_misc does not export misc_conv'
unix_syms="$(llvm-nm -D --defined-only "$MODULE_DIR/pam_unix.so")"
grep -Eq '[[:space:]]pam_sm_authenticate(@@.*)?$' <<<"$unix_syms" || fail 'pam_unix does not export pam_sm_authenticate'

for required in "$GRAPHICS_SYSROOT/usr/local/include/security/pam_appl.h" \
    "$GRAPHICS_SYSROOT/usr/local/include/security/pam_modules.h" \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/pam.pc" \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/pam_misc.pc" \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/libcrypt.pc"; do
    [[ -s "$required" ]] || fail "missing installed development file: $required"
done
for package in pam pam_misc libcrypt; do
    pkg-config --exists "$package" || fail "pkg-config cannot find $package"
    metadata="$(pkg-config --cflags --libs "$package")"
    [[ "$metadata" == *"$GRAPHICS_SYSROOT/usr/local"* ]] || fail "$package pkg-config metadata leaks host paths"
    [[ "$metadata" != *libstdc++* && "$metadata" != *libgcc_s* && "$metadata" != *"$WORKROOT"* ]] || fail "$package pkg-config metadata leaks host libraries"
    printf '[PASS] pkg-config %s %s: %s\n' "$package" "$(pkg-config --modversion "$package")" "$metadata"
done
[[ "$(pkg-config --modversion pam)" == "$PAM_VERSION" ]] || fail 'unexpected PAM pkg-config version'
[[ "$(pkg-config --modversion pam_misc)" == "$PAM_VERSION" ]] || fail 'unexpected pam_misc pkg-config version'
[[ "$(pkg-config --modversion libcrypt)" == "$CRYPT_VERSION" ]] || fail 'unexpected libcrypt pkg-config version'

python3 - "$PAM_BUILD/compile_commands.json" "$LLVM_RESOURCE_DIR" "$ROOT_DIR" "$GRAPHICS_SYSROOT" "$WORKROOT" <<'PY'
import json
import os
import pathlib
import shlex
import sys

commands_file, resource, root, sysroot, workroot = sys.argv[1:]
allowed = [os.path.realpath(p) for p in (resource, root, sysroot, workroot)]
commands = json.loads(pathlib.Path(commands_file).read_text())
compiles = 0
for entry in commands:
    args = shlex.split(entry.get('command', ''))
    if not any(arg.endswith(('.c', '.cc', '.cpp', '.cxx')) for arg in args):
        continue
    compiles += 1
    for flag in ('-fPIC', '-fstack-protector-strong', '-D_FORTIFY_SOURCE=2', '-nostdinc'):
        if flag not in args:
            raise SystemExit(f'PAM compile command lacks {flag}: {entry["file"]}')
    for index, arg in enumerate(args):
        include = None
        if arg in ('-I', '-isystem', '-idirafter') and index + 1 < len(args):
            include = args[index + 1]
        elif arg.startswith(('-I', '-isystem')):
            include = arg[len('-isystem'):] if arg.startswith('-isystem') else arg[2:]
        if include and os.path.isabs(include):
            real = os.path.realpath(include)
            if not any(real == base or real.startswith(base + os.sep) for base in allowed):
                raise SystemExit(f'PAM used a non-target include path: {include}')
if not compiles:
    raise SystemExit('PAM produced no compile commands')
print(f'[PASS] Linux-PAM compile commands ({compiles}): PIC, stack protector, FORTIFY, isolated includes')
PY

SMOKE="$PAM_BUILD/akaos-pam-smoke.c"
cat >"$SMOKE" <<'EOF'
#include <stddef.h>
#include <stdint.h>
#include <security/pam_appl.h>

static int (*volatile akaos_pam_authenticate)(pam_handle_t *, int) = pam_authenticate;
static int (*volatile akaos_pam_account)(pam_handle_t *, int) = pam_acct_mgmt;

void *akaos_pam_smoke(void)
{
    struct pam_conv conversation = { 0 };
    pam_handle_t *handle = NULL;
    int status = pam_start("akaos", "root", &conversation, &handle);
    if (handle != NULL)
        pam_end(handle, status);
    return (void *)(uintptr_t)(akaos_pam_authenticate != NULL && akaos_pam_account != NULL);
}
EOF
read -r -a SMOKE_PC_FLAGS <<<"$(pkg-config --cflags --libs pam pam_misc)"
"$CC_WRAPPER" -std=gnu11 -O2 -fPIC -shared -nostdlib -fuse-ld=lld \
    -Wl,--no-undefined -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack \
    -I"$GRAPHICS_SYSROOT/usr/local/include" -L"$GRAPHICS_SYSROOT/usr/local/lib" -L"$BUILD_DIR" \
    "${SMOKE_PC_FLAGS[@]}" "$SMOKE" "$BUILD_DIR/libm.so.6" "$BUILD_DIR/libc.so.6" \
    -o "$PAM_BUILD/akaos-pam-smoke.so"
smoke_hdr="$(llvm-readelf -hW "$PAM_BUILD/akaos-pam-smoke.so")"
grep -Eq 'Machine:[[:space:]]+Advanced Micro Devices X86-64' <<<"$smoke_hdr" || fail 'consumer smoke link has the wrong architecture'
smoke_und="$(llvm-nm -D --undefined-only "$PAM_BUILD/akaos-pam-smoke.so")"
grep -Eq '[[:space:]]pam_authenticate(@.*|$)' <<<"$smoke_und" || fail 'consumer smoke link did not resolve the PAM authentication ABI'

printf '[DONE] Upstream Linux-PAM %s + libxcrypt %s installed in %s/usr/local\n' "$PAM_VERSION" "$CRYPT_VERSION" "$GRAPHICS_SYSROOT"

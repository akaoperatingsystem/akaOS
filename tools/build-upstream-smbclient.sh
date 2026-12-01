#!/usr/bin/env bash
# Cross-build Samba's libsmbclient and its private library closure for akaOS.
set -Eeuo pipefail
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH
unset PKG_CONFIG_PATH PKG_CONFIG_LIBDIR PKG_CONFIG_SYSROOT_DIR
unset CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS LIBS AR RANLIB LD STRIP
export LC_ALL=C TZ=UTC PYTHONDONTWRITEBYTECODE=1 PYTHONHASHSEED=1 SOURCE_DATE_EPOCH=1792683981 ZERO_AR_DATE=1
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
SOURCE_ROOT="$BUILD_DIR/upstream-source"
SOURCE_DIR="${AKAOS_SAMBA_SOURCE_DIR:-$HOME/.cache/akaos/samba-4.23.6/source}"
ARCHIVE="$SOURCE_ROOT/samba-4.23.6.tar.gz"
CACHE_ARCHIVE="${AKAOS_FILEMANAGER_SOURCE_CACHE:-$HOME/.cache/akaos/filemanager-sources}/samba-4.23.6.tar.gz"
BUILD_TREE="${AKAOS_SAMBA_BUILD_TREE:-$HOME/.cache/akaos/samba-4.23.6/x86_64-akaos}"
HOST_BUILD="${AKAOS_SAMBA_HOST_BUILD:-$HOME/.cache/akaos/samba-4.23.6/x86_64-linux-cross-answers}"
SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
VERSION=4.23.6
SHA256=e3dabd8b5e42dc97669fa0faef032510a94e496b58f7067082e5036d88f0e702
URL=https://download.samba.org/pub/samba/stable/samba-4.23.6.tar.gz
PATCH_FILE="$ROOT_DIR/tools/samba-akaos.patch"
CROSS_ANSWERS="$BUILD_TREE/cross-answers.txt"
LLVM_RESOURCE_DIR="${AKAOS_LLVM_RESOURCE_DIR:-/usr/lib/llvm-21/lib/clang/21/include}"
JOBS="${AKAOS_SMBCLIENT_BUILD_JOBS:-2}"
CC_WRAPPER="$ROOT_DIR/tools/akaos-cc-x86_64.sh"
COMPILER_BUILTINS="$BUILD_DIR/cxx-runtime/llvm-21.1.8/x86_64/libakaos-compiler-builtins.a"

fail() { printf '[smbclient] %s\n' "$*" >&2; exit 1; }
fail_log() {
    local log="$1" label="$2"
    printf '[smbclient] %s failed; see %s\n' "$label" "$log" >&2
    tail -n 160 "$log" >&2 || true
    exit 1
}
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || fail 'AKAOS_SMBCLIENT_BUILD_JOBS must be a positive integer'
if ! command -v flex >/dev/null 2>&1 || ! command -v bison >/dev/null 2>&1; then
    FB_TOOLS="$HOME/.cache/akaos/host-tools-flex-bison"
    if [[ ! -x "$FB_TOOLS/root/usr/bin/flex" || ! -x "$FB_TOOLS/root/usr/bin/bison" ]]; then
        rm -rf "$FB_TOOLS" && mkdir -p "$FB_TOOLS/debs" "$FB_TOOLS/root"
        (cd "$FB_TOOLS/debs" && apt-get download flex bison >/dev/null) || fail 'unable to download flex/bison'
        for deb in "$FB_TOOLS/debs/"*.deb; do dpkg-deb -x "$deb" "$FB_TOOLS/root"; done
    fi
    export PATH="$FB_TOOLS/root/usr/bin:$PATH"
    export BISON_PKGDATADIR="$FB_TOOLS/root/usr/share/bison"
fi
if ! perl -MParse::Yapp::Driver -e 1 >/dev/null 2>&1 || ! command -v yapp >/dev/null 2>&1; then
    YAPP_TOOLS="$HOME/.cache/akaos/host-tools-perl-yapp"
    if [[ ! -f "$YAPP_TOOLS/root/usr/share/perl5/Parse/Yapp/Driver.pm" ]]; then
        rm -rf "$YAPP_TOOLS" && mkdir -p "$YAPP_TOOLS/debs" "$YAPP_TOOLS/root"
        (cd "$YAPP_TOOLS/debs" && apt-get download libparse-yapp-perl >/dev/null) || fail 'unable to download libparse-yapp-perl'
        for deb in "$YAPP_TOOLS/debs/"*.deb; do dpkg-deb -x "$deb" "$YAPP_TOOLS/root"; done
    fi
    export PATH="$YAPP_TOOLS/root/usr/bin:$PATH"
    export PERL5LIB="$YAPP_TOOLS/root/usr/share/perl5${PERL5LIB:+:$PERL5LIB}"
fi
for tool in curl sha256sum tar patch make python3 gcc g++ clang ld.lld llvm-ar llvm-ranlib llvm-nm llvm-readelf pkg-config install cp find flex bison perl; do
    command -v "$tool" >/dev/null 2>&1 || fail "missing build tool: $tool"
done
for prerequisite in "$CC_WRAPPER" "$PATCH_FILE" "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6" \
    "$BUILD_DIR/user-dynamic-crt0.o" "$ROOT_DIR/userspace/linker/user-dynamic.ld" "$COMPILER_BUILTINS"; do
    [[ -f "$prerequisite" ]] || fail "missing akaOS prerequisite: $prerequisite"
done
[[ -f "$LLVM_RESOURCE_DIR/stddef.h" ]] || fail "missing Clang resource headers: $LLVM_RESOURCE_DIR"

mkdir -p "$SOURCE_ROOT" "$BUILD_TREE" "$HOST_BUILD" "$SYSROOT/usr/local/lib/pkgconfig" "$SYSROOT/usr/local/include"
if [[ ! -s "$ARCHIVE" ]]; then
    if [[ -s "$CACHE_ARCHIVE" ]]; then
        cp "$CACHE_ARCHIVE" "$ARCHIVE.part"
    else
        curl -fL --retry 3 --max-time 900 "$URL" -o "$ARCHIVE.part"
    fi
    mv "$ARCHIVE.part" "$ARCHIVE"
fi
printf '%s  %s\n' "$SHA256" "$ARCHIVE" | sha256sum -c - >/dev/null || fail 'archive checksum mismatch'
if [[ ! -f "$SOURCE_DIR/wscript" || ! -f "$SOURCE_DIR/source3/libsmb/wscript" ]]; then
    rm -rf "$SOURCE_DIR"
    mkdir -p "$SOURCE_DIR"
    tar -xf "$ARCHIVE" -C "$SOURCE_DIR" --strip-components=1
fi
touch "$SOURCE_DIR/.akaos-extracted"
grep -Fxq 'SAMBA_VERSION_MAJOR=4' "$SOURCE_DIR/VERSION" || fail 'Samba major version mismatch'
grep -Fxq 'SAMBA_VERSION_MINOR=23' "$SOURCE_DIR/VERSION" || fail 'Samba minor version mismatch'
grep -Fxq 'SAMBA_VERSION_RELEASE=6' "$SOURCE_DIR/VERSION" || fail 'Samba release version mismatch'
if (cd "$SOURCE_DIR" && patch --dry-run --fuzz=0 --reverse -p1 < "$PATCH_FILE") >/dev/null 2>&1; then
    :
elif (cd "$SOURCE_DIR" && patch --dry-run --fuzz=0 -p1 < "$PATCH_FILE") >/dev/null 2>&1; then
    (cd "$SOURCE_DIR" && patch --no-backup-if-mismatch --fuzz=0 -p1 < "$PATCH_FILE")
else
    fail 'Samba source does not match tools/samba-akaos.patch'
fi

CONFIGURE_CC="$BUILD_TREE/akaos-configure-cc.sh"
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
        if (( skip_next )); then skip_next=0; continue; fi
        case "$arg" in
            -Wl,-rpath) skip_next=1 ;;
            -Wl,-rpath,*|-Wl,-rpath-link,*|-Wl,-rpath=*) ;;
            *) args+=("$arg") ;;
        esac
    done
    exec "$AKAOS_CC_WRAPPER" -Wl,--undefined-version "${args[@]}"
fi
exec "$AKAOS_CC_WRAPPER" -nostdlib -pie \
    -Wl,--dynamic-linker=/lib/ld-akaos.so -T "$AKAOS_LINKER_SCRIPT" \
    "$AKAOS_USER_CRT0" "$@" \
    -Wl,--no-as-needed "$AKAOS_COMPILER_BUILTINS" "$AKAOS_LIBM" "$AKAOS_LIBC" -Wl,--as-needed
EOF
chmod +x "$CONFIGURE_CC"
export AKAOS_CC_WRAPPER="$CC_WRAPPER"
export AKAOS_LINKER_SCRIPT="$ROOT_DIR/userspace/linker/user-dynamic.ld"
export AKAOS_USER_CRT0="$BUILD_DIR/user-dynamic-crt0.o"
export AKAOS_COMPILER_BUILTINS="$COMPILER_BUILTINS"
export AKAOS_LIBM="$BUILD_DIR/libm.so.6"
export AKAOS_LIBC="$BUILD_DIR/libc.so.6"

COMMON_CFLAGS="-Os -g0 -ffunction-sections -fdata-sections -ffreestanding -fno-builtin -fno-strict-aliasing -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC -mno-red-zone -mcmodel=small -nostdinc -idirafter $LLVM_RESOURCE_DIR -D__AKAOS__ -D__linux__ -D_GNU_SOURCE -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE -I$ROOT_DIR/sdk/include -I$ROOT_DIR/userspace/libc/include -I$SYSROOT/usr/local/include -ffile-prefix-map=$ROOT_DIR=/akaos"
PRIVATE_LIB_DIR="$BUILD_TREE/target-libs"
mkdir -p "$PRIVATE_LIB_DIR"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/libc.so"
ln -sfn "$BUILD_DIR/libm.so.6" "$PRIVATE_LIB_DIR/libm.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/libpthread.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/libdl.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/librt.so"
COMMON_LDFLAGS="-nostdlib -fuse-ld=lld -Wl,--undefined-version -Wl,--gc-sections -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-z,max-page-size=0x1000 -Wl,-s -Wl,--strip-all -L$PRIVATE_LIB_DIR -L$SYSROOT/usr/local/lib -L$BUILD_DIR -Wl,--no-as-needed $COMPILER_BUILTINS $BUILD_DIR/libm.so.6 $BUILD_DIR/libc.so.6 -Wl,--as-needed"
export PKG_CONFIG_LIBDIR="$SYSROOT/usr/local/lib/pkgconfig:$SYSROOT/usr/local/share/pkgconfig:$SYSROOT/usr/lib/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$SYSROOT"
if ! pkg-config --exists 'gnutls >= 3.6.13' 2>/dev/null; then
    bash "$ROOT_DIR/tools/build-upstream-gnutls.sh"
fi

SAMBA_OPTIONS=(
    --cross-compile --hostcc=gcc
    --enable-fhs --prefix=/usr/local --libdir=/usr/local/lib --with-privatelibdir=/usr/local/lib
    --without-ad-dc --without-winbind --without-ads --without-ldap
    --without-pam --disable-cups --disable-iprint --disable-avahi
    --without-acl-support --without-quotas --without-syslog --without-automount
    --without-fam --without-dmapi --without-libarchive --without-json
    --without-systemd-userdb --without-kernel-keyring --without-sendfile-support
    --without-utmp --without-regedit --without-winexe --disable-wsp --without-systemd
    --disable-glusterfs --disable-cephfs --disable-spotlight
    --without-ldb-lmdb --without-libunwind --disable-pthreadpool --disable-python
    --with-static-modules=!FORCED,!DEFAULT --with-shared-modules=!FORCED,!DEFAULT
)

ANSWER_STAMP="$BUILD_TREE/.akaos-cross-answers-$SHA256"
if [[ ! -f "$CROSS_ANSWERS" || ! -f "$ANSWER_STAMP" ]]; then
    printf '[smbclient] Collecting Linux runtime conftest answers with the host compiler\n'
    rm -f "$CROSS_ANSWERS"
    (
        cd "$SOURCE_DIR"
        HOST_GNUTLS="$HOST_BUILD/host-gnutls"
        mkdir -p "$HOST_GNUTLS/include/gnutls" "$HOST_GNUTLS/lib/pkgconfig"
        cat >"$HOST_GNUTLS/include/gnutls/gnutls.h" <<'EOF'
#ifndef HOST_SHIM_GNUTLS_H
#define HOST_SHIM_GNUTLS_H
static inline unsigned int gnutls_fips140_mode_enabled(void) { return 0; }
#endif
EOF
        cat >"$HOST_GNUTLS/host_gnutls_stub.c" <<'EOF'
unsigned int gnutls_fips140_mode_enabled(void) { return 0; }
EOF
        gcc -c "$HOST_GNUTLS/host_gnutls_stub.c" -o "$HOST_GNUTLS/host_gnutls_stub.o"
        ar rcs "$HOST_GNUTLS/lib/libgnutls.a" "$HOST_GNUTLS/host_gnutls_stub.o"
        cat >"$HOST_GNUTLS/lib/pkgconfig/gnutls.pc" <<EOF
prefix=$HOST_GNUTLS
libdir=$HOST_GNUTLS/lib
includedir=$HOST_GNUTLS/include

Name: GnuTLS
Description: Host probe shim
Version: 3.8.9
Libs: -L$HOST_GNUTLS/lib -lgnutls
Cflags: -I$HOST_GNUTLS/include
EOF
        env CC=gcc CXX=g++ HOSTCC=gcc AR=ar RANLIB=ranlib \
            PKG_CONFIG_LIBDIR="$HOST_GNUTLS/lib/pkgconfig:/usr/lib/x86_64-linux-gnu/pkgconfig:/usr/lib/pkgconfig:/usr/share/pkgconfig" PKG_CONFIG_SYSROOT_DIR="" \
            CFLAGS='-O2 -g0 -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE' \
            CXXFLAGS='-O2 -g0 -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE' \
            LDFLAGS= \
            python3 buildtools/bin/waf configure --out="$HOST_BUILD" \
            --cross-execute=env --cross-answers="$CROSS_ANSWERS" "${SAMBA_OPTIONS[@]}"
    ) >"$HOST_BUILD/configure.log" 2>&1 || fail_log "$HOST_BUILD/configure.log" 'host cross-answer configuration'
    touch "$ANSWER_STAMP"
fi
python3 - "$CROSS_ANSWERS" <<'PY'
import sys
path = sys.argv[1]
rules = [
    ("Checking value of NSIG", '"32"'),
    ("getcwd takes a NULL argument", "NO"),
    ("Checking whether the realpath function allows a NULL argument", "OK"),
    ("Checking for readlink breakage", "NO"),
    ("Checking for HAVE_MREMAP", "NO"),
    ("Checking whether we can use Linux thread-specific credentials", "NO"),
    ("Checking whether setreuid is available", "OK"),
    ("Checking whether setresuid is available", "OK"),
    ("Checking whether seteuid is available", "NO"),
    ("Checking for the maximum value of the 'time_t' type", "NO"),
    ("Checking for ftruncate extend", "OK"),
]
with open(path, encoding="utf-8") as stream:
    lines = [line for line in stream.readlines() if line.strip()]
for full_key, answer in rules:
    found = False
    for index, line in enumerate(lines):
        key = line.split(":", 1)[0]
        if key == full_key:
            lines[index] = f"{full_key}: {answer}\n"
            found = True
            break
    if not found:
        lines.append(f"{full_key}: {answer}\n")
with open(path, "w", encoding="utf-8") as stream:
    stream.writelines(lines)
PY
if grep -q ': UNKNOWN$' "$CROSS_ANSWERS"; then
    grep ': UNKNOWN$' "$CROSS_ANSWERS" >&2 || true
    fail 'Samba cross-answer configuration is incomplete'
fi

HOST_COMPILE_ET="$HOST_BUILD/default/third_party/heimdal_build/compile_et"
HOST_ASN1_COMPILE="$HOST_BUILD/default/third_party/heimdal_build/asn1_compile"
if [[ ! -x "$HOST_COMPILE_ET" || ! -x "$HOST_ASN1_COMPILE" ]]; then
    printf '[smbclient] Building native host compile_et and asn1_compile\n'
    (
        cd "$SOURCE_DIR"
        python3 - "$SOURCE_DIR/.lock-wscript" "$BUILD_TREE" "$HOST_BUILD" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
if p.exists():
    p.write_text(p.read_text().replace(sys.argv[2], sys.argv[3]))
PY
        env CC=gcc CXX=g++ HOSTCC=gcc AR=ar RANLIB=ranlib CFLAGS='-O2 -g0' LDFLAGS= \
            python3 buildtools/bin/waf build -j "$JOBS" --targets=compile_et,asn1_compile
    ) >"$HOST_BUILD/tools.log" 2>&1 || fail_log "$HOST_BUILD/tools.log" 'host build tools'
fi

CONFIG_STAMP="$BUILD_TREE/.akaos-configured-$SHA256"
if [[ ! -f "$CONFIG_STAMP" || ! -f "$BUILD_TREE/c4che/_cache.py" ]]; then
    printf '[smbclient] Configuring Samba %s for akaOS x86_64\n' "$VERSION"
    (
        cd "$SOURCE_DIR"
        env CC="$CONFIGURE_CC" CXX=clang++ HOSTCC=gcc AR=llvm-ar RANLIB=llvm-ranlib \
            CFLAGS="$COMMON_CFLAGS" CXXFLAGS="$COMMON_CFLAGS" LDFLAGS="$COMMON_LDFLAGS" \
            python3 buildtools/bin/waf configure --out="$BUILD_TREE" \
            --cross-answers="$CROSS_ANSWERS" "${SAMBA_OPTIONS[@]}"
    ) >"$BUILD_TREE/configure.log" 2>&1 || fail_log "$BUILD_TREE/configure.log" 'Samba configuration'
    touch "$CONFIG_STAMP"
else
    printf '[smbclient] Reusing Samba %s configuration\n' "$VERSION"
    python3 - "$SOURCE_DIR/.lock-wscript" "$HOST_BUILD" "$BUILD_TREE" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
if p.exists():
    p.write_text(p.read_text().replace(sys.argv[2], sys.argv[3]))
PY
fi
ln -sfn "$BUILD_TREE" "$SOURCE_DIR/bin"
printf '[smbclient] Building libsmbclient with %s jobs\n' "$JOBS"
(
    cd "$SOURCE_DIR"
    env AKAOS_HOST_COMPILE_ET="$HOST_COMPILE_ET" AKAOS_HOST_ASN1_COMPILE="$HOST_ASN1_COMPILE" \
        python3 buildtools/bin/waf build --out="$BUILD_TREE" -j "$JOBS" --targets=smbclient
) >"$BUILD_TREE/build.log" 2>&1 || fail_log "$BUILD_TREE/build.log" 'libsmbclient compilation'

shopt -s nullglob
SAMBA_SHARED_LIBS=("$BUILD_TREE/shared/"lib*.so*)
SAMBA_PRIVATE_LIBS=("$BUILD_TREE/shared/private/"lib*-private-samba.so*)
((${#SAMBA_SHARED_LIBS[@]} > 0)) || fail 'Samba produced no target shared libraries'
for lib in "${SAMBA_SHARED_LIBS[@]}"; do
    base="$(basename "$lib")"
    if [[ "$base" == "libsmbclient.so.0" ]]; then
        cp -L "$lib" "$SYSROOT/usr/local/lib/libsmbclient.so.0.8.1"
        ln -sfn "libsmbclient.so.0.8.1" "$SYSROOT/usr/local/lib/libsmbclient.so.0"
        ln -sfn "libsmbclient.so.0.8.1" "$SYSROOT/usr/local/lib/libsmbclient.so"
    else
        cp -L "$lib" "$SYSROOT/usr/local/lib/$base"
    fi
done
for lib in "${SAMBA_PRIVATE_LIBS[@]}"; do
    cp -L "$lib" "$SYSROOT/usr/local/lib/$(basename "$lib")"
done
install -m 0644 "$SOURCE_DIR/source3/include/libsmbclient.h" "$SYSROOT/usr/local/include/libsmbclient.h"
printf '%s\n' \
    'prefix=/usr/local' \
    'execdir=${prefix}/bin' \
    'libdir=${prefix}/lib' \
    'includedir=${prefix}/include' \
    '' \
    'Name: smbclient' \
    'Description: A SMB library interface' \
    "Version: $VERSION" \
    'Libs: -L${libdir} -lsmbclient' \
    'Cflags: -I${includedir}' \
    >"$SYSROOT/usr/local/lib/pkgconfig/smbclient.pc"

LIBRARY="$SYSROOT/usr/local/lib/libsmbclient.so.0.8.1"
[[ -f "$LIBRARY" ]] || fail "missing libsmbclient output: $LIBRARY"
header="$(llvm-readelf -hW "$LIBRARY")"
programs="$(llvm-readelf -lW "$LIBRARY")"
dynamic="$(llvm-readelf -dW "$LIBRARY")"
sections="$(llvm-readelf -SW "$LIBRARY")"
dynsyms="$(llvm-readelf --dyn-syms -W "$LIBRARY")"
grep -Eq 'Type:[[:space:]]+DYN' <<<"$header" || fail 'libsmbclient is not a shared object'
grep -Eq 'Machine:[[:space:]]+Advanced Micro Devices X86-64' <<<"$header" || fail 'libsmbclient has the wrong architecture'
grep -Fq 'Library soname: [libsmbclient.so.0]' <<<"$dynamic" || fail 'libsmbclient has the wrong SONAME'
grep -q 'GNU_RELRO' <<<"$programs" || fail 'libsmbclient lacks GNU_RELRO'
grep -Eq '\(BIND_NOW\)|\(FLAGS_1\).*[[:space:]]NOW([[:space:]]|$)' <<<"$dynamic" || fail 'libsmbclient lacks BIND_NOW'
grep -Eq 'GNU_STACK.*[[:space:]]RW[[:space:]]+0x' <<<"$programs" || fail 'libsmbclient lacks a non-executable stack'
if grep -Eq '[[:space:]]\.symtab[[:space:]]' <<<"$sections"; then fail 'libsmbclient is not stripped'; fi
grep -q '__stack_chk_fail' <<<"$dynsyms" || fail 'libsmbclient has no stack-protector reference'
if grep -Eq '\((RPATH|RUNPATH|TEXTREL)\)|Requesting program interpreter' <<<"$dynamic$programs"; then
    fail 'libsmbclient contains an rpath, text relocation, or interpreter'
fi
smbc_syms="$(llvm-nm -D --defined-only "$LIBRARY")"
grep -Eq '[[:space:]]smbc_new_context(@@|$)' <<<"$smbc_syms" || fail 'libsmbclient does not export smbc_new_context'
grep -Eq '[[:space:]]smbc_open(@@|$)' <<<"$smbc_syms" || fail 'libsmbclient does not export smbc_open'
while IFS= read -r needed; do
    [[ -n "$needed" ]] || continue
    case "$needed" in
        *'[libc.so.6]'|*'[libm.so.6]') ;;
        *'[libsmbclient.so.0]') fail 'libsmbclient unexpectedly depends on itself' ;;
        *'['*']')
            name="${needed#*\[}"
            name="${name%\]}"
            case "$name" in
                lib*-private-samba.so|lib*-private-samba.so.*|libsmbconf.so.*|libndr.so.*|libndr-standard.so.*|libdcerpc-binding.so.*|libsamba-errors.so.*|libsamba-util.so.*|libwbclient.so.*)
                    [[ -f "$SYSROOT/usr/local/lib/$name" ]] || fail "missing Samba dependency: $name"
                    ;;
                *) fail "libsmbclient has an unexpected dependency: $name" ;;
            esac
            ;;
        *) fail "libsmbclient has an unexpected dependency: $needed" ;;
    esac
done < <(grep 'Shared library:' <<<"$dynamic" || true)

while IFS= read -r -d '' library; do
    info="$(llvm-readelf -hW "$library")"
    grep -Eq 'Class:[[:space:]]+ELF64' <<<"$info" || fail "non-ELF64 Samba library: $library"
    grep -Eq 'Machine:[[:space:]]+Advanced Micro Devices X86-64' <<<"$info" || fail "non-x86_64 Samba library: $library"
done < <(find "$SYSROOT/usr/local/lib" -maxdepth 1 -type f -name 'lib*-private-samba.so*' -print0)
printf '[PASS] libsmbclient.so.0: ELF64 x86_64, SONAME, full RELRO/NOW, NX stack, stripped, target-only closure\n'

SMOKE="$BUILD_TREE/smoke.c"
printf '%s\n' '#include <libsmbclient.h>' \
    'const char *akaos_smbclient_version(void) { return smbc_version(); }' \
    'void *akaos_smbclient_context(void) { SMBCCTX *ctx = smbc_new_context(); smbc_free_context(ctx, 1); return 0; }' >"$SMOKE"
clang --target=x86_64-unknown-none-elf -std=c11 -Os -ffreestanding -fno-builtin \
    -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC -mno-red-zone \
    -nostdinc -idirafter "$LLVM_RESOURCE_DIR" -D__AKAOS__ -D_GNU_SOURCE -D_FILE_OFFSET_BITS=64 \
    -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include" \
    -I"$SYSROOT/usr/local/include" -fPIC -shared -nostdlib -fuse-ld=lld \
    -Wl,--no-undefined -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-s \
    "$SMOKE" -L"$SYSROOT/usr/local/lib" -Wl,-rpath-link,"$SYSROOT/usr/local/lib" -Wl,-l:libsmbclient.so.0 \
    "$COMPILER_BUILTINS" "$BUILD_DIR/libm.so.6" "$BUILD_DIR/libc.so.6" -o "$BUILD_TREE/smoke.so"

[[ "$(pkg-config --modversion smbclient)" == "$VERSION" ]] || fail 'smbclient pkg-config version verification failed'
if [[ "$(pkg-config --libs --static smbclient)" == *'-lstdc++'* || "$(pkg-config --libs --static smbclient)" == *'-ldl'* || "$(pkg-config --libs --static smbclient)" == *'-lrt'* || "$(pkg-config --libs --static smbclient)" == *'/usr/lib/'* ]]; then
    fail 'smbclient pkg-config metadata is not self-contained'
fi
printf '[DONE] Upstream Samba libsmbclient %s x86_64 with %s private libraries: %s\n' \
    "$VERSION" "$(find "$SYSROOT/usr/local/lib" -maxdepth 1 -type f -name 'lib*-private-samba.so*' | wc -l)" "$LIBRARY"

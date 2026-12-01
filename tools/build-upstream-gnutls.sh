#!/usr/bin/env bash
# Cross-build static -fPIC GMP, Nettle, and GnuTLS 3.8.9 for akaOS x86_64.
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
LLVM_RESOURCE_DIR="${AKAOS_LLVM_RESOURCE_DIR:-/usr/lib/llvm-21/lib/clang/21/include}"
JOBS="${AKAOS_GNUTLS_BUILD_JOBS:-4}"
CC_WRAPPER="$ROOT_DIR/tools/akaos-cc-x86_64.sh"
COMPILER_BUILTINS="$BUILD_DIR/cxx-runtime/llvm-21.1.8/x86_64/libakaos-compiler-builtins.a"

GMP_VERSION=6.3.0
GMP_SHA256=a3c2b80201b89e68616f4ad30bc66aee4927c3ce50e33929ca819d5c43538898
GMP_URL="https://ftpmirror.gnu.org/gnu/gmp/gmp-$GMP_VERSION.tar.xz"

NETTLE_VERSION=3.10.1
NETTLE_SHA256=b0fcdd7fc0cdea6e80dcf1dd85ba794af0d5b4a57e26397eee3bc193272d9132
NETTLE_URL="https://ftpmirror.gnu.org/gnu/nettle/nettle-$NETTLE_VERSION.tar.gz"

GNUTLS_VERSION=3.8.9
GNUTLS_SHA256=69e113d802d1670c4d5ac1b99040b1f2d5c7c05daec5003813c049b5184820ed
GNUTLS_URL="https://www.gnupg.org/ftp/gcrypt/gnutls/v3.8/gnutls-$GNUTLS_VERSION.tar.xz"

WORKROOT="${AKAOS_GNUTLS_WORKROOT:-$HOME/.cache/akaos/gnutls-$GNUTLS_VERSION/x86_64-akaos}"
GMP_SRC="$WORKROOT/src/gmp-$GMP_VERSION"
NETTLE_SRC="$WORKROOT/src/nettle-$NETTLE_VERSION"
GNUTLS_SRC="$WORKROOT/src/gnutls-$GNUTLS_VERSION"
GMP_BLD="$WORKROOT/build/gmp"
NETTLE_BLD="$WORKROOT/build/nettle"
GNUTLS_BLD="$WORKROOT/build/gnutls"

fail() { printf '[gnutls] %s\n' "$*" >&2; exit 1; }
fail_log() {
    local log="$1" label="$2"
    printf '[gnutls] %s failed; see %s\n' "$label" "$log" >&2
    tail -n 120 "$log" >&2 || true
    exit 1
}

for tool in curl sha256sum tar make clang ld.lld llvm-ar llvm-ranlib llvm-nm llvm-readelf pkg-config install; do
    command -v "$tool" >/dev/null 2>&1 || fail "missing build tool: $tool"
done
for req in "$CC_WRAPPER" "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6" \
    "$BUILD_DIR/user-dynamic-crt0.o" "$ROOT_DIR/userspace/linker/user-dynamic.ld" "$COMPILER_BUILTINS"; do
    [[ -f "$req" ]] || fail "missing prerequisite: $req"
done

mkdir -p "$SOURCE_ROOT" "$WORKROOT/src" "$GMP_BLD" "$NETTLE_BLD" "$GNUTLS_BLD" "$SYSROOT/usr/local/lib/pkgconfig" "$SYSROOT/usr/local/include"

fetch_extract() {
    local arc="$1" url="$2" sha="$3" dst="$4" marker="$5"
    if [[ ! -s "$arc" ]]; then
        curl -fL --retry 3 --max-time 300 "$url" -o "$arc.part"
        mv "$arc.part" "$arc"
    fi
    printf '%s  %s\n' "$sha" "$arc" | sha256sum -c - >/dev/null || fail "checksum mismatch for $arc"
    if [[ ! -f "$dst/$marker" ]]; then
        rm -rf "$dst" && mkdir -p "$dst"
        tar -xf "$arc" -C "$dst" --strip-components=1
    fi
}

fetch_extract "$SOURCE_ROOT/gmp-$GMP_VERSION.tar.xz" "$GMP_URL" "$GMP_SHA256" "$GMP_SRC" configure
fetch_extract "$SOURCE_ROOT/nettle-$NETTLE_VERSION.tar.gz" "$NETTLE_URL" "$NETTLE_SHA256" "$NETTLE_SRC" configure
fetch_extract "$SOURCE_ROOT/gnutls-$GNUTLS_VERSION.tar.xz" "$GNUTLS_URL" "$GNUTLS_SHA256" "$GNUTLS_SRC" configure

GNUTLS_CC_WRAPPER="$WORKROOT/akaos-gnutls-cc-wrapper.sh"
python3 - "$CC_WRAPPER" "$GNUTLS_CC_WRAPPER" "$ROOT_DIR" <<'PY'
import pathlib, sys
src, dst, root = pathlib.Path(sys.argv[1]).read_text(), pathlib.Path(sys.argv[2]), sys.argv[3]
src = src.replace('ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"', f'ROOT_DIR="{root}"')
src = src.replace('-I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include"', '-isystem "$ROOT_DIR/sdk/include" -isystem "$ROOT_DIR/userspace/libc/include"')
dst.write_text(src)
PY
chmod +x "$GNUTLS_CC_WRAPPER"

CONFIGURE_CC="$WORKROOT/akaos-autoconf-cc.sh"
cat >"$CONFIGURE_CC" <<EOF
#!/usr/bin/env bash
set -euo pipefail
compile_only=0
shared_link=0
for arg in "\$@"; do
    case "\$arg" in
        -c|-E|-S|-M|-MM|--version|-dumpversion|-v|-V|-qversion) compile_only=1 ;;
        -shared) shared_link=1 ;;
    esac
done
if (( compile_only || shared_link )); then
    exec "$GNUTLS_CC_WRAPPER" "\$@"
fi
exec "$GNUTLS_CC_WRAPPER" -nostdlib -pie \\
    -Wl,--dynamic-linker=/lib/ld-akaos.so -T "$ROOT_DIR/userspace/linker/user-dynamic.ld" \\
    "$BUILD_DIR/user-dynamic-crt0.o" "\$@" \\
    -Wl,--no-as-needed "$COMPILER_BUILTINS" "$BUILD_DIR/libm.so.6" "$BUILD_DIR/libc.so.6" -Wl,--as-needed
EOF
chmod +x "$CONFIGURE_CC"

PRIVATE_LIB_DIR="$WORKROOT/target-libs"
mkdir -p "$PRIVATE_LIB_DIR"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/libc.so"
ln -sfn "$BUILD_DIR/libm.so.6" "$PRIVATE_LIB_DIR/libm.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/libpthread.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/libdl.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/librt.so"

COMMON_CFLAGS="-Os -g0 -ffunction-sections -fdata-sections -ffreestanding -fno-builtin -fno-strict-aliasing -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC -mno-red-zone -mcmodel=small -nostdinc -idirafter $LLVM_RESOURCE_DIR -D__AKAOS__ -D__linux__ -D_GNU_SOURCE -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE -isystem $ROOT_DIR/sdk/include -isystem $ROOT_DIR/userspace/libc/include -isystem $SYSROOT/usr/local/include -isystem $SYSROOT/usr/include -ffile-prefix-map=$ROOT_DIR=/akaos"
COMMON_LDFLAGS="-nostdlib -fuse-ld=lld -Wl,--no-undefined -Wl,--gc-sections -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-z,max-page-size=0x1000 -Wl,-s -Wl,--strip-all -L$PRIVATE_LIB_DIR -L$SYSROOT/usr/local/lib -L$SYSROOT/usr/lib -L$BUILD_DIR -Wl,--no-as-needed $BUILD_DIR/libm.so.6 $BUILD_DIR/libc.so.6 -Wl,--as-needed"
export PKG_CONFIG_LIBDIR="$SYSROOT/usr/local/lib/pkgconfig:$SYSROOT/usr/local/share/pkgconfig:$SYSROOT/usr/lib/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$SYSROOT"

SCRIPT_SHA="v1"

# 1. GMP
GMP_STAMP="$WORKROOT/.gmp-$GMP_VERSION-$SCRIPT_SHA"
if [[ ! -f "$GMP_STAMP" || ! -f "$SYSROOT/usr/local/lib/libgmp.a" ]]; then
    printf '[gnutls] Building static -fPIC GMP %s\n' "$GMP_VERSION"
    rm -rf "$GMP_BLD" && mkdir -p "$GMP_BLD"
    (
        cd "$GMP_BLD"
        env CC="$CONFIGURE_CC" CC_FOR_BUILD=gcc AR=llvm-ar RANLIB=llvm-ranlib \
            CFLAGS="$COMMON_CFLAGS -std=gnu17" LDFLAGS="$COMMON_LDFLAGS" \
            "$GMP_SRC/configure" --build=x86_64-pc-linux-gnu --host=x86_64-akaos-linux-gnu \
            --prefix=/usr/local --libdir=/usr/local/lib --includedir=/usr/local/include \
            --enable-static --disable-shared --with-pic --disable-assembly
    ) >"$GMP_BLD/configure.log" 2>&1 || fail_log "$GMP_BLD/configure.log" 'GMP configuration'
    make -C "$GMP_BLD" -j "$JOBS" >"$GMP_BLD/build.log" 2>&1 || fail_log "$GMP_BLD/build.log" 'GMP compilation'
    make -C "$GMP_BLD" install DESTDIR="$SYSROOT" >"$GMP_BLD/install.log" 2>&1 || fail_log "$GMP_BLD/install.log" 'GMP install'
    touch "$GMP_STAMP"
fi

# 2. Nettle
NETTLE_STAMP="$WORKROOT/.nettle-$NETTLE_VERSION-$SCRIPT_SHA"
if [[ ! -f "$NETTLE_STAMP" || ! -f "$SYSROOT/usr/local/lib/libnettle.a" || ! -f "$SYSROOT/usr/local/lib/libhogweed.a" ]]; then
    printf '[gnutls] Building static -fPIC Nettle %s\n' "$NETTLE_VERSION"
    rm -rf "$NETTLE_BLD" && mkdir -p "$NETTLE_BLD"
    (
        cd "$NETTLE_BLD"
        env CC="$CONFIGURE_CC" CC_FOR_BUILD=gcc AR=llvm-ar RANLIB=llvm-ranlib \
            CFLAGS="$COMMON_CFLAGS" LDFLAGS="$COMMON_LDFLAGS" \
            "$NETTLE_SRC/configure" --build=x86_64-pc-linux-gnu --host=x86_64-akaos-linux-gnu \
            --prefix=/usr/local --libdir=/usr/local/lib --includedir=/usr/local/include \
            --enable-static --disable-shared --enable-pic --disable-assembler \
            --disable-documentation --disable-openssl --disable-mini-gmp
    ) >"$NETTLE_BLD/configure.log" 2>&1 || fail_log "$NETTLE_BLD/configure.log" 'Nettle configuration'
    make -C "$NETTLE_BLD" -j "$JOBS" SUBDIRS= >"$NETTLE_BLD/build.log" 2>&1 || fail_log "$NETTLE_BLD/build.log" 'Nettle compilation'
    make -C "$NETTLE_BLD" install-headers install-static install-pkgconfig SUBDIRS= DESTDIR="$SYSROOT" >"$NETTLE_BLD/install.log" 2>&1 || fail_log "$NETTLE_BLD/install.log" 'Nettle install'
    touch "$NETTLE_STAMP"
fi

# 3. GnuTLS
GNUTLS_STAMP="$WORKROOT/.gnutls-$GNUTLS_VERSION-$SCRIPT_SHA"
if [[ ! -f "$GNUTLS_STAMP" || ! -f "$SYSROOT/usr/local/lib/libgnutls.a" ]]; then
    printf '[gnutls] Building static -fPIC GnuTLS %s\n' "$GNUTLS_VERSION"
    rm -rf "$GNUTLS_BLD" && mkdir -p "$GNUTLS_BLD"
    (
        cd "$GNUTLS_BLD"
        env CC="$CONFIGURE_CC" AR=llvm-ar RANLIB=llvm-ranlib \
            CFLAGS="$COMMON_CFLAGS" LDFLAGS="$COMMON_LDFLAGS" \
            HOGWEED_CFLAGS="-I$SYSROOT/usr/local/include" \
            HOGWEED_LIBS="-L$SYSROOT/usr/local/lib -lhogweed -lgmp" \
            NETTLE_CFLAGS="-I$SYSROOT/usr/local/include" \
            NETTLE_LIBS="-L$SYSROOT/usr/local/lib -lnettle" \
            GMP_CFLAGS="-I$SYSROOT/usr/local/include" \
            GMP_LIBS="-L$SYSROOT/usr/local/lib -lgmp" \
            LIBZ_CFLAGS="-I$SYSROOT/usr/include" \
            LIBZ_LIBS="-L$SYSROOT/usr/lib -lz" \
            ac_cv_func_getentropy=yes \
            ac_cv_func_malloc_0_nonnull=yes ac_cv_func_realloc_0_nonnull=yes \
            gl_cv_func_malloc_0_nonnull=yes gl_cv_func_realloc_0_nonnull=yes \
            gl_cv_func_malloc_posix=yes gl_cv_func_realloc_posix=yes \
            "$GNUTLS_SRC/configure" --build=x86_64-pc-linux-gnu --host=x86_64-akaos-linux-gnu \
            --prefix=/usr/local --libdir=/usr/local/lib --includedir=/usr/local/include \
            --enable-static --disable-shared --with-pic \
            --with-included-libtasn1 --with-included-unistring \
            --without-p11-kit --without-idn --without-tpm --without-tpm2 \
            --without-zstd --without-brotli \
            --disable-tools --disable-doc --disable-tests --disable-cxx \
            --disable-guile --disable-nls --disable-libdane \
            --disable-openssl-compatibility --disable-hardware-acceleration \
            --disable-ktls --disable-non-suiteb-curves
    ) >"$GNUTLS_BLD/configure.log" 2>&1 || fail_log "$GNUTLS_BLD/configure.log" 'GnuTLS configuration'
    make -C "$GNUTLS_BLD/gl" -j "$JOBS" >"$GNUTLS_BLD/build.log" 2>&1 || fail_log "$GNUTLS_BLD/build.log" 'GnuTLS gl compilation'
    make -C "$GNUTLS_BLD/lib" -j "$JOBS" >>"$GNUTLS_BLD/build.log" 2>&1 || fail_log "$GNUTLS_BLD/build.log" 'GnuTLS compilation'
    make -C "$GNUTLS_BLD/lib" install DESTDIR="$SYSROOT" >"$GNUTLS_BLD/install.log" 2>&1 || fail_log "$GNUTLS_BLD/install.log" 'GnuTLS install'
    touch "$GNUTLS_STAMP"
fi

# Ensure gnutls.pc cleanly resolves static dependency closure without host flags
cat >"$SYSROOT/usr/local/lib/pkgconfig/gnutls.pc" <<'EOF'
prefix=/usr/local
exec_prefix=${prefix}
libdir=${prefix}/lib
includedir=${prefix}/include

Name: GnuTLS
Description: Transport Security Layer implementation for the GNU system
Version: @GNUTLS_VERSION@
Libs: -L${libdir} -lgnutls -lhogweed -lnettle -lgmp -lz
Libs.private: -lgnutls -lhogweed -lnettle -lgmp -lz
Cflags: -I${includedir}
EOF
sed -i "s|@GNUTLS_VERSION@|$GNUTLS_VERSION|g" "$SYSROOT/usr/local/lib/pkgconfig/gnutls.pc"

for lib in libgmp.a libnettle.a libhogweed.a libgnutls.a; do
    [[ -f "$SYSROOT/usr/local/lib/$lib" ]] || fail "missing static library: $SYSROOT/usr/local/lib/$lib"
done
syms="$(llvm-nm --defined-only "$SYSROOT/usr/local/lib/libgnutls.a")"
grep -Fq ' gnutls_aead_cipher_encryptv2' <<<"$syms" || fail 'libgnutls.a lacks gnutls_aead_cipher_encryptv2'
grep -Fq ' gnutls_hmac_init' <<<"$syms" || fail 'libgnutls.a lacks gnutls_hmac_init'
[[ "$(pkg-config --modversion gnutls)" == "$GNUTLS_VERSION" ]] || fail 'gnutls pkg-config version mismatch'
printf '[PASS] Static -fPIC GnuTLS %s (GMP %s + Nettle %s) installed in %s/usr/local\n' \
    "$GNUTLS_VERSION" "$GMP_VERSION" "$NETTLE_VERSION" "$SYSROOT"

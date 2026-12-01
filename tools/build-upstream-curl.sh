#!/usr/bin/env bash
# Cross-build HTTP/HTTPS libcurl and its pinned mbedTLS dependency for akaOS.
set -euo pipefail

unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH
unset PKG_CONFIG_PATH PKG_CONFIG_LIBDIR PKG_CONFIG_SYSROOT_DIR
unset CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS LIBS AR RANLIB LD STRIP
export LC_ALL=C TZ=UTC PYTHONDONTWRITEBYTECODE=1
export SOURCE_DATE_EPOCH=1792683981 ZERO_AR_DATE=1

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
GRAPHICS_SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
CURL_VERSION="8.13.0"
CURL_SHA256="4a093979a3c2d02de2fbc00549a32771007f2e78032c6faa5ecd2f7a9e152025"
CURL_URL="https://curl.se/download/curl-$CURL_VERSION.tar.xz"
MBEDTLS_VERSION="3.6.4"
MBEDTLS_SHA256="ec35b18a6c593cf98c3e30db8b98ff93e8940a8c4e690e66b41dfc011d678110"
MBEDTLS_URL="https://github.com/Mbed-TLS/mbedtls/releases/download/mbedtls-$MBEDTLS_VERSION/mbedtls-$MBEDTLS_VERSION.tar.bz2"
WORKROOT="${AKAOS_CURL_WORKROOT:-$HOME/.cache/akaos/curl-$CURL_VERSION/x86_64-akaos}"
CURL_ARCHIVE="${AKAOS_CURL_ARCHIVE:-$WORKROOT/src/curl-$CURL_VERSION.tar.xz}"
MBEDTLS_ARCHIVE="${AKAOS_MBEDTLS_ARCHIVE:-$WORKROOT/src/mbedtls-$MBEDTLS_VERSION.tar.bz2}"
CURL_SOURCE="$WORKROOT/source/curl-$CURL_VERSION"
MBEDTLS_SOURCE="$WORKROOT/source/mbedtls-$MBEDTLS_VERSION"
CURL_BUILD="$WORKROOT/curl-build"
MBEDTLS_BUILD="$WORKROOT/mbedtls-build"
MBEDTLS_PREFIX="$WORKROOT/mbedtls-install"
STAGE="$WORKROOT/stage"
LOG_DIR="$WORKROOT/logs"
CC_WRAPPER="$ROOT_DIR/tools/akaos-cc-x86_64.sh"
COMPILER_BUILTINS="$BUILD_DIR/cxx-runtime/llvm-21.1.8/x86_64/libakaos-compiler-builtins.a"
CURL_PATCH_FILE="$ROOT_DIR/tools/curl-akaos.patch"
MBEDTLS_PATCH_FILE="$ROOT_DIR/tools/mbedtls-akaos.patch"
JOBS="${AKAOS_CURL_BUILD_JOBS:-4}"
LLVM_RESOURCE_DIR="${AKAOS_LLVM_RESOURCE_DIR:-/usr/lib/llvm-21/lib/clang/21/include}"
CA_BUNDLE_SOURCE="${AKAOS_CURL_CA_BUNDLE:-/etc/ssl/certs/ca-certificates.crt}"
CA_BUNDLE_SHA256="${AKAOS_CURL_CA_BUNDLE_SHA256:-a9bdea6ecf3eea678a2a25ec45b6167abd5fe18c2caef26380186bceff2a5fdd}"
CA_BUNDLE_TARGET="/usr/local/share/curl/ca-bundle.crt"

fail_log() {
    local log="$1"
    echo "libcurl build failed; see $log" >&2
    tail -n 80 "$log" >&2
    exit 1
}

fetch_archive() {
    local archive="$1" url="$2" checksum="$3"
    mkdir -p "$(dirname "$archive")"
    if [[ ! -s "$archive" ]]; then
        echo "[curl] fetching $(basename "$archive")"
        curl -fL --retry 3 --connect-timeout 30 --max-time 600 \
            -o "$archive.part" "$url" || {
            echo "[curl] download failed: $url" >&2
            exit 1
        }
        mv "$archive.part" "$archive"
    fi
    printf '%s  %s\n' "$checksum" "$archive" | sha256sum -c -
}

prepare_source() {
    local archive="$1" source_dir="$2" top_directory="$3" stamp="$4" patch_file="$5"
    local patch_sha=none
    if [[ -f "$patch_file" ]]; then
        patch_sha="$(sha256sum "$patch_file" | cut -d' ' -f1)"
    fi
    stamp="$stamp-$patch_sha"
    if [[ ! -f "$source_dir/CMakeLists.txt" || ! -f "$stamp" ]]; then
        echo "[curl] extracting $(basename "$archive")" >&2
        rm -rf "$source_dir"
        mkdir -p "$source_dir"
        tar -xf "$archive" -C "$source_dir" --strip-components=1
        : >"$stamp"
    fi
    if [[ -f "$patch_file" ]]; then
        if (cd "$source_dir" && patch --dry-run --fuzz=0 --reverse -p1 < "$patch_file") >/dev/null 2>&1; then
            echo "[curl] $(basename "$source_dir") akaOS patch already applied" >&2
        elif (cd "$source_dir" && patch --dry-run --fuzz=0 -p1 < "$patch_file") >/dev/null 2>&1; then
            (cd "$source_dir" && patch --no-backup-if-mismatch --fuzz=0 -p1 < "$patch_file") >&2
        else
            echo "[curl] $(basename "$source_dir") does not match $(basename "$patch_file"); remove $WORKROOT/source and retry" >&2
            (cd "$source_dir" && patch --dry-run --fuzz=0 -p1 < "$patch_file") >&2 || true
            exit 1
        fi
    fi
    printf '%s\n' "$patch_sha"
}

for command_name in curl sha256sum tar cmake patch perl clang llvm-ar llvm-ranlib \
    llvm-strip llvm-readelf llvm-nm pkg-config install sed grep find; do
    if ! command -v "$command_name" >/dev/null 2>&1; then
        echo "Missing libcurl build tool: $command_name" >&2
        echo "On Ubuntu: sudo apt install curl coreutils tar cmake patch perl clang lld llvm pkg-config" >&2
        exit 2
    fi
done
if [[ ! "$JOBS" =~ ^[1-9][0-9]*$ ]]; then
    echo "AKAOS_CURL_BUILD_JOBS must be a positive integer" >&2
    exit 2
fi
for required_file in "$CC_WRAPPER" "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6" \
    "$GRAPHICS_SYSROOT/usr/local/include/zlib.h" \
    "$GRAPHICS_SYSROOT/usr/local/lib/libz.so" "$COMPILER_BUILTINS" \
    "$LLVM_RESOURCE_DIR/stddef.h"; do
    if [[ ! -f "$required_file" ]]; then
        echo "Missing akaOS libcurl prerequisite: $required_file" >&2
        exit 2
    fi
done
if [[ ! -s "$CA_BUNDLE_SOURCE" ]]; then
    echo "Missing CA bundle: $CA_BUNDLE_SOURCE" >&2
    echo "Install ca-certificates or set AKAOS_CURL_CA_BUNDLE and AKAOS_CURL_CA_BUNDLE_SHA256." >&2
    exit 2
fi
actual_ca_sha="$(sha256sum "$CA_BUNDLE_SOURCE" | cut -d' ' -f1)"
if [[ "$actual_ca_sha" != "$CA_BUNDLE_SHA256" ]]; then
    echo "CA bundle checksum mismatch: expected $CA_BUNDLE_SHA256, got $actual_ca_sha" >&2
    exit 1
fi

mkdir -p "$WORKROOT/source" "$CURL_BUILD" "$MBEDTLS_BUILD" "$STAGE" "$LOG_DIR"
LINK_WRAPPER="$WORKROOT/akaos-cc-x86_64-link.sh"
export AKAOS_CC_WRAPPER="$CC_WRAPPER"
cat >"$LINK_WRAPPER" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
compile_mode=0
has_source=0
shared_link=0
for arg in "$@"; do
    case "$arg" in
        -c|-E|-S|-M|-MM) compile_mode=1 ;;
        -shared) shared_link=1 ;;
        *.c|*.cc|*.cpp|*.cxx|*.C|*.m|*.mm|*.S|*.s) has_source=1 ;;
    esac
done
if (( compile_mode || has_source )); then
    exec "$AKAOS_CC_WRAPPER" "$@"
fi
args=()
for arg in "$@"; do
    case "$arg" in
        -Wl,--gc-sections)
            # CMake's cross type-size probes embed their result in a data
            # section and have no target _start; keep that section for probes.
            if (( shared_link )); then args+=("$arg"); fi
            ;;
        -Wl,*)
            IFS=',' read -r -a pieces <<<"${arg#-Wl,}"
            for piece in "${pieces[@]}"; do
                [[ -n "$piece" ]] && args+=("-Wl,$piece")
            done
            ;;
        *) args+=("$arg") ;;
    esac
done
exec "$AKAOS_CC_WRAPPER" "${args[@]}"
EOF
chmod +x "$LINK_WRAPPER"
fetch_archive "$CURL_ARCHIVE" "$CURL_URL" "$CURL_SHA256"
fetch_archive "$MBEDTLS_ARCHIVE" "$MBEDTLS_URL" "$MBEDTLS_SHA256"
CURL_PATCH_SHA256="$(prepare_source "$CURL_ARCHIVE" "$CURL_SOURCE" "curl-$CURL_VERSION" \
    "$WORKROOT/source/.curl-$CURL_SHA256" "$CURL_PATCH_FILE")"
MBEDTLS_PATCH_SHA256="$(prepare_source "$MBEDTLS_ARCHIVE" "$MBEDTLS_SOURCE" "mbedtls-$MBEDTLS_VERSION" \
    "$WORKROOT/source/.mbedtls-$MBEDTLS_SHA256" "$MBEDTLS_PATCH_FILE")"

COMMON_CFLAGS=(
    -O2 -g0 -ffunction-sections -fdata-sections
    -fstack-protector-strong -fPIC -D_FORTIFY_SOURCE=2
    -fno-strict-aliasing
    -ffile-prefix-map="$ROOT_DIR"=/akaos
    -ffile-prefix-map="$WORKROOT"=/akaos-curl-build
)
COMMON_LDFLAGS=(
    -nostdlib -fuse-ld=lld
    -Wl,--no-undefined -Wl,--gc-sections
    -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack
    -Wl,-s -Wl,--strip-all
    -L"$GRAPHICS_SYSROOT/usr/local/lib" -L"$BUILD_DIR"
    -Wl,--no-as-needed "$BUILD_DIR/libm.so.6" "$BUILD_DIR/libc.so.6" -Wl,--as-needed
)

SCRIPT_SHA256="$(sha256sum "${BASH_SOURCE[0]}" | cut -d' ' -f1)"
WRAPPER_SHA256="$(sha256sum "$CC_WRAPPER" | cut -d' ' -f1)"
LINK_WRAPPER_SHA256="$(sha256sum "$LINK_WRAPPER" | cut -d' ' -f1)"
MBEDTLS_SIGNATURE="$MBEDTLS_SHA256:$MBEDTLS_PATCH_SHA256:$SCRIPT_SHA256:$WRAPPER_SHA256:$LINK_WRAPPER_SHA256"
MBEDTLS_SIGNATURE_SHA256="$(printf '%s' "$MBEDTLS_SIGNATURE" | sha256sum | cut -d' ' -f1)"
MBEDTLS_STAMP="$MBEDTLS_BUILD/.akaos-target-$MBEDTLS_SIGNATURE_SHA256"
if [[ ! -f "$MBEDTLS_BUILD/CMakeCache.txt" || ! -f "$MBEDTLS_STAMP" ]]; then
    echo "[curl] configuring mbedTLS $MBEDTLS_VERSION for akaOS x86_64"
    rm -rf "$MBEDTLS_BUILD" "$MBEDTLS_PREFIX"
    mkdir -p "$MBEDTLS_BUILD"
    cmake -S "$MBEDTLS_SOURCE" -B "$MBEDTLS_BUILD" \
        -DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSTEM_PROCESSOR=x86_64 \
        -DCMAKE_C_COMPILER="$LINK_WRAPPER" \
        -DCMAKE_AR="$(command -v llvm-ar)" -DCMAKE_RANLIB="$(command -v llvm-ranlib)" \
        -DCMAKE_TRY_COMPILE_TARGET_TYPE=EXECUTABLE \
        -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_STANDARD=99 -DCMAKE_C_EXTENSIONS=ON \
        -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
        -DCMAKE_INSTALL_PREFIX="$MBEDTLS_PREFIX" -DCMAKE_INSTALL_LIBDIR=lib \
        -DCMAKE_C_STANDARD_LIBRARIES= \
        "-DCMAKE_C_FLAGS=${COMMON_CFLAGS[*]} -D__AKAOS__ -D_REENTRANT" \
        "-DCMAKE_EXE_LINKER_FLAGS=${COMMON_LDFLAGS[*]}" \
        "-DCMAKE_SHARED_LINKER_FLAGS=${COMMON_LDFLAGS[*]}" \
        -DCMAKE_FIND_ROOT_PATH="$GRAPHICS_SYSROOT" \
        -DCMAKE_FIND_ROOT_PATH_MODE_PROGRAM=NEVER \
        -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY \
        -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY \
        -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=ONLY \
        -DBUILD_SHARED_LIBS=OFF -DENABLE_PROGRAMS=OFF -DENABLE_TESTING=OFF \
        -DGEN_FILES=OFF -DMBEDTLS_FATAL_WARNINGS=OFF \
        -DDISABLE_PACKAGE_CONFIG_AND_INSTALL=OFF \
        >"$LOG_DIR/mbedtls-configure.log" 2>&1 || fail_log "$LOG_DIR/mbedtls-configure.log"
    touch "$MBEDTLS_STAMP"
fi
echo "[curl] building static target mbedTLS $MBEDTLS_VERSION libraries"
cmake --build "$MBEDTLS_BUILD" --parallel "$JOBS" >"$LOG_DIR/mbedtls-build.log" 2>&1 || fail_log "$LOG_DIR/mbedtls-build.log"
cmake --install "$MBEDTLS_BUILD" >"$LOG_DIR/mbedtls-install.log" 2>&1 || fail_log "$LOG_DIR/mbedtls-install.log"

# Publish the static TLS development files as well, so libcurl's generated
# Requires.private metadata remains usable by fully static akaOS consumers.
mkdir -p "$STAGE/usr/local/include" "$STAGE/usr/local/lib/pkgconfig"
cp -a "$MBEDTLS_PREFIX/include/." "$STAGE/usr/local/include/"
cp -a "$MBEDTLS_PREFIX/lib/." "$STAGE/usr/local/lib/"
cp -a "$MBEDTLS_PREFIX/lib/pkgconfig/." "$STAGE/usr/local/lib/pkgconfig/"
while IFS= read -r descriptor; do
    sed -i "s|^prefix=$MBEDTLS_PREFIX$|prefix=/usr/local|" "$descriptor"
done < <(find "$STAGE/usr/local/lib/pkgconfig" -name '*.pc' -type f)

CURL_SIGNATURE="$CURL_SHA256:$CURL_PATCH_SHA256:$MBEDTLS_SIGNATURE:$SCRIPT_SHA256:$WRAPPER_SHA256"
CURL_SIGNATURE_SHA256="$(printf '%s' "$CURL_SIGNATURE" | sha256sum | cut -d' ' -f1)"
CURL_STAMP="$CURL_BUILD/.akaos-target-$CURL_SIGNATURE_SHA256"
if [[ ! -f "$CURL_BUILD/CMakeCache.txt" || ! -f "$CURL_STAMP" ]]; then
    echo "[curl] configuring libcurl $CURL_VERSION for akaOS x86_64"
    rm -rf "$CURL_BUILD"
    mkdir -p "$CURL_BUILD"
    (
        cd "$CURL_BUILD"
        env \
            PKG_CONFIG_PATH= \
            PKG_CONFIG_LIBDIR="$MBEDTLS_PREFIX/lib/pkgconfig:$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig:$GRAPHICS_SYSROOT/usr/local/share/pkgconfig:$GRAPHICS_SYSROOT/usr/lib/pkgconfig" \
            PKG_CONFIG_SYSROOT_DIR= \
            cmake -S "$CURL_SOURCE" -B "$CURL_BUILD" \
                -DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSTEM_PROCESSOR=x86_64 \
                -DCMAKE_C_COMPILER="$LINK_WRAPPER" \
                -DCMAKE_AR="$(command -v llvm-ar)" -DCMAKE_RANLIB="$(command -v llvm-ranlib)" \
                -DCMAKE_TRY_COMPILE_TARGET_TYPE=EXECUTABLE \
                -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_STANDARD=99 -DCMAKE_C_EXTENSIONS=ON \
                -DCMAKE_INSTALL_PREFIX=/usr/local -DCMAKE_INSTALL_LIBDIR=lib \
                "-DCMAKE_C_STANDARD_LIBRARIES=$COMPILER_BUILTINS" \
                "-DCMAKE_C_FLAGS=${COMMON_CFLAGS[*]} -D__AKAOS__ -D_REENTRANT" \
                "-DCMAKE_EXE_LINKER_FLAGS=${COMMON_LDFLAGS[*]}" \
                "-DCMAKE_SHARED_LINKER_FLAGS=${COMMON_LDFLAGS[*]}" \
                -DCMAKE_FIND_ROOT_PATH="$GRAPHICS_SYSROOT;$MBEDTLS_PREFIX" \
                -DCMAKE_FIND_ROOT_PATH_MODE_PROGRAM=NEVER \
                -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY \
                -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY \
                -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=ONLY \
                -DCMAKE_SKIP_RPATH=ON \
                -DCMAKE_DISABLE_FIND_PACKAGE_OpenSSL=ON \
                -DCMAKE_DISABLE_FIND_PACKAGE_GnuTLS=ON \
                -DCMAKE_DISABLE_FIND_PACKAGE_BearSSL=ON \
                -DCMAKE_DISABLE_FIND_PACKAGE_wolfSSL=ON \
                -DCMAKE_DISABLE_FIND_PACKAGE_rustls=ON \
                -DCMAKE_DISABLE_FIND_PACKAGE_NGHTTP2=ON \
                -DCMAKE_DISABLE_FIND_PACKAGE_Brotli=ON \
                -DCMAKE_DISABLE_FIND_PACKAGE_Zstd=ON \
                -DCMAKE_DISABLE_FIND_PACKAGE_LibPSL=ON \
                -DCMAKE_DISABLE_FIND_PACKAGE_LibSSH2=ON \
                -DZLIB_INCLUDE_DIR="$GRAPHICS_SYSROOT/usr/local/include" \
                -DZLIB_LIBRARY="$GRAPHICS_SYSROOT/usr/local/lib/libz.so" \
                -DBUILD_CURL_EXE=OFF -DBUILD_SHARED_LIBS=ON -DBUILD_STATIC_LIBS=OFF \
                -DBUILD_TESTING=OFF -DBUILD_LIBCURL_DOCS=OFF -DBUILD_MISC_DOCS=OFF \
                -DENABLE_CURL_MANUAL=OFF -DHTTP_ONLY=ON -DENABLE_IPV6=OFF \
                -DENABLE_THREADED_RESOLVER=ON -DENABLE_ARES=OFF \
                -DCURL_ENABLE_SSL=ON -DCURL_USE_MBEDTLS=ON -DCURL_USE_OPENSSL=OFF \
                -DCURL_USE_GNUTLS=OFF -DCURL_USE_BEARSSL=OFF -DCURL_USE_WOLFSSL=OFF \
                -DCURL_USE_RUSTLS=OFF -DCURL_DEFAULT_SSL_BACKEND=mbedtls \
                -DCURL_USE_PKGCONFIG=ON -DCURL_ZLIB=ON -DCURL_BROTLI=OFF \
                -DCURL_ZSTD=OFF -DUSE_NGHTTP2=OFF -DCURL_USE_LIBPSL=OFF \
                -DCURL_USE_LIBSSH2=OFF -DCURL_USE_LIBSSH=OFF -DCURL_USE_WOLFSSH=OFF \
                -DCURL_USE_GSASL=OFF -DCURL_USE_GSSAPI=OFF \
                -DCURL_CA_BUNDLE="$CA_BUNDLE_TARGET" -DCURL_CA_PATH=none \
                -DCURL_CA_FALLBACK=OFF \
                -DCURL_DISABLE_DOH=ON -DCURL_DISABLE_HSTS=ON -DCURL_DISABLE_ALTSVC=ON \
                -DCURL_DISABLE_WEBSOCKETS=ON -DCURL_DISABLE_MQTT=ON \
                -DCURL_DISABLE_RTSP=ON -DCURL_DISABLE_SRP=ON \
                -DCURL_DISABLE_NTLM=ON -DCURL_DISABLE_NEGOTIATE_AUTH=ON \
                -DCURL_DISABLE_KERBEROS_AUTH=ON -DCURL_DISABLE_AWS=ON \
                -DCURL_DISABLE_SHUFFLE_DNS=ON
    ) >"$LOG_DIR/configure.log" 2>&1 || fail_log "$LOG_DIR/configure.log"
    touch "$CURL_STAMP"
fi

echo "[curl] building libcurl $CURL_VERSION"
cmake --build "$CURL_BUILD" --parallel "$JOBS" >"$LOG_DIR/build.log" 2>&1 || fail_log "$LOG_DIR/build.log"
echo "[curl] installing libcurl $CURL_VERSION into the private stage"
DESTDIR="$STAGE" cmake --install "$CURL_BUILD" >"$LOG_DIR/install.log" 2>&1 || fail_log "$LOG_DIR/install.log"
install -D -m 0644 "$CA_BUNDLE_SOURCE" "$STAGE$CA_BUNDLE_TARGET"

mkdir -p "$GRAPHICS_SYSROOT/usr/local"
for subtree in include lib share; do
    if [[ -d "$STAGE/usr/local/$subtree" ]]; then
        mkdir -p "$GRAPHICS_SYSROOT/usr/local/$subtree"
        cp -a "$STAGE/usr/local/$subtree/." "$GRAPHICS_SYSROOT/usr/local/$subtree/"
    fi
done

LIBCURL_LIB="$GRAPHICS_SYSROOT/usr/local/lib/libcurl.so.4"
header="$(llvm-readelf -hW "$LIBCURL_LIB")"
programs="$(llvm-readelf -lW "$LIBCURL_LIB")"
dynamic="$(llvm-readelf -dW "$LIBCURL_LIB")"
sections="$(llvm-readelf -SW "$LIBCURL_LIB")"
dynsyms="$(llvm-readelf --dyn-syms -W "$LIBCURL_LIB")"
needed="$(sed -n 's/.*Shared library: \[\(.*\)\]/\1/p' <<<"$dynamic")"
if ! grep -Eq 'Type:[[:space:]]+DYN' <<<"$header" || \
   ! grep -Eq 'Machine:[[:space:]]+Advanced Micro Devices X86-64' <<<"$header" || \
   ! grep -Fq 'Library soname: [libcurl.so.4]' <<<"$dynamic" || \
   ! grep -q 'GNU_RELRO' <<<"$programs" || \
   ! grep -Eq '\(BIND_NOW\)|\(FLAGS_1\).*[[:space:]]NOW([[:space:]]|$)' <<<"$dynamic" || \
   ! grep -Eq 'GNU_STACK.*[[:space:]]RW[[:space:]]+0x' <<<"$programs" || \
   grep -Eq '[[:space:]]\.symtab[[:space:]]' <<<"$sections" || \
   ! grep -q '__stack_chk_fail' <<<"$dynsyms"; then
    echo "[curl] libcurl output has an invalid ABI or lacks required ELF hardening" >&2
    exit 1
fi
if grep -Eq '\((RPATH|RUNPATH)\)|GLIBC_' <<<"$dynamic" || \
   grep -Eq '(^|/)(libstdc\+\+|libgcc_s|libpthread\.so\.0|libdl\.so\.2|librt\.so\.1|libssl|libcrypto|libmbed)' <<<"$needed" || \
   grep -Eq '^/' <<<"$needed"; then
    echo "[curl] libcurl contains a host runtime dependency or rpath: $needed" >&2
    exit 1
fi
echo "[PASS] libcurl.so.4: ELF64 x86_64, full RELRO/NOW, NX stack, stripped, stack protector"

for required_file in \
    "$GRAPHICS_SYSROOT/usr/local/include/curl/curl.h" \
    "$GRAPHICS_SYSROOT/usr/local/include/curl/easy.h" \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/libcurl.pc" \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/mbedtls.pc" \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/mbedx509.pc" \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/mbedcrypto.pc" \
    "$GRAPHICS_SYSROOT/usr/local/lib/libmbedtls.a" \
    "$GRAPHICS_SYSROOT/usr/local/lib/libmbedx509.a" \
    "$GRAPHICS_SYSROOT/usr/local/lib/libmbedcrypto.a" \
    "$GRAPHICS_SYSROOT$CA_BUNDLE_TARGET"; do
    if [[ ! -f "$required_file" ]]; then
        echo "[curl] install is missing $required_file" >&2
        exit 1
    fi
done
for required_macro in USE_MBEDTLS HAVE_GETADDRINFO HAVE_LIBZ; do
    if ! grep -Eq "^#define $required_macro[[:space:]]+1" "$CURL_BUILD/lib/curl_config.h"; then
        echo "[curl] configured build is missing $required_macro" >&2
        exit 1
    fi
done
if grep -Eq '^#define CURL_DISABLE_HTTP[[:space:]]+1' "$CURL_BUILD/lib/curl_config.h" || \
   ! grep -Eq '^#define CURL_DISABLE_FILE[[:space:]]+1' "$CURL_BUILD/lib/curl_config.h" || \
   ! grep -Fq "#define CURL_CA_BUNDLE \"$CA_BUNDLE_TARGET\"" "$CURL_BUILD/lib/curl_config.h"; then
    echo "[curl] HTTP/HTTPS-only or CA bundle configuration verification failed" >&2
    exit 1
fi
if ! grep -Fq "#define LIBCURL_VERSION \"$CURL_VERSION\"" \
    "$GRAPHICS_SYSROOT/usr/local/include/curl/curlver.h"; then
    echo "[curl] installed header version does not match $CURL_VERSION" >&2
    exit 1
fi

export PKG_CONFIG_LIBDIR="$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig:$GRAPHICS_SYSROOT/usr/local/share/pkgconfig:$GRAPHICS_SYSROOT/usr/lib/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$GRAPHICS_SYSROOT"
if [[ "$(pkg-config --modversion libcurl)" != "$CURL_VERSION" || \
      "$(pkg-config --modversion mbedtls)" != "$MBEDTLS_VERSION" ]]; then
    echo "[curl] pkg-config version verification failed" >&2
    exit 1
fi
CURL_CFLAGS="$(pkg-config --cflags libcurl)"
CURL_LIBS="$(pkg-config --libs libcurl)"
CURL_STATIC_LIBS="$(pkg-config --libs --static libcurl)"
if [[ "$CURL_CFLAGS" != *"$GRAPHICS_SYSROOT/usr/local/include"* || \
      "$CURL_LIBS" != *"-lcurl"* || "$CURL_STATIC_LIBS" != *"-lmbedtls"* || \
      "$CURL_STATIC_LIBS" != *"-lmbedx509"* || "$CURL_STATIC_LIBS" != *"-lmbedcrypto"* || \
      "$CURL_STATIC_LIBS" == *"$WORKROOT"* || "$CURL_STATIC_LIBS" == *libstdc++* ]]; then
    echo "[curl] pkg-config metadata is not self-contained: $CURL_CFLAGS $CURL_LIBS $CURL_STATIC_LIBS" >&2
    exit 1
fi

check_symbol() {
    local symbol="$1"
    if ! llvm-nm -D --defined-only "$LIBCURL_LIB" | grep -E "[[:space:]]${symbol}$" >/dev/null; then
        echo "[curl] libcurl does not export $symbol" >&2
        exit 1
    fi
}
for symbol in curl_global_init curl_easy_init curl_easy_setopt curl_easy_perform \
    curl_easy_getinfo curl_easy_cleanup curl_slist_append curl_slist_free_all \
    curl_easy_strerror curl_version_info; do
    check_symbol "$symbol"
done

echo "[DONE] Upstream libcurl $CURL_VERSION with mbedTLS $MBEDTLS_VERSION installed in $GRAPHICS_SYSROOT/usr/local"

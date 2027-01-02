#!/usr/bin/env bash
# Cross-build upstream libical, including its timezone database, for akaOS.
set -euo pipefail

unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH
unset PKG_CONFIG_PATH PKG_CONFIG_LIBDIR PKG_CONFIG_SYSROOT_DIR
unset CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS LIBS AR RANLIB LD STRIP
export LC_ALL=C TZ=UTC PYTHONDONTWRITEBYTECODE=1
export SOURCE_DATE_EPOCH=1792683981 ZERO_AR_DATE=1

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
GRAPHICS_SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
VERSION="3.0.20"
SHA256="e73de92f5a6ce84c1b00306446b290a2b08cdf0a80988eca0a2c9d5c3510b4c2"
URL="https://github.com/libical/libical/releases/download/v$VERSION/libical-$VERSION.tar.gz"
WORKROOT="${AKAOS_LIBICAL_WORKROOT:-$HOME/.cache/akaos/libical-$VERSION/x86_64-akaos}"
ARCHIVE="${AKAOS_LIBICAL_ARCHIVE:-$WORKROOT/src/libical-$VERSION.tar.gz}"
SOURCE_ROOT="$WORKROOT/source"
SOURCE_DIR="$SOURCE_ROOT/libical-$VERSION"
TARGET_BUILD="$WORKROOT/build"
STAGE="$WORKROOT/stage"
LOG_DIR="$WORKROOT/logs"
CC_WRAPPER="$ROOT_DIR/tools/akaos-cc-x86_64.sh"
PATCH_FILE="$ROOT_DIR/tools/libical-akaos.patch"
JOBS="${AKAOS_LIBICAL_BUILD_JOBS:-4}"
LLVM_RESOURCE_DIR="${AKAOS_LLVM_RESOURCE_DIR:-/usr/lib/llvm-21/lib/clang/21/include}"

fail_log() {
    local log="$1"
    echo "libical build failed; see $log" >&2
    tail -n 80 "$log" >&2
    exit 1
}

for command_name in curl sha256sum tar cmake patch perl clang llvm-ar llvm-ranlib \
    llvm-strip llvm-readelf llvm-nm pkg-config; do
    if ! command -v "$command_name" >/dev/null 2>&1; then
        echo "Missing libical build tool: $command_name" >&2
        echo "On Ubuntu: sudo apt install curl coreutils tar cmake patch perl clang lld llvm pkg-config" >&2
        exit 2
    fi
done
if [[ ! "$JOBS" =~ ^[1-9][0-9]*$ ]]; then
    echo "AKAOS_LIBICAL_BUILD_JOBS must be a positive integer" >&2
    exit 2
fi
for required_file in "$CC_WRAPPER" "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6" \
    "$LLVM_RESOURCE_DIR/stddef.h"; do
    if [[ ! -f "$required_file" ]]; then
        echo "Missing akaOS libical prerequisite: $required_file" >&2
        exit 2
    fi
done

mkdir -p "$SOURCE_ROOT" "$TARGET_BUILD" "$STAGE" "$LOG_DIR" "$(dirname "$ARCHIVE")"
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
if [[ ! -s "$ARCHIVE" ]]; then
    echo "[libical] fetching libical $VERSION"
    curl -fL --retry 3 --connect-timeout 30 --max-time 600 \
        -o "$ARCHIVE.part" "$URL" || {
        echo "[libical] download failed: $URL" >&2
        exit 1
    }
    mv "$ARCHIVE.part" "$ARCHIVE"
fi
printf '%s  %s\n' "$SHA256" "$ARCHIVE" | sha256sum -c -

PATCH_SHA256=none
if [[ -f "$PATCH_FILE" ]]; then
    PATCH_SHA256="$(sha256sum "$PATCH_FILE" | cut -d' ' -f1)"
fi
SOURCE_STAMP="$SOURCE_ROOT/.akaos-$SHA256-$PATCH_SHA256"
if [[ ! -f "$SOURCE_DIR/CMakeLists.txt" || ! -f "$SOURCE_STAMP" ]]; then
    echo "[libical] extracting libical $VERSION"
    rm -rf "$SOURCE_DIR"
    mkdir -p "$SOURCE_DIR"
    tar -xf "$ARCHIVE" -C "$SOURCE_DIR" --strip-components=1
    touch "$SOURCE_STAMP"
fi
if [[ -f "$PATCH_FILE" ]]; then
    if (cd "$SOURCE_DIR" && patch --dry-run --fuzz=0 --reverse -p1 < "$PATCH_FILE") >/dev/null 2>&1; then
        echo "[libical] akaOS patch already applied"
    elif (cd "$SOURCE_DIR" && patch --dry-run --fuzz=0 -p1 < "$PATCH_FILE") >/dev/null 2>&1; then
        (cd "$SOURCE_DIR" && patch --no-backup-if-mismatch --fuzz=0 -p1 < "$PATCH_FILE")
    else
        echo "[libical] source does not match tools/libical-akaos.patch; remove $SOURCE_ROOT and retry" >&2
        (cd "$SOURCE_DIR" && patch --dry-run --fuzz=0 -p1 < "$PATCH_FILE") >&2 || true
        exit 1
    fi
fi

COMMON_CFLAGS=(
    -O2 -g0 -ffunction-sections -fdata-sections
    -fstack-protector-strong -fPIC -D_FORTIFY_SOURCE=2
    -fno-strict-aliasing
    -ffile-prefix-map="$ROOT_DIR"=/akaos
    -ffile-prefix-map="$WORKROOT"=/akaos-libical-build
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
TARGET_SIGNATURE="$SHA256:$PATCH_SHA256:$SCRIPT_SHA256:$WRAPPER_SHA256:$LINK_WRAPPER_SHA256"
TARGET_SIGNATURE_SHA256="$(printf '%s' "$TARGET_SIGNATURE" | sha256sum | cut -d' ' -f1)"
TARGET_STAMP="$TARGET_BUILD/.akaos-target-$TARGET_SIGNATURE_SHA256"
CMAKE_ARGS=(
    -S "$SOURCE_DIR" -B "$TARGET_BUILD"
    -DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSTEM_PROCESSOR=x86_64
    -DCMAKE_C_COMPILER="$LINK_WRAPPER"
    -DCMAKE_AR="$(command -v llvm-ar)" -DCMAKE_RANLIB="$(command -v llvm-ranlib)"
    -DCMAKE_TRY_COMPILE_TARGET_TYPE=EXECUTABLE
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_STANDARD=99 -DCMAKE_C_EXTENSIONS=ON
    -DCMAKE_INSTALL_PREFIX=/usr/local -DCMAKE_INSTALL_LIBDIR=lib
    -DCMAKE_C_STANDARD_LIBRARIES=
    "-DCMAKE_C_FLAGS=${COMMON_CFLAGS[*]} -D__AKAOS__ -D_REENTRANT -I$GRAPHICS_SYSROOT/usr/local/include"
    "-DCMAKE_EXE_LINKER_FLAGS=${COMMON_LDFLAGS[*]}"
    "-DCMAKE_SHARED_LINKER_FLAGS=${COMMON_LDFLAGS[*]}"
    -DCMAKE_FIND_ROOT_PATH="$GRAPHICS_SYSROOT"
    -DCMAKE_FIND_ROOT_PATH_MODE_PROGRAM=NEVER
    -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY
    -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY
    -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=ONLY
    -DCMAKE_DISABLE_FIND_PACKAGE_ICU=ON
    -DCMAKE_DISABLE_FIND_PACKAGE_BerkeleyDB=ON
    -DCMAKE_DISABLE_FIND_PACKAGE_GLib=ON
    -DCMAKE_DISABLE_FIND_PACKAGE_GObject=ON
    -DCMAKE_DISABLE_FIND_PACKAGE_LibXml2=ON
    -DHAVE_BACKTRACE=OFF -DSIZEOF_TIME_T=8
    -DSHARED_ONLY=ON -DSTATIC_ONLY=OFF -DWITH_CXX_BINDINGS=OFF
    -DUSE_BUILTIN_TZDATA=ON
    -DICAL_GLIB=OFF -DICAL_GLIB_VAPI=OFF -DGOBJECT_INTROSPECTION=OFF
    -DENABLE_GTK_DOC=OFF -DICAL_BUILD_DOCS=OFF
    -DLIBICAL_BUILD_TESTING=OFF -DLIBICAL_BUILD_EXAMPLES=OFF
    -DICAL_BUILD_TESTING_BIGFUZZ=OFF
)
if [[ ! -f "$TARGET_BUILD/CMakeCache.txt" || ! -f "$TARGET_STAMP" ]]; then
    echo "[libical] configuring libical $VERSION for akaOS x86_64"
    rm -rf "$TARGET_BUILD"
    mkdir -p "$TARGET_BUILD"
    cmake "${CMAKE_ARGS[@]}" >"$LOG_DIR/configure.log" 2>&1 || fail_log "$LOG_DIR/configure.log"
    touch "$TARGET_STAMP"
fi

echo "[libical] building libical $VERSION shared libraries"
cmake --build "$TARGET_BUILD" --parallel "$JOBS" >"$LOG_DIR/build.log" 2>&1 || fail_log "$LOG_DIR/build.log"
echo "[libical] installing libical $VERSION into the private stage"
DESTDIR="$STAGE" cmake --install "$TARGET_BUILD" >"$LOG_DIR/install.log" 2>&1 || fail_log "$LOG_DIR/install.log"

mkdir -p "$GRAPHICS_SYSROOT/usr/local"
for subtree in include lib share; do
    if [[ -d "$STAGE/usr/local/$subtree" ]]; then
        mkdir -p "$GRAPHICS_SYSROOT/usr/local/$subtree"
        cp -a "$STAGE/usr/local/$subtree/." "$GRAPHICS_SYSROOT/usr/local/$subtree/"
    fi
done

verify_library() {
    local library="$1" soname="$2"
    local header programs dynamic sections dynsyms needed
    if [[ ! -f "$library" ]]; then
        echo "[libical] install did not produce $library" >&2
        exit 1
    fi
    header="$(llvm-readelf -hW "$library")"
    programs="$(llvm-readelf -lW "$library")"
    dynamic="$(llvm-readelf -dW "$library")"
    sections="$(llvm-readelf -SW "$library")"
    dynsyms="$(llvm-readelf --dyn-syms -W "$library")"
    needed="$(sed -n 's/.*Shared library: \[\(.*\)\]/\1/p' <<<"$dynamic")"
    if ! grep -Eq 'Type:[[:space:]]+DYN' <<<"$header" || \
       ! grep -Eq 'Machine:[[:space:]]+Advanced Micro Devices X86-64' <<<"$header" || \
       ! grep -Fq "Library soname: [$soname]" <<<"$dynamic"; then
        echo "[libical] invalid ELF architecture, type, or SONAME: $library" >&2
        exit 1
    fi
    if ! grep -q 'GNU_RELRO' <<<"$programs" || \
       ! grep -Eq '\(BIND_NOW\)|\(FLAGS_1\).*[[:space:]]NOW([[:space:]]|$)' <<<"$dynamic" || \
       ! grep -Eq 'GNU_STACK.*[[:space:]]RW[[:space:]]+0x' <<<"$programs" || \
       grep -Eq '[[:space:]]\.symtab[[:space:]]' <<<"$sections" || \
       ! grep -q '__stack_chk_fail' <<<"$dynsyms"; then
        echo "[libical] output lacks required ELF hardening: $library" >&2
        exit 1
    fi
    if grep -Eq '\((RPATH|RUNPATH)\)|GLIBC_' <<<"$dynamic" || \
       grep -Eq '(^|/)(libstdc\+\+|libgcc_s|libpthread\.so\.0|libdl\.so\.2|librt\.so\.1)' <<<"$needed" || \
       grep -Eq '^/' <<<"$needed"; then
        echo "[libical] output contains a host runtime dependency or rpath: $library ($needed)" >&2
        exit 1
    fi
    echo "[PASS] $soname: ELF64 x86_64, full RELRO/NOW, NX stack, stripped, stack protector"
}

ICAL_LIB="$GRAPHICS_SYSROOT/usr/local/lib/libical.so.3"
ICALSS_LIB="$GRAPHICS_SYSROOT/usr/local/lib/libicalss.so.3"
ICALVCAL_LIB="$GRAPHICS_SYSROOT/usr/local/lib/libicalvcal.so.3"
verify_library "$ICAL_LIB" libical.so.3
verify_library "$ICALSS_LIB" libicalss.so.3
verify_library "$ICALVCAL_LIB" libicalvcal.so.3

for required_file in \
    "$GRAPHICS_SYSROOT/usr/local/include/libical/ical.h" \
    "$GRAPHICS_SYSROOT/usr/local/include/libical/icalcomponent.h" \
    "$GRAPHICS_SYSROOT/usr/local/include/libical/icalproperty.h" \
    "$GRAPHICS_SYSROOT/usr/local/include/libical/icalrecur.h" \
    "$GRAPHICS_SYSROOT/usr/local/include/libical/icaltimezone.h" \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/libical.pc" \
    "$GRAPHICS_SYSROOT/usr/local/share/libical/zoneinfo/zones.tab" \
    "$GRAPHICS_SYSROOT/usr/local/share/libical/zoneinfo/America/New_York.ics" \
    "$GRAPHICS_SYSROOT/usr/local/share/libical/zoneinfo/Europe/London.ics"; do
    if [[ ! -f "$required_file" ]]; then
        echo "[libical] install is missing $required_file" >&2
        exit 1
    fi
done
for required_config in USE_BUILTIN_TZDATA HAVE_PTHREAD; do
    if ! grep -Eq "^#define $required_config([[:space:]]+1)?[[:space:]]*$" "$TARGET_BUILD/config.h"; then
        echo "[libical] configured build is missing $required_config" >&2
        exit 1
    fi
done

export PKG_CONFIG_LIBDIR="$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig:$GRAPHICS_SYSROOT/usr/local/share/pkgconfig:$GRAPHICS_SYSROOT/usr/lib/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$GRAPHICS_SYSROOT"
if [[ "$(pkg-config --modversion libical)" != "$VERSION" ]]; then
    echo "[libical] pkg-config version verification failed" >&2
    exit 1
fi
ICAL_CFLAGS="$(pkg-config --cflags libical)"
ICAL_LIBS="$(pkg-config --libs libical)"
if [[ "$ICAL_CFLAGS" != *"$GRAPHICS_SYSROOT/usr/local/include"* || \
      "$ICAL_LIBS" != *"-lical"* || "$ICAL_LIBS" != *"-licalss"* || \
      "$ICAL_LIBS" != *"-licalvcal"* || "$ICAL_LIBS" == *libstdc++* ]]; then
    echo "[libical] pkg-config metadata is not self-contained: $ICAL_CFLAGS $ICAL_LIBS" >&2
    exit 1
fi

check_symbol() {
    local library="$1" symbol="$2"
    if ! llvm-nm -D --defined-only "$library" | grep -E "[[:space:]]${symbol}$" >/dev/null; then
        echo "[libical] $library does not export $symbol" >&2
        exit 1
    fi
}
check_symbol "$ICAL_LIB" icalcomponent_new
check_symbol "$ICAL_LIB" icalcomponent_add_property
check_symbol "$ICAL_LIB" icalproperty_new_summary
check_symbol "$ICAL_LIB" icalrecurrencetype_from_string
check_symbol "$ICAL_LIB" icaltimezone_get_builtin_timezone

echo "[DONE] Upstream libical $VERSION with built-in timezone data installed in $GRAPHICS_SYSROOT/usr/local"

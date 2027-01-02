#!/usr/bin/env bash
set -euo pipefail
# Keep host include, library, and pkg-config state out of the cross-build.
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH
unset PKG_CONFIG_PATH PKG_CONFIG_LIBDIR PKG_CONFIG_SYSROOT_DIR
unset CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS LIBS AR RANLIB LD STRIP
export LC_ALL=C
export TZ=UTC
export PYTHONDONTWRITEBYTECODE=1
export SOURCE_DATE_EPOCH=1792683981
export ZERO_AR_DATE=1

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
VERSION=79.1
RELEASE=release-79.1
ARCHIVE_SHA256=06fa63ecb521048f8082f12ad988f6b678d90cbd88aafce24cbc94902b191d99
SOURCE_ROOT="$BUILD_DIR/upstream-source/icu4c-$VERSION"
ARCHIVE="$SOURCE_ROOT/icu4c-$VERSION-sources.tgz"
WORKROOT="${AKAOS_ICU_WORKROOT:-$HOME/.cache/akaos/icu4c-$VERSION/x86_64-akaos}"
SOURCE_TREE="$WORKROOT/source"
ICU_SOURCE="$SOURCE_TREE/icu/source"
HOST_BUILD="$WORKROOT/host-build"
TARGET_BUILD="$WORKROOT/target-build"
GRAPHICS_SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
CXX_RUNTIME="$BUILD_DIR/cxx-runtime/llvm-21.1.8/x86_64"
LLVM_RESOURCE_DIR="${AKAOS_LLVM_RESOURCE_DIR:-/usr/lib/llvm-21/lib/clang/21/include}"
PATCH_FILE="$ROOT_DIR/tools/icu-akaos.patch"
JOBS="${AKAOS_ICU_BUILD_JOBS:-4}"
TARGET=x86_64-unknown-none-elf
HOST=x86_64-akaos-linux-gnu

fail_log() {
    local log="$1"
    echo "ICU build failed; see $log" >&2
    tail -n 80 "$log" >&2
    exit 1
}

for command_name in \
    curl sha256sum tar make patch clang clang++ llvm-ar llvm-ranlib \
    llvm-strip llvm-readelf pkg-config python3 install sed grep readlink; do
    if ! command -v "$command_name" >/dev/null 2>&1; then
        echo "Missing ICU build tool: $command_name" >&2
        echo "On Ubuntu: sudo apt install curl coreutils tar make patch clang lld llvm pkg-config python3" >&2
        exit 2
    fi
done
if [[ ! "$JOBS" =~ ^[1-9][0-9]*$ ]]; then
    echo "AKAOS_ICU_BUILD_JOBS must be a positive integer" >&2
    exit 2
fi

for required_file in \
    "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6" \
    "$BUILD_DIR/libc++.so.1" "$BUILD_DIR/libc++abi.so.1" \
    "$BUILD_DIR/libunwind.so.1" \
    "$CXX_RUNTIME/include/c++/v1/cstddef" \
    "$CXX_RUNTIME/libakaos-compiler-builtins.a" \
    "$LLVM_RESOURCE_DIR/stddef.h"; do
    if [[ ! -f "$required_file" ]]; then
        echo "Missing akaOS x86_64 ICU prerequisite: $required_file" >&2
        echo "Build the akaOS x86_64 userspace and shared C++ runtime first." >&2
        exit 2
    fi
done

mkdir -p "$SOURCE_ROOT" "$WORKROOT" "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig"
if [[ ! -f "$ARCHIVE" ]]; then
    curl -fL --retry 2 \
        "https://github.com/unicode-org/icu/releases/download/$RELEASE/icu4c-$VERSION-sources.tgz" \
        -o "$ARCHIVE.part"
    mv "$ARCHIVE.part" "$ARCHIVE"
fi
printf '%s  %s\n' "$ARCHIVE_SHA256" "$ARCHIVE" | sha256sum -c -

PATCH_SHA256=none
if [[ -f "$PATCH_FILE" ]]; then
    PATCH_SHA256="$(sha256sum "$PATCH_FILE" | cut -d' ' -f1)"
fi
SOURCE_STAMP="$WORKROOT/.source-$ARCHIVE_SHA256-$PATCH_SHA256"
if [[ ! -f "$ICU_SOURCE/configure" || ! -f "$SOURCE_STAMP" ]]; then
    rm -rf "$SOURCE_TREE"
    mkdir -p "$SOURCE_TREE"
    tar -xf "$ARCHIVE" -C "$SOURCE_TREE"
    touch "$SOURCE_STAMP"
fi

if [[ -f "$PATCH_FILE" ]]; then
    if (cd "$SOURCE_TREE/icu" && patch --dry-run --fuzz=0 --reverse -p1 < "$PATCH_FILE") >/dev/null 2>&1; then
        echo "[ICU] akaOS patch already applied"
    elif (cd "$SOURCE_TREE/icu" && patch --dry-run --fuzz=0 -p1 < "$PATCH_FILE") >/dev/null 2>&1; then
        (cd "$SOURCE_TREE/icu" && patch --no-backup-if-mismatch --fuzz=0 -p1 < "$PATCH_FILE")
    else
        echo "ICU source does not match tools/icu-akaos.patch; remove $WORKROOT and retry" >&2
        (cd "$SOURCE_TREE/icu" && patch --dry-run --fuzz=0 -p1 < "$PATCH_FILE") >&2 || true
        exit 1
    fi
fi

# ICU's data tools must run on the build host. Build them from the same pinned
# source; none of their host-glibc objects or libraries enter the target DSOs.
HOST_STAMP="$HOST_BUILD/.akaos-host-$ARCHIVE_SHA256"
if [[ ! -f "$HOST_BUILD/config/icucross.mk" || ! -f "$HOST_BUILD/config/icucross.inc" ||
      ! -f "$HOST_BUILD/bin/pkgdata" || ! -f "$HOST_BUILD/bin/icupkg" ||
      ! -f "$HOST_BUILD/lib/libicuuc.so" || ! -f "$HOST_BUILD/lib/libicui18n.so" ||
      ! -f "$HOST_BUILD/lib/libicutu.so" || ! -f "$HOST_BUILD/stubdata/libicudata.so" ||
      ! -f "$HOST_STAMP" ]]; then
    echo "[ICU] Building native ICU $VERSION data generators"
    rm -rf "$HOST_BUILD"
    mkdir -p "$HOST_BUILD"
    (
        cd "$HOST_BUILD"
        env CC=clang CXX=clang++ \
            CFLAGS="-O2 -g0 -fstack-protector-strong -fPIC -D_FORTIFY_SOURCE=2" \
            CXXFLAGS="-O2 -g0 -fstack-protector-strong -fPIC -D_FORTIFY_SOURCE=2" \
            LDFLAGS="-Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack" \
            PKG_CONFIG_PATH= PKG_CONFIG_LIBDIR="$WORKROOT/empty-pkgconfig" \
            "$ICU_SOURCE/configure" \
                --prefix="$WORKROOT/host-install" \
                --enable-shared --disable-static \
                --disable-tests --disable-samples --disable-extras \
                --disable-icuio --disable-layoutex --disable-icu-config \
                --disable-plugins --with-data-packaging=archive
    ) >"$WORKROOT/host-configure.log" 2>&1 || fail_log "$WORKROOT/host-configure.log"
    # The pinned release already contains ICU's data archive. The target only
    # needs these native generators, not the host's tools, tests, or data DSOs.
    : >"$WORKROOT/host-build.log"
    mkdir -p "$HOST_BUILD/lib" "$HOST_BUILD/bin"
    for component in stubdata common i18n tools/toolutil tools/icupkg tools/pkgdata; do
        make -C "$HOST_BUILD/$component" -j "$JOBS" >>"$WORKROOT/host-build.log" 2>&1 || \
            fail_log "$WORKROOT/host-build.log"
    done
    make -C "$HOST_BUILD" config/icucross.mk config/icucross.inc \
        >>"$WORKROOT/host-build.log" 2>&1 || fail_log "$WORKROOT/host-build.log"
    touch "$HOST_STAMP"
else
    echo "[ICU] Reusing native ICU $VERSION data generators"
fi

COMMON_FLAGS=(
    -O2 -g0 -ffunction-sections -fdata-sections
    -fstack-protector-strong -fPIC -D_FORTIFY_SOURCE=2
    -ffreestanding -fno-builtin -fno-strict-aliasing
    -nostdinc -idirafter "$LLVM_RESOURCE_DIR"
    -ffile-prefix-map="$ROOT_DIR"=/akaos
    -ffile-prefix-map="$WORKROOT"=/akaos-icu-build
    -Qunused-arguments -Wno-parentheses-equality
)
CPPFLAGS=(
    -D__AKAOS__ -D_REENTRANT
    -nostdinc -idirafter "$LLVM_RESOURCE_DIR"
    -idirafter "$ROOT_DIR/sdk/include" -idirafter "$ROOT_DIR/userspace/libc/include"
)
CFLAGS=(
    "${COMMON_FLAGS[@]}" -std=c11
    -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include"
)
CXXFLAGS=(
    "${COMMON_FLAGS[@]}" -std=c++17 -D__AKAOS__ -nostdinc++
    -I"$CXX_RUNTIME/include/c++/v1"
    -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include"
    -D_LIBCPP_PROVIDES_DEFAULT_RUNE_TABLE -fno-exceptions -frtti
)
LDFLAGS=(
    -nostdlib -nostdlib++ -fuse-ld=lld
    -Wl,--no-undefined -Wl,--gc-sections
    -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack
    -Wl,-s -Wl,--strip-all
    -L"$TARGET_BUILD/lib" -L"$GRAPHICS_SYSROOT/usr/local/lib" \
    -L"$GRAPHICS_SYSROOT/usr/lib" -L"$BUILD_DIR"
    # These libraries occur before objects in ICU's link commands. Keep them
    # under --as-needed so the akaOS runtime is not discarded prematurely.
    -Wl,--no-as-needed
    "$BUILD_DIR/libc++.so.1" "$BUILD_DIR/libc++abi.so.1" \
    "$BUILD_DIR/libunwind.so.1" "$BUILD_DIR/libm.so.6" "$BUILD_DIR/libc.so.6"
    -Wl,--whole-archive "$CXX_RUNTIME/libakaos-compiler-builtins.a" \
    -Wl,--no-whole-archive
    -Wl,--as-needed
)

SCRIPT_SHA256="$(sha256sum "${BASH_SOURCE[0]}" | cut -d' ' -f1)"
TARGET_SIGNATURE="$ARCHIVE_SHA256:$PATCH_SHA256:$SCRIPT_SHA256"
TARGET_STAMP="$TARGET_BUILD/.akaos-target-$TARGET_SIGNATURE"
if [[ ! -f "$TARGET_BUILD/Makefile" || ! -f "$TARGET_STAMP" ]]; then
    echo "[ICU] Configuring ICU $VERSION for akaOS x86_64"
    rm -rf "$TARGET_BUILD"
    mkdir -p "$TARGET_BUILD"
    (
        cd "$TARGET_BUILD"
        env \
            CC="clang --target=$TARGET" CXX="clang++ --target=$TARGET" \
            AR=llvm-ar RANLIB=llvm-ranlib STRIP=llvm-strip LD=ld.lld \
            CFLAGS="${CFLAGS[*]}" \
            CXXFLAGS="${CXXFLAGS[*]}" \
            CPPFLAGS="${CPPFLAGS[*]}" \
            LDFLAGS="${LDFLAGS[*]}" LIBS=-lm \
            PKG_CONFIG_PATH= \
            PKG_CONFIG_LIBDIR="$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig:$GRAPHICS_SYSROOT/usr/lib/pkgconfig" \
            PKG_CONFIG_SYSROOT_DIR="$GRAPHICS_SYSROOT" \
            ac_cv_prog_cc_cross=yes ac_cv_c_bigendian=no \
            ac_cv_lib_m_floor=yes \
            ac_cv_lib_pthread_pthread_attr_init=no \
            ac_cv_search_pthread_mutex_destroy="none required" \
            ac_cv_func_pthread_mutex_lock=yes \
            "$ICU_SOURCE/configure" \
                --build=x86_64-pc-linux-gnu --host="$HOST" \
                --with-cross-build="$HOST_BUILD" \
                --prefix=/usr/local \
                --enable-shared --disable-static \
                --enable-release --disable-debug \
                --disable-tests --disable-samples --disable-extras \
                --disable-tools --disable-icuio --disable-layoutex \
                --disable-icu-config --disable-plugins --disable-dyload \
                --disable-rpath --with-data-packaging=static
    ) >"$WORKROOT/target-configure.log" 2>&1 || fail_log "$WORKROOT/target-configure.log"
    mkdir -p "$TARGET_BUILD/data/out/tmp" "$TARGET_BUILD/lib"
    touch "$TARGET_STAMP"
fi

# Use the staged include prefix while compiling. The generated Makefiles
# otherwise add -I/usr/local/include, which could expose host headers despite
# -nostdinc. Installation still uses the relocatable /usr/local prefix.
echo "[ICU] Building shared libicuuc and libicui18n"
make -C "$TARGET_BUILD" -j "$JOBS" prefix="$GRAPHICS_SYSROOT/usr/local" \
    >"$WORKROOT/target-build.log" 2>&1 || fail_log "$WORKROOT/target-build.log"

echo "[ICU] Installing headers, shared libraries, and pkg-config metadata"
make -C "$TARGET_BUILD/common" prefix=/usr/local DESTDIR="$GRAPHICS_SYSROOT" \
    install-headers install-library >"$WORKROOT/install-common.log" 2>&1 || \
    fail_log "$WORKROOT/install-common.log"
make -C "$TARGET_BUILD/i18n" prefix=/usr/local DESTDIR="$GRAPHICS_SYSROOT" \
    install-headers install-library >"$WORKROOT/install-i18n.log" 2>&1 || \
    fail_log "$WORKROOT/install-i18n.log"
install -m 0644 "$TARGET_BUILD/lib/libicudata.a" \
    "$GRAPHICS_SYSROOT/usr/local/lib/libicudata.a"
clang --target="$TARGET" -shared -nostdlib -fuse-ld=lld \
    -Wl,-soname,libicudata.so.79 -Wl,-z,relro,-z,now,-z,noexecstack,-s,--strip-all \
    -Wl,--whole-archive "$GRAPHICS_SYSROOT/usr/local/lib/libicudata.a" -Wl,--no-whole-archive \
    -o "$GRAPHICS_SYSROOT/usr/local/lib/libicudata.so.79.1"
ln -sfn libicudata.so.79.1 "$GRAPHICS_SYSROOT/usr/local/lib/libicudata.so.79"
ln -sfn libicudata.so.79 "$GRAPHICS_SYSROOT/usr/local/lib/libicudata.so"
make -C "$TARGET_BUILD" prefix=/usr/local DESTDIR="$GRAPHICS_SYSROOT" \
    install-pkgconfig >"$WORKROOT/install-pkgconfig.log" 2>&1 || \
    fail_log "$WORKROOT/install-pkgconfig.log"

verify_library() {
    local library="$1" soname="$2"
    local header programs dynamic sections dynsyms
    if [[ ! -f "$library" ]]; then
        echo "ICU install did not produce $library" >&2
        exit 1
    fi
    header="$(llvm-readelf -hW "$library")"
    programs="$(llvm-readelf -lW "$library")"
    dynamic="$(llvm-readelf -dW "$library")"
    sections="$(llvm-readelf -SW "$library")"
    dynsyms="$(llvm-readelf --dyn-syms -W "$library")"
    if ! grep -Eq 'Type:[[:space:]]+DYN' <<<"$header" || \
       ! grep -Eq 'Machine:[[:space:]]+Advanced Micro Devices X86-64' <<<"$header" || \
       ! grep -Fq "Library soname: [$soname]" <<<"$dynamic"; then
        echo "ICU output has an invalid ELF architecture, type, or SONAME: $library" >&2
        exit 1
    fi
    if ! grep -q 'GNU_RELRO' <<<"$programs" || \
       ! grep -Eq '\(BIND_NOW\)|\(FLAGS_1\).*[[:space:]]NOW([[:space:]]|$)' <<<"$dynamic"; then
        echo "ICU output lacks full RELRO/NOW: $library" >&2
        exit 1
    fi
    if ! grep -Eq 'GNU_STACK.*[[:space:]]RW[[:space:]]+0x' <<<"$programs"; then
        echo "ICU output lacks a non-executable writable stack: $library" >&2
        exit 1
    fi
    if grep -Eq '[[:space:]]\.symtab[[:space:]]' <<<"$sections"; then
        echo "ICU output is not stripped: $library" >&2
        exit 1
    fi
    if ! grep -q '__stack_chk_fail' <<<"$dynsyms"; then
        echo "ICU output has no stack-protector reference: $library" >&2
        exit 1
    fi
    if grep -Eq '\((RPATH|RUNPATH)\)|\[lib(stdc\+\+|pthread|dl|rt)' <<<"$dynamic"; then
        echo "ICU output contains a host rpath or runtime dependency: $library" >&2
        exit 1
    fi
    echo "[PASS] $soname: ELF64 x86_64, full RELRO/NOW, NX stack, stripped, stack protector"
}

ICUUC_LIBRARY="$GRAPHICS_SYSROOT/usr/local/lib/libicuuc.so.79"
ICU18N_LIBRARY="$GRAPHICS_SYSROOT/usr/local/lib/libicui18n.so.79"
verify_library "$ICUUC_LIBRARY" libicuuc.so.79
verify_library "$ICU18N_LIBRARY" libicui18n.so.79

for required_file in \
    "$GRAPHICS_SYSROOT/usr/local/include/unicode/utypes.h" \
    "$GRAPHICS_SYSROOT/usr/local/include/unicode/ustring.h" \
    "$GRAPHICS_SYSROOT/usr/local/include/unicode/ucnv.h" \
    "$GRAPHICS_SYSROOT/usr/local/include/unicode/locid.h" \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/icu-uc.pc" \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/icu-i18n.pc" \
    "$GRAPHICS_SYSROOT/usr/local/lib/libicudata.a"; do
    if [[ ! -f "$required_file" ]]; then
        echo "ICU install is missing $required_file" >&2
        exit 1
    fi
done

export PKG_CONFIG_LIBDIR="$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig:$GRAPHICS_SYSROOT/usr/lib/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$GRAPHICS_SYSROOT"
if [[ "$(pkg-config --modversion icu-uc)" != "$VERSION" ||
      "$(pkg-config --modversion icu-i18n)" != "$VERSION" ]]; then
    echo "ICU pkg-config version verification failed" >&2
    exit 1
fi
ICU_CFLAGS="$(pkg-config --cflags icu-i18n)"
ICU_LIBS="$(pkg-config --libs icu-i18n)"
ICU_STATIC_LIBS="$(pkg-config --libs --static icu-i18n)"
ICU_STATIC_LIBS_NO_SYSROOT="${ICU_STATIC_LIBS//"$GRAPHICS_SYSROOT"/}"
if [[ "$ICU_CFLAGS" != *"$GRAPHICS_SYSROOT/usr/local/include"* ||
      "$ICU_LIBS" != *"-licui18n"* ||
      "$ICU_STATIC_LIBS" != *"-licuuc"* ||
      "$ICU_STATIC_LIBS" != *"-licudata"* ||
      "$ICU_STATIC_LIBS_NO_SYSROOT" == *"$BUILD_DIR"* ||
      "$ICU_STATIC_LIBS" == *"libstdc++"* ]]; then
    echo "ICU pkg-config metadata is not self-contained: $ICU_CFLAGS $ICU_LIBS $ICU_STATIC_LIBS" >&2
    exit 1
fi
echo "[PASS] pkg-config icu-uc/icu-i18n $VERSION: $ICU_CFLAGS; $ICU_LIBS"
echo "[DONE] Upstream ICU $VERSION x86_64 installed in $GRAPHICS_SYSROOT/usr/local"

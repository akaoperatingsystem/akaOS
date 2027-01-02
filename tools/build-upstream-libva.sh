#!/usr/bin/env bash
# Cross-build upstream libva and its DRM backend for akaOS x86_64 in Ubuntu WSL.
set -Eeuo pipefail
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH
unset PKG_CONFIG_PATH PKG_CONFIG_LIBDIR PKG_CONFIG_SYSROOT_DIR
unset CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS LIBS AR RANLIB LD STRIP
export LC_ALL=C TZ=UTC PYTHONDONTWRITEBYTECODE=1 SOURCE_DATE_EPOCH=1792683981 ZERO_AR_DATE=1
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

if [[ "$(uname -s)" != Linux ]]; then
    printf '[libva] run this script on Linux (or Ubuntu WSL)\n' >&2
    exit 2
fi

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/tools/host-common.sh"
BUILD_DIR="$ROOT_DIR/build"
SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
VERSION=2.22.0
VA_API_VERSION=1.22.0
SHA256=e3da2250654c8d52b3f59f8cb3f3d8e7fb1a2ee64378dbc400fbc5663de7edb8
URL=https://github.com/intel/libva/releases/download/2.22.0/libva-2.22.0.tar.bz2
WORKROOT="${AKAOS_LIBVA_WORKROOT:-$HOME/.cache/akaos/libva-$VERSION/x86_64-akaos}"
SOURCE_CACHE="${AKAOS_FILEMANAGER_SOURCE_CACHE:-$HOME/.cache/akaos/filemanager-sources}"
ARCHIVE="$WORKROOT/src/libva-$VERSION.tar.bz2"
SOURCE_DIR="$WORKROOT/src/libva-$VERSION"
TARGET_BUILD="$WORKROOT/build"
STAGE="$WORKROOT/stage"
LOG_DIR="$WORKROOT/logs"
CROSS_FILE="$WORKROOT/meson-akaos-x86_64.ini"
TARGET_LIBS="$WORKROOT/target-libs"
LLVM_RESOURCE_DIR="$(akaos_clang_resource_include || printf '%s' /usr/lib/llvm-21/lib/clang/21/include)"
JOBS="${AKAOS_LIBVA_BUILD_JOBS:-2}"

fail() { printf '[libva] %s\n' "$*" >&2; exit 1; }
fail_log() {
    local log="$1" label="$2"
    printf '[libva] %s failed; see %s\n' "$label" "$log" >&2
    tail -n 160 "$log" >&2 || true
    exit 1
}
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || fail 'AKAOS_LIBVA_BUILD_JOBS must be a positive integer'
for tool in curl sha256sum tar meson ninja python3 clang ld.lld llvm-ar llvm-ranlib \
    llvm-nm llvm-readelf llvm-strip pkg-config install readlink; do
    command -v "$tool" >/dev/null 2>&1 || fail "missing build tool: $tool"
done
for prerequisite in "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6" \
    "$LLVM_RESOURCE_DIR/stddef.h" "$SYSROOT/usr/local/lib/libdrm.so.2" \
    "$SYSROOT/usr/local/include/xf86drm.h" "$SYSROOT/usr/local/include/libdrm/drm.h" "$SYSROOT/usr/local/lib/pkgconfig/libdrm.pc"; do
    [[ -f "$prerequisite" ]] || fail "missing akaOS prerequisite: $prerequisite"
done

mkdir -p "$WORKROOT/src" "$TARGET_BUILD" "$STAGE" "$LOG_DIR" "$TARGET_LIBS" \
    "$SYSROOT/usr/local/lib/pkgconfig" "$SYSROOT/usr/local/include"
if [[ ! -s "$ARCHIVE" ]]; then
    if [[ -s "$SOURCE_CACHE/libva-$VERSION.tar.bz2" ]]; then
        cp "$SOURCE_CACHE/libva-$VERSION.tar.bz2" "$ARCHIVE.part"
    else
        curl -fL --retry 3 --connect-timeout 30 --max-time 600 "$URL" -o "$ARCHIVE.part" || \
            fail "download failed: $URL"
    fi
    mv "$ARCHIVE.part" "$ARCHIVE"
fi
printf '%s  %s\n' "$SHA256" "$ARCHIVE" | sha256sum -c - >/dev/null || fail 'archive checksum mismatch'
if [[ ! -f "$SOURCE_DIR/meson.build" || ! -f "$SOURCE_DIR/va/va.c" ]]; then
    rm -rf "$SOURCE_DIR"
    mkdir -p "$SOURCE_DIR"
    tar -xf "$ARCHIVE" -C "$SOURCE_DIR" --strip-components=1
fi
touch "$SOURCE_DIR/.akaos-extracted"
grep -Fq "version : '2.22.0'" "$SOURCE_DIR/meson.build" || fail 'source version does not match the pinned release'
PATCH_FILE="$ROOT_DIR/tools/libva-akaos.patch"
if (cd "$SOURCE_DIR" && patch --dry-run --fuzz=0 --reverse -p1 < "$PATCH_FILE") >/dev/null 2>&1; then
    echo '[libva] akaOS patch already applied'
elif (cd "$SOURCE_DIR" && patch --dry-run --fuzz=0 -p1 < "$PATCH_FILE") >/dev/null 2>&1; then
    (cd "$SOURCE_DIR" && patch --no-backup-if-mismatch --fuzz=0 -p1 < "$PATCH_FILE")
else
    fail "source does not match $PATCH_FILE"
fi

# dlopen/dlsym are provided by akaOS libc.so.6.  The private alias prevents
# Meson from selecting the host libdl while keeping the target library clean.
ln -sfn "$BUILD_DIR/libc.so.6" "$TARGET_LIBS/libc.so"
ln -sfn "$BUILD_DIR/libm.so.6" "$TARGET_LIBS/libm.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$TARGET_LIBS/libdl.so"

cat >"$CROSS_FILE" <<EOF
[binaries]
c = ['clang', '--target=x86_64-unknown-none-elf']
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

export PKG_CONFIG_LIBDIR="$SYSROOT/usr/local/lib/pkgconfig:$SYSROOT/usr/local/share/pkgconfig:$SYSROOT/usr/lib/pkgconfig:$SYSROOT/usr/share/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$SYSROOT"
export CFLAGS="-O2 -g0 -ffunction-sections -fdata-sections -ffreestanding -fno-builtin -fno-strict-aliasing -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC -mno-red-zone -mcmodel=small -nostdinc -idirafter $LLVM_RESOURCE_DIR -D__AKAOS__ -D__linux__ -D_GNU_SOURCE -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE -I$SYSROOT/usr/local/include -I$SYSROOT/usr/include -I$ROOT_DIR/xscore/include/shim -I$ROOT_DIR/sdk/include -I$ROOT_DIR/userspace/libc/include -ffile-prefix-map=$ROOT_DIR=/akaos -ffile-prefix-map=$WORKROOT=/akaos-libva-build"
export LDFLAGS="-nostdlib -fuse-ld=lld -Wl,--no-undefined -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-z,max-page-size=0x1000 -Wl,-s -Wl,--strip-all -L$TARGET_LIBS -L$SYSROOT/usr/local/lib -L$SYSROOT/usr/lib -L$BUILD_DIR -Wl,--no-as-needed $BUILD_DIR/libm.so.6 $BUILD_DIR/libc.so.6 -Wl,--as-needed"
MESON_ARGS=(
    --cross-file "$CROSS_FILE"
    --prefix=/usr/local --libdir=lib --default-library=shared
    --buildtype=release --wrap-mode=nofallback --auto-features=disabled
    -Ddisable_drm=false -Dwith_x11=no -Dwith_glx=no -Dwith_wayland=no -Dwith_win32=no
    -Denable_docs=false -Ddriverdir=/usr/local/lib/dri
)
rm -rf "$TARGET_BUILD" && mkdir -p "$TARGET_BUILD"
meson setup "${MESON_ARGS[@]}" "$TARGET_BUILD" "$SOURCE_DIR" >"$LOG_DIR/configure.log" 2>&1 || \
    fail_log "$LOG_DIR/configure.log" 'Meson configuration'
meson compile -C "$TARGET_BUILD" --jobs "$JOBS" >"$LOG_DIR/build.log" 2>&1 || \
    fail_log "$LOG_DIR/build.log" 'libva compilation'
DESTDIR="$STAGE" meson install --no-rebuild -C "$TARGET_BUILD" >"$LOG_DIR/install.log" 2>&1 || \
    fail_log "$LOG_DIR/install.log" 'libva staging'
for subtree in include lib; do
    [[ -d "$STAGE/usr/local/$subtree" ]] || fail "staging did not produce usr/local/$subtree"
    mkdir -p "$SYSROOT/usr/local/$subtree"
    cp -a "$STAGE/usr/local/$subtree/." "$SYSROOT/usr/local/$subtree/"
done

cat >"$SYSROOT/usr/local/lib/pkgconfig/libva.pc" <<EOF
prefix=/usr/local
execdir=\${prefix}/bin
libdir=\${prefix}/lib
includedir=\${prefix}/include

Name: libva
Description: Userspace Video Acceleration (VA) core interface
Version: $VA_API_VERSION
Libs: -L\${libdir} -lva
Cflags: -I\${includedir}
libva_version=$VERSION
va_api_version=$VA_API_VERSION
driverdir=\${libdir}/dri
EOF
cat >"$SYSROOT/usr/local/lib/pkgconfig/libva-drm.pc" <<EOF
prefix=/usr/local
execdir=\${prefix}/bin
libdir=\${prefix}/lib
includedir=\${prefix}/include

Name: libva-drm
Description: Userspace Video Acceleration (VA) DRM interface
Version: $VA_API_VERSION
Requires: libva libdrm
Libs: -L\${libdir} -lva-drm
Cflags: -I\${includedir}
libva_version=$VERSION
va_api_version=$VA_API_VERSION
display=drm
EOF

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
        -I"$SYSROOT/usr/local/include" -I"$SYSROOT/usr/include" \
        -I"$ROOT_DIR/xscore/include/shim" -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include" \
        -fPIC -shared -nostdlib -fuse-ld=lld -Wl,--no-undefined \
        -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-s \
        "$source" "$@" -L"$SYSROOT/usr/local/lib" \
        "$BUILD_DIR/libm.so.6" "$BUILD_DIR/libc.so.6" -o "$output"
}

grep -Fq -- '-fstack-protector-strong' "$TARGET_BUILD/build.ninja" || fail 'stack protector is absent from the configured build'
grep -Fq -- '-D_FORTIFY_SOURCE=2' "$TARGET_BUILD/build.ninja" || fail 'FORTIFY is absent from the configured build'
grep -Fq -- '-fPIC' "$TARGET_BUILD/build.ninja" || fail 'PIC is absent from the configured build'
verify_library libva "$SYSROOT/usr/local/lib/libva.so.2.2200.0" libva.so.2 vaInitialize \
    'libc.so.6 libm.so.6'
verify_library libva-drm "$SYSROOT/usr/local/lib/libva-drm.so.2.2200.0" libva-drm.so.2 vaGetDisplayDRM \
    'libc.so.6 libm.so.6 libva.so.2 libdrm.so.2'

VA_SMOKE="$WORKROOT/libva-smoke.c"
printf '%s\n' '#include <va/va.h>' '#include <va/va_vpp.h>' '#include <va/va_drmcommon.h>' \
    '_Static_assert(VA_MAJOR_VERSION == 1 && VA_MINOR_VERSION == 22, "unexpected VA-API version");' \
    'VAStatus akaos_libva_smoke(VADisplay display) {' \
    '    VAConfigID config = VA_INVALID_ID;' \
    '    return vaCreateConfig(display, VAProfileNone, VAEntrypointVideoProc, 0, 0, &config);' \
    '}' >"$VA_SMOKE"
compile_smoke "$VA_SMOKE" "$WORKROOT/libva-smoke.so" -Wl,-l:libva.so.2
VA_DRM_SMOKE="$WORKROOT/libva-drm-smoke.c"
printf '%s\n' '#include <va/va.h>' '#include <va/va_drm.h>' \
    'VADisplay akaos_libva_drm_smoke(int fd) { return vaGetDisplayDRM(fd); }' >"$VA_DRM_SMOKE"
compile_smoke "$VA_DRM_SMOKE" "$WORKROOT/libva-drm-smoke.so" \
    -Wl,-l:libva-drm.so.2 -Wl,-l:libva.so.2 -Wl,-l:libdrm.so.2

for required_file in "$SYSROOT/usr/local/include/va/va.h" \
    "$SYSROOT/usr/local/include/va/va_vpp.h" "$SYSROOT/usr/local/include/va/va_drmcommon.h" \
    "$SYSROOT/usr/local/include/va/va_drm.h" "$SYSROOT/usr/local/lib/pkgconfig/libva.pc" \
    "$SYSROOT/usr/local/lib/pkgconfig/libva-drm.pc"; do
    [[ -f "$required_file" ]] || fail "missing installed development file: $required_file"
done
[[ "$(pkg-config --modversion libva)" == "$VA_API_VERSION" ]] || fail 'libva pkg-config version verification failed'
[[ "$(pkg-config --modversion libva-drm)" == "$VA_API_VERSION" ]] || fail 'libva-drm pkg-config version verification failed'
driverdir_val="$(pkg-config --variable=driverdir libva)"
[[ "$driverdir_val" == /usr/local/lib/dri || "$driverdir_val" == "$SYSROOT/usr/local/lib/dri" ]] || fail "libva driver directory metadata is invalid: $driverdir_val"
for package in libva libva-drm; do
    pkg_cflags="$(pkg-config --cflags "$package")"
    pkg_libs="$(pkg-config --libs --static "$package")"
    [[ "$pkg_cflags" == *"$SYSROOT/usr/local/include"* ]] || fail "$package pkg-config metadata does not use target headers"
    if [[ "$pkg_libs" == *'-lpthread'* || "$pkg_libs" == *'-lrt'* || "$pkg_libs" == *'-ldl'* || \
          "$pkg_libs" == *libstdc++* || "$pkg_libs" == *libgcc_s* || "$pkg_libs" == *"$WORKROOT"* ]]; then
        fail "$package pkg-config metadata refers to host or private libraries"
    fi
done
printf '[DONE] Upstream libva %s x86_64 (VA-API %s): %s\n' \
    "$VERSION" "$VA_API_VERSION" "$(readlink -f "$SYSROOT/usr/local/lib/libva.so.2.2200.0")"

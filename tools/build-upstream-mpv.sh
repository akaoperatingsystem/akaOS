#!/usr/bin/env bash
# Cross-build upstream libmpv and its libass subtitle dependency for akaOS.
set -euo pipefail

unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH
unset PKG_CONFIG_PATH PKG_CONFIG_LIBDIR PKG_CONFIG_SYSROOT_DIR
unset CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS LIBS AR RANLIB LD STRIP
export LC_ALL=C TZ=UTC PYTHONDONTWRITEBYTECODE=1
export SOURCE_DATE_EPOCH=1792683981 ZERO_AR_DATE=1

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
GRAPHICS_SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
VERSION="0.36.0"
SHA256="29abc44f8ebee013bb2f9fe14d80b30db19b534c679056e4851ceadf5a5e8bf6"
URL="https://github.com/mpv-player/mpv/archive/refs/tags/v$VERSION.tar.gz"
LIBASS_VERSION="0.17.3"
LIBASS_SHA256="eae425da50f0015c21f7b3a9c7262a910f0218af469e22e2931462fed3c50959"
LIBASS_URL="https://github.com/libass/libass/releases/download/$LIBASS_VERSION/libass-$LIBASS_VERSION.tar.xz"
WORKROOT="${AKAOS_MPV_WORKROOT:-$HOME/.cache/akaos/mpv-$VERSION/x86_64-akaos}"
ARCHIVE="${AKAOS_MPV_ARCHIVE:-$WORKROOT/src/mpv-$VERSION.tar.gz}"
LIBASS_ARCHIVE="${AKAOS_LIBASS_ARCHIVE:-$WORKROOT/src/libass-$LIBASS_VERSION.tar.xz}"
SOURCE_ROOT="$WORKROOT/source"
SOURCE_DIR="$SOURCE_ROOT/mpv-$VERSION"
LIBASS_SOURCE="$SOURCE_ROOT/libass-$LIBASS_VERSION"
TARGET_BUILD="$WORKROOT/build"
LIBASS_BUILD="$WORKROOT/libass-build"
LIBASS_STAGE="$WORKROOT/libass-stage"
STAGE="$WORKROOT/stage"
LOG_DIR="$WORKROOT/logs"
CC_WRAPPER="$ROOT_DIR/tools/akaos-cc-x86_64.sh"
PATCH_FILE="$ROOT_DIR/tools/mpv-akaos.patch"
JOBS="${AKAOS_MPV_BUILD_JOBS:-2}"
LLVM_RESOURCE_DIR="${AKAOS_LLVM_RESOURCE_DIR:-/usr/lib/llvm-21/lib/clang/21/include}"
HOST="x86_64-akaos-linux-gnu"

fail_log() {
    local log="$1"
    echo "mpv build failed; see $log" >&2
    tail -n 80 "$log" >&2
    exit 1
}

fetch_archive() {
    local archive="$1" url="$2" checksum="$3"
    mkdir -p "$(dirname "$archive")"
    if [[ ! -s "$archive" ]]; then
        echo "[mpv] fetching $(basename "$archive")"
        curl -fL --retry 3 --connect-timeout 30 --max-time 600 \
            -o "$archive.part" "$url" || {
            echo "[mpv] download failed: $url" >&2
            exit 1
        }
        mv "$archive.part" "$archive"
    fi
    printf '%s  %s\n' "$checksum" "$archive" | sha256sum -c -
}

for command_name in curl sha256sum tar make patch meson ninja clang llvm-ar \
    llvm-ranlib llvm-strip llvm-nm llvm-readelf pkg-config python3; do
    if ! command -v "$command_name" >/dev/null 2>&1; then
        echo "Missing mpv build tool: $command_name" >&2
        echo "On Ubuntu: sudo apt install curl coreutils tar make patch meson ninja-build clang lld llvm pkg-config python3" >&2
        exit 2
    fi
done
if [[ ! "$JOBS" =~ ^[1-9][0-9]*$ ]]; then
    echo "AKAOS_MPV_BUILD_JOBS must be a positive integer" >&2
    exit 2
fi
for required_file in "$CC_WRAPPER" "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6" \
    "$GRAPHICS_SYSROOT/usr/local/lib/libavcodec.so.61" \
    "$GRAPHICS_SYSROOT/usr/local/lib/libavformat.so.61" \
    "$GRAPHICS_SYSROOT/usr/local/lib/libavutil.so.59" \
    "$GRAPHICS_SYSROOT/usr/local/lib/libavfilter.so.10" \
    "$GRAPHICS_SYSROOT/usr/local/lib/libswresample.so.5" \
    "$GRAPHICS_SYSROOT/usr/local/lib/libswscale.so.8" \
    "$GRAPHICS_SYSROOT/usr/local/include/libavcodec/avcodec.h" \
    "$GRAPHICS_SYSROOT/usr/local/include/freetype2/ft2build.h" \
    "$GRAPHICS_SYSROOT/usr/local/include/fontconfig/fontconfig.h" \
    "$GRAPHICS_SYSROOT/usr/local/include/harfbuzz/hb.h" \
    "$LLVM_RESOURCE_DIR/stddef.h"; do
    if [[ ! -f "$required_file" ]]; then
        echo "Missing akaOS mpv prerequisite: $required_file" >&2
        echo "Build the AKAOS userspace, the owned FFmpeg builder, and libass first." >&2
        exit 2
    fi
done

mkdir -p "$SOURCE_ROOT" "$TARGET_BUILD" "$LIBASS_BUILD" "$LIBASS_STAGE" "$STAGE" "$LOG_DIR"
LINK_WRAPPER="$WORKROOT/akaos-cc-x86_64-link.sh"
export AKAOS_CC_WRAPPER="$CC_WRAPPER"
cat >"$LINK_WRAPPER" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
compile_mode=0
has_source=0
shared_mode=0
for arg in "$@"; do
    case "$arg" in
        -c|-E|-S|-M|-MM) compile_mode=1 ;;
        -shared) shared_mode=1 ;;
        *.c|*.cc|*.cpp|*.cxx|*.C|*.m|*.mm|*.S|*.s) has_source=1 ;;
    esac
done
if (( compile_mode || has_source )); then
    exec "$AKAOS_CC_WRAPPER" "$@"
fi
args=()
skip_next_wl=0
for arg in "$@"; do
    case "$arg" in
        -Wl,*)
            IFS=',' read -r -a pieces <<<"${arg#-Wl,}"
            for piece in "${pieces[@]}"; do
                [[ -n "$piece" ]] || continue
                if (( skip_next_wl )); then
                    skip_next_wl=0
                    continue
                fi
                if [[ "$piece" == "-rpath" ]] || { (( shared_mode )) && [[ "$piece" == "-e" ]]; }; then
                    skip_next_wl=1
                    continue
                fi
                if [[ "$piece" == -rpath=* ]]; then
                    continue
                fi
                args+=("-Wl,$piece")
            done
            ;;
        *) args+=("$arg") ;;
    esac
done
exec "$AKAOS_CC_WRAPPER" "${args[@]}"
EOF
chmod +x "$LINK_WRAPPER"
fetch_archive "$ARCHIVE" "$URL" "$SHA256"
fetch_archive "$LIBASS_ARCHIVE" "$LIBASS_URL" "$LIBASS_SHA256"

if [[ ! -f "$LIBASS_SOURCE/configure.ac" || ! -f "$SOURCE_ROOT/.libass-$LIBASS_SHA256" ]]; then
    echo "[mpv] extracting libass $LIBASS_VERSION"
    rm -rf "$LIBASS_SOURCE"
    mkdir -p "$LIBASS_SOURCE"
    tar -xf "$LIBASS_ARCHIVE" -C "$LIBASS_SOURCE" --strip-components=1
    touch "$SOURCE_ROOT/.libass-$LIBASS_SHA256"
fi
PATCH_SHA256="$(sha256sum "$PATCH_FILE" | cut -d' ' -f1)"
if [[ ! -f "$SOURCE_DIR/meson.build" || ! -f "$SOURCE_ROOT/.mpv-$SHA256-$PATCH_SHA256" ]]; then
    echo "[mpv] extracting mpv $VERSION"
    rm -rf "$SOURCE_DIR"
    mkdir -p "$SOURCE_DIR"
    tar -xf "$ARCHIVE" -C "$SOURCE_DIR" --strip-components=1
    touch "$SOURCE_ROOT/.mpv-$SHA256-$PATCH_SHA256"
fi
if (cd "$SOURCE_DIR" && patch --dry-run --fuzz=0 --reverse -p1 < "$PATCH_FILE") >/dev/null 2>&1; then
    echo "[mpv] akaOS patch already applied"
elif (cd "$SOURCE_DIR" && patch --dry-run --fuzz=0 -p1 < "$PATCH_FILE") >/dev/null 2>&1; then
    (cd "$SOURCE_DIR" && patch --no-backup-if-mismatch --fuzz=0 -p1 < "$PATCH_FILE")
else
    echo "[mpv] source does not match tools/mpv-akaos.patch; remove $SOURCE_ROOT and retry" >&2
    (cd "$SOURCE_DIR" && patch --dry-run --fuzz=0 -p1 < "$PATCH_FILE") >&2 || true
    exit 1
fi

PRIVATE_LIB_DIR="$WORKROOT/target-libs"
mkdir -p "$PRIVATE_LIB_DIR"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/libc.so"
ln -sfn "$BUILD_DIR/libm.so.6" "$PRIVATE_LIB_DIR/libm.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/libpthread.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/libdl.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/librt.so"

COMMON_CFLAGS=(
    -O2 -g0 -ffunction-sections -fdata-sections
    -fstack-protector-strong -fPIC -D_FORTIFY_SOURCE=2
    -fno-strict-aliasing -fno-omit-frame-pointer
    -ffile-prefix-map="$ROOT_DIR"=/akaos
    -ffile-prefix-map="$WORKROOT"=/akaos-mpv-build
)
COMMON_CPPFLAGS=(
    -D__AKAOS__ -D_GNU_SOURCE -D_FILE_OFFSET_BITS=64 -D_REENTRANT
    -I"$GRAPHICS_SYSROOT/usr/local/include"
)
COMMON_LDFLAGS=(
    -nostdlib -fuse-ld=lld
    -Wl,--no-undefined -Wl,--gc-sections
    -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack
    -Wl,-s -Wl,--strip-all
    -L"$PRIVATE_LIB_DIR" -L"$GRAPHICS_SYSROOT/usr/local/lib" -L"$BUILD_DIR"
    -Wl,--no-as-needed "$BUILD_DIR/libm.so.6" "$BUILD_DIR/libc.so.6" -Wl,--as-needed
)

verify_library() {
    local library="$1" soname="$2"
    local header programs dynamic sections dynsyms needed
    if [[ ! -f "$library" ]]; then
        echo "[mpv] install did not produce $library" >&2
        exit 1
    fi
    header="$(llvm-readelf -hW "$library")"
    programs="$(llvm-readelf -lW "$library")"
    dynamic="$(llvm-readelf -dW "$library")"
    sections="$(llvm-readelf -SW "$library")"
    dynsyms="$(llvm-readelf --dyn-syms -W "$library")"
    needed="$(sed -n 's/.*Shared library: \[\(.*\)\]/\1/p' <<<"$dynamic")"
    if ! grep -Eq 'Class:[[:space:]]+ELF64' <<<"$header" || \
       ! grep -Eq 'Type:[[:space:]]+DYN' <<<"$header" || \
       ! grep -Eq 'Machine:[[:space:]]+Advanced Micro Devices X86-64' <<<"$header" || \
       ! grep -Fq "Library soname: [$soname]" <<<"$dynamic" || \
       ! grep -q 'GNU_RELRO' <<<"$programs" || \
       ! grep -Eq '\(BIND_NOW\)|\(FLAGS_1\).*[[:space:]]NOW([[:space:]]|$)' <<<"$dynamic" || \
       ! grep -Eq 'GNU_STACK.*[[:space:]]RW[[:space:]]+0x' <<<"$programs" || \
       grep -Eq '[[:space:]]\.symtab[[:space:]]' <<<"$sections" || \
       ! grep -q '__stack_chk_fail' <<<"$dynsyms"; then
        echo "[mpv] output has an invalid ABI or lacks required ELF hardening: $library" >&2
        exit 1
    fi
    if grep -Eq '\((RPATH|RUNPATH)\)|GLIBC_' <<<"$dynamic" || \
       grep -Eq '(^|/)(libstdc\+\+|libgcc_s|libpthread\.so\.0|libdl\.so\.2|librt\.so\.1)' <<<"$needed" || \
       grep -Eq '^/' <<<"$needed"; then
        echo "[mpv] output contains a host runtime dependency or rpath: $library ($needed)" >&2
        exit 1
    fi
    echo "[PASS] $soname: ELF64 x86_64, full RELRO/NOW, NX stack, stripped, stack protector"
}

SCRIPT_SHA256="$(sha256sum "${BASH_SOURCE[0]}" | cut -d' ' -f1)"
WRAPPER_SHA256="$(sha256sum "$CC_WRAPPER" | cut -d' ' -f1)"
LINK_WRAPPER_SHA256="$(sha256sum "$LINK_WRAPPER" | cut -d' ' -f1)"
LIBASS_SIGNATURE="$LIBASS_SHA256:$SCRIPT_SHA256:$WRAPPER_SHA256:$LINK_WRAPPER_SHA256"
LIBASS_SIGNATURE_SHA256="$(printf '%s\n' "$LIBASS_SIGNATURE" | sha256sum | cut -d' ' -f1)"
LIBASS_STAMP="$LIBASS_BUILD/.akaos-target-$LIBASS_SIGNATURE_SHA256"
if [[ ! -f "$LIBASS_BUILD/Makefile" || ! -f "$LIBASS_STAMP" ]]; then
    echo "[mpv] configuring libass $LIBASS_VERSION for akaOS x86_64"
    rm -rf "$LIBASS_BUILD"
    mkdir -p "$LIBASS_BUILD"
    (
        cd "$LIBASS_BUILD"
        env \
            CC="$LINK_WRAPPER" CFLAGS="${COMMON_CFLAGS[*]}" \
            CPPFLAGS="${COMMON_CPPFLAGS[*]}" LDFLAGS="${COMMON_LDFLAGS[*]} -Wl,-e,main" LIBS= \
            PKG_CONFIG_LIBDIR="$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig:$GRAPHICS_SYSROOT/usr/local/share/pkgconfig:$GRAPHICS_SYSROOT/usr/lib/pkgconfig" \
            PKG_CONFIG_SYSROOT_DIR="$GRAPHICS_SYSROOT" \
            "$LIBASS_SOURCE/configure" \
                --build=x86_64-pc-linux-gnu --host="$HOST" \
                --prefix=/usr/local --libdir=/usr/local/lib \
                --enable-shared --disable-static --with-pic \
                --disable-asm --disable-test --disable-compare \
                --disable-profile --disable-fuzz
    ) >"$LOG_DIR/libass-configure.log" 2>&1 || fail_log "$LOG_DIR/libass-configure.log"
    touch "$LIBASS_STAMP"
fi
echo "[mpv] building libass $LIBASS_VERSION"
make -C "$LIBASS_BUILD" -j"$JOBS" >"$LOG_DIR/libass-build.log" 2>&1 || fail_log "$LOG_DIR/libass-build.log"
DESTDIR="$LIBASS_STAGE" make -C "$LIBASS_BUILD" install >"$LOG_DIR/libass-install.log" 2>&1 || fail_log "$LOG_DIR/libass-install.log"
mkdir -p "$GRAPHICS_SYSROOT/usr/local"
for subtree in include lib; do
    if [[ -d "$LIBASS_STAGE/usr/local/$subtree" ]]; then
        mkdir -p "$GRAPHICS_SYSROOT/usr/local/$subtree"
        cp -a "$LIBASS_STAGE/usr/local/$subtree/." "$GRAPHICS_SYSROOT/usr/local/$subtree/"
    fi
done
verify_library "$GRAPHICS_SYSROOT/usr/local/lib/libass.so.9" libass.so.9

CROSS_FILE="$WORKROOT/mpv-x86_64-akaos.ini"
cat >"$CROSS_FILE" <<EOF
[binaries]
c = ['$LINK_WRAPPER']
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

[built-in options]
c_args = ['-O2', '-g0', '-ffunction-sections', '-fdata-sections', '-fstack-protector-strong', '-fPIC', '-D_FORTIFY_SOURCE=2', '-fno-strict-aliasing', '-fno-omit-frame-pointer', '-D__AKAOS__', '-D_GNU_SOURCE', '-D_FILE_OFFSET_BITS=64', '-D_REENTRANT', '-nostdinc', '-idirafter$LLVM_RESOURCE_DIR', '-idirafter$ROOT_DIR/sdk/include', '-idirafter$ROOT_DIR/userspace/libc/include', '-I$GRAPHICS_SYSROOT/usr/local/include', '-I$GRAPHICS_SYSROOT/usr/local/include/freetype2', '-I$GRAPHICS_SYSROOT/usr/local/include/fontconfig', '-ffile-prefix-map=$ROOT_DIR=/akaos', '-ffile-prefix-map=$WORKROOT=/akaos-mpv-build']
c_link_args = ['-nostdlib', '-fuse-ld=lld', '-Wl,--no-undefined', '-Wl,--gc-sections', '-Wl,-e,main', '-Wl,-z,relro', '-Wl,-z,now', '-Wl,-z,noexecstack', '-Wl,-s', '-Wl,--strip-all', '-L$PRIVATE_LIB_DIR', '-L$GRAPHICS_SYSROOT/usr/local/lib', '-L$BUILD_DIR', '-Wl,--no-as-needed', '$BUILD_DIR/libm.so.6', '$BUILD_DIR/libc.so.6', '-Wl,--as-needed']
EOF

export PKG_CONFIG_LIBDIR="$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig:$GRAPHICS_SYSROOT/usr/local/share/pkgconfig:$GRAPHICS_SYSROOT/usr/lib/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$GRAPHICS_SYSROOT"
for package in libavcodec libavformat libavutil libavfilter libswresample libswscale libass; do
    if ! pkg-config --exists "$package"; then
        echo "[mpv] pkg-config cannot find prerequisite $package" >&2
        exit 2
    fi
done

TARGET_SIGNATURE="$SHA256:$PATCH_SHA256:$LIBASS_SIGNATURE:$SCRIPT_SHA256:$WRAPPER_SHA256"
TARGET_SIGNATURE_SHA256="$(printf '%s\n' "$TARGET_SIGNATURE" | sha256sum | cut -d' ' -f1)"
TARGET_STAMP="$TARGET_BUILD/.akaos-target-$TARGET_SIGNATURE_SHA256"
MESON_ARGS=(
    --cross-file "$CROSS_FILE"
    --prefix=/usr/local --libdir=lib --includedir=include
    --buildtype=release --wrap-mode=nofallback -Ddefault_library=shared
    -Dcplayer=false -Dlibmpv=true -Dbuild-date=false -Dtests=false
    -Dgpl=true -Dta-leak-report=false
    -Dcdda=disabled -Dcplugins=disabled -Ddvbin=disabled -Ddvdnav=disabled
    -Diconv=disabled -Djavascript=disabled -Dlcms2=disabled -Dlibarchive=disabled
    -Dlibavdevice=disabled -Dlibbluray=disabled -Dlua=disabled
    -Drubberband=disabled -Dstdatomic=disabled -Duchardet=disabled
    -Dvapoursynth=disabled -Dvector=disabled -Dzimg=disabled -Dzlib=enabled
    -Dalsa=disabled -Daudiounit=disabled -Dcoreaudio=disabled
    -Djack=disabled -Dopenal=disabled -Dopensles=disabled -Doss-audio=disabled
    -Dpipewire=disabled -Dpulse=disabled -Dsdl2-audio=disabled -Dsndio=disabled
    -Dwasapi=disabled
    -Dcaca=disabled -Dcocoa=disabled -Dd3d11=disabled -Ddirect3d=disabled
    -Ddmabuf-wayland=disabled -Ddrm=disabled -Degl=disabled -Degl-android=disabled
    -Degl-angle=disabled -Degl-angle-lib=disabled -Degl-angle-win32=disabled
    -Degl-drm=disabled -Degl-wayland=disabled -Degl-x11=disabled -Dgbm=disabled
    -Dgl=disabled -Dgl-cocoa=disabled -Dgl-dxinterop=disabled -Dgl-win32=disabled
    -Dgl-x11=disabled -Djpeg=disabled -Dlibplacebo=disabled -Dlibplacebo-next=disabled
    -Drpi=disabled -Dsdl2-video=disabled -Dshaderc=disabled -Dsixel=disabled
    -Dspirv-cross=disabled -Dplain-gl=disabled -Dvdpau=disabled
    -Dvdpau-gl-x11=disabled -Dvaapi=disabled -Dvaapi-drm=disabled
    -Dvaapi-wayland=disabled -Dvaapi-x11=disabled -Dvaapi-x-egl=disabled
    -Dvulkan=disabled -Dwayland=disabled -Dx11=disabled -Dxv=disabled
    -Dandroid-media-ndk=disabled -Dcuda-hwaccel=disabled -Dcuda-interop=disabled
    -Dd3d-hwaccel=disabled -Dd3d9-hwaccel=disabled -Dgl-dxinterop-d3d9=disabled
    -Dios-gl=disabled -Drpi-mmal=disabled -Dvideotoolbox-gl=disabled
    -Dvulkan-interop=disabled
    -Dhtml-build=disabled -Dmanpage-build=disabled -Dpdf-build=disabled
)
if [[ ! -f "$TARGET_BUILD/meson-private/coredata.dat" || ! -f "$TARGET_STAMP" ]]; then
    echo "[mpv] configuring libmpv $VERSION for akaOS x86_64"
    rm -rf "$TARGET_BUILD"
    mkdir -p "$TARGET_BUILD"
    meson setup "${MESON_ARGS[@]}" "$TARGET_BUILD" "$SOURCE_DIR" \
        >"$LOG_DIR/configure.log" 2>&1 || fail_log "$LOG_DIR/configure.log"
    touch "$TARGET_STAMP"
fi

echo "[mpv] building libmpv $VERSION"
ninja -C "$TARGET_BUILD" -j "$JOBS" >"$LOG_DIR/build.log" 2>&1 || fail_log "$LOG_DIR/build.log"
echo "[mpv] installing libmpv $VERSION into the private stage"
DESTDIR="$STAGE" meson install -C "$TARGET_BUILD" --no-rebuild \
    >"$LOG_DIR/install.log" 2>&1 || fail_log "$LOG_DIR/install.log"

mkdir -p "$GRAPHICS_SYSROOT/usr/local"
for subtree in include lib share; do
    if [[ -d "$STAGE/usr/local/$subtree" ]]; then
        mkdir -p "$GRAPHICS_SYSROOT/usr/local/$subtree"
        cp -a "$STAGE/usr/local/$subtree/." "$GRAPHICS_SYSROOT/usr/local/$subtree/"
    fi
done

LIBMPV_LIB="$GRAPHICS_SYSROOT/usr/local/lib/libmpv.so.2"
verify_library "$LIBMPV_LIB" libmpv.so.2
for required_file in \
    "$GRAPHICS_SYSROOT/usr/local/include/mpv/client.h" \
    "$GRAPHICS_SYSROOT/usr/local/include/mpv/render.h" \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/mpv.pc" \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/libass.pc"; do
    if [[ ! -f "$required_file" ]]; then
        echo "[mpv] install is missing $required_file" >&2
        exit 1
    fi
done
if [[ "$(cat "$SOURCE_DIR/VERSION")" != "$VERSION" ]]; then
    echo "[mpv] source release version does not match $VERSION" >&2
    exit 1
fi
for required_config in HAVE_AKAOS_AUDIO HAVE_LIBASS; do
    if ! grep -Eq "^#define $required_config[[:space:]]+1" "$TARGET_BUILD/config.h"; then
        echo "[mpv] configured build is missing $required_config" >&2
        exit 1
    fi
done
for disabled_config in HAVE_GL HAVE_VULKAN HAVE_LIBPLACEBO HAVE_LUA; do
    if ! grep -Eq "^#define $disabled_config[[:space:]]+0" "$TARGET_BUILD/config.h"; then
        echo "[mpv] optional backend $disabled_config was not disabled" >&2
        exit 1
    fi
done

MPV_VERSION="$(pkg-config --modversion mpv)"
LIBASS_PKG_VERSION="$(pkg-config --modversion libass)"
if [[ "$MPV_VERSION" != "2.1.0" || "$LIBASS_PKG_VERSION" != "$LIBASS_VERSION" ]]; then
    echo "[mpv] pkg-config version verification failed: mpv=$MPV_VERSION libass=$LIBASS_PKG_VERSION" >&2
    exit 1
fi
echo "[PASS] pkg-config mpv $MPV_VERSION"
echo "[PASS] pkg-config libass $LIBASS_PKG_VERSION"
MPV_CFLAGS="$(pkg-config --cflags mpv)"
MPV_LIBS="$(pkg-config --libs mpv)"
if [[ "$MPV_CFLAGS" != *"$GRAPHICS_SYSROOT/usr/local/include"* || \
      "$MPV_LIBS" != *"-lmpv"* || "$MPV_LIBS" == *libstdc++* || \
      "$MPV_LIBS" == *"$WORKROOT"* ]]; then
    echo "[mpv] pkg-config metadata is not self-contained: $MPV_CFLAGS $MPV_LIBS" >&2
    exit 1
fi

mpv_syms="$(llvm-nm -D --defined-only "$LIBMPV_LIB")"
check_symbol() {
    local symbol="$1"
    if ! grep -Eq "[[:space:]]$symbol(@@|$)" <<<"$mpv_syms"; then
        echo "[mpv] libmpv does not export $symbol" >&2
        exit 1
    fi
}
for symbol in mpv_create mpv_initialize mpv_terminate_destroy mpv_set_option_string \
    mpv_command mpv_get_property mpv_observe_property mpv_wait_event \
    mpv_render_context_create mpv_render_context_render mpv_client_api_version; do
    check_symbol "$symbol"
done

echo "[DONE] Upstream libmpv $VERSION and libass $LIBASS_VERSION installed in $GRAPHICS_SYSROOT/usr/local"

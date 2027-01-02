#!/usr/bin/env bash
set -Eeuo pipefail
export LC_ALL=C

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCE_ROOT="$ROOT_DIR/onyx"
EXT4_ROOT="${AKAOS_EXT4_ROOT:-$HOME/.cache/akaos/onyx-ext4}"
BUILD_SOURCE_ROOT="$EXT4_ROOT/onyx"
BUILD_ROOT="${AKAOS_ONYX_BUILD_ROOT:-$HOME/.cache/akaos/onyx-build}"
SYSROOT="$ROOT_DIR/build/upstream-sysroot/graphics-x86_64"
STAGE="${AKAOS_ONYX_STAGE:-$BUILD_ROOT/stage}"
JOBS="${AKAOS_ONYX_JOBS:-4}"
STAGE_ARG="all"

usage() {
    printf 'Usage: %s [--stage all|deps|toolkit|framework|qt-plugins|icons|wallpapers|core|filemanager|terminal|apps|compositor|verify] [--configure-only]\n' "$0"
}

CONFIGURE_ONLY=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --stage)
            [[ $# -ge 2 ]] || { usage >&2; exit 2; }
            STAGE_ARG="$2"
            shift 2
            ;;
        --configure-only) CONFIGURE_ONLY=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done

case "$STAGE_ARG" in
    --stage) STAGE_ARG=all ;;
    all|deps|toolkit|framework|qt-plugins|icons|wallpapers|core|filemanager|terminal|apps|compositor|verify) ;;
    *) echo "Unknown Onyx stage: $STAGE_ARG" >&2; usage >&2; exit 2 ;;
esac

if [[ "$(uname -s)" != Linux ]]; then
    echo "Onyx compilation must run in Ubuntu WSL; source fetches and Git operations stay on the Windows host." >&2
    exit 2
fi
if [[ ! "$JOBS" =~ ^[1-9][0-9]*$ ]]; then
    echo "AKAOS_ONYX_JOBS must be a positive integer" >&2
    exit 2
fi
for tool in clang clang++ ld.lld llvm-ar llvm-strip cmake ninja pkg-config msgfmt python3; do
    command -v "$tool" >/dev/null 2>&1 || { echo "Missing Onyx build tool: $tool" >&2; exit 2; }
done
for file in libc.so.6 libm.so.6 libc++.so.1 libc++abi.so.1 libunwind.so.1 user-dynamic-crt0.o; do
    [[ -f "$ROOT_DIR/build/$file" ]] || { echo "Missing akaOS runtime prerequisite: build/$file; run build.sh first" >&2; exit 2; }
done
for repo in onyx-toolkit onyx-framework onyx-core onyx-compositor filemanager icons wallpapers settings terminal text-editor calculator calendar system-monitor video-player preview qt-plugins; do
    [[ -f "$SOURCE_ROOT/$repo/CMakeLists.txt" || -d "$SOURCE_ROOT/$repo" ]] || {
        echo "Missing whitelisted Onyx source: $repo; run tools/fetch-onyx-sources.sh on Windows" >&2
        exit 2
    }
done

unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH PKG_CONFIG_PATH
WAYLAND_HOST_PC_DIR="$ROOT_DIR/build/host-tools/wayland-1.26.0/lib/pkgconfig"
if [[ ! -f "$WAYLAND_HOST_PC_DIR/wayland-scanner.pc" ]]; then
    mkdir -p "$WAYLAND_HOST_PC_DIR"
    cat >"$WAYLAND_HOST_PC_DIR/wayland-scanner.pc" <<'PC'
Name: Wayland Scanner
Description: Wayland scanner
Version: 1.26.0
wayland_scanner=wayland-scanner
PC
fi
export PKG_CONFIG_LIBDIR="$SYSROOT/usr/local/lib/pkgconfig:$SYSROOT/usr/local/share/pkgconfig:$SYSROOT/usr/lib/pkgconfig:$SYSROOT/usr/share/pkgconfig:$WAYLAND_HOST_PC_DIR"
export PKG_CONFIG_SYSROOT_DIR="$SYSROOT"
export PATH="$ROOT_DIR/build/host-tools/wayland-1.26.0/bin:$ROOT_DIR/tools/wayland-host/bin:$PATH"

if [[ ! -f "$SOURCE_ROOT/onyx-toolkit/CMakeLists.txt" ]]; then
    bash "$ROOT_DIR/tools/fetch-onyx-sources.sh"
fi
mkdir -p "$BUILD_ROOT" "$STAGE" "$EXT4_ROOT/sdk" "$EXT4_ROOT/libc" "$EXT4_ROOT/shim" "$EXT4_ROOT/cxx" "$EXT4_ROOT/sys/usr/include" "$EXT4_ROOT/sys/usr/local/include" "$EXT4_ROOT/onyx"
python3 "$ROOT_DIR/tools/patch-onyx-privacy.py" "$SOURCE_ROOT"
python3 "$ROOT_DIR/tools/patch-onyx-akaos.py" "$SOURCE_ROOT"
bash "$ROOT_DIR/tools/validate-onyx-translations.sh"
bash "$ROOT_DIR/tools/install-onyx-translations.sh" "$SYSROOT"
export AKAOS_EXT4_ROOT="$EXT4_ROOT"

sync_ext4_headers() {
    rsync -a --delete "$ROOT_DIR/sdk/include/" "$EXT4_ROOT/sdk/include/"
    rsync -a --delete "$ROOT_DIR/userspace/libc/include/" "$EXT4_ROOT/libc/include/"
    rsync -a --delete "$ROOT_DIR/xscore/include/shim/" "$EXT4_ROOT/shim/"
    mkdir -p "$SYSROOT/usr/include" "$SYSROOT/usr/local/include"
    if [[ ! -f "$EXT4_ROOT/.sys-headers-synced" ]]; then
        rsync -a --delete "$ROOT_DIR/build/cxx-runtime/llvm-21.1.8/x86_64/include/" "$EXT4_ROOT/cxx/include/"
        rsync -a --delete "$SYSROOT/usr/include/" "$EXT4_ROOT/sys/usr/include/"
        rsync -a --delete "$SYSROOT/usr/local/include/" "$EXT4_ROOT/sys/usr/local/include/"
        if [[ -n "$(find "$SYSROOT/usr/include" "$SYSROOT/usr/local/include" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null)" ]]; then
            : > "$EXT4_ROOT/.sys-headers-synced"
        fi
    fi
}
sync_ext4_onyx_headers() {
    for d in "$SYSROOT/usr/include/"onyx*; do
        [[ -d "$d" ]] || continue
        mkdir -p "$EXT4_ROOT/sys/usr/include/$(basename "$d")"
        rsync -a --delete "$d/" "$EXT4_ROOT/sys/usr/include/$(basename "$d")/"
    done
}
sync_ext4_repo() {
    local repo="$1"
    mkdir -p "$BUILD_SOURCE_ROOT/$repo"
    rsync -a --delete --exclude='.git' --exclude='third_party/skia' --exclude='third_party/pdfium' \
        "$SOURCE_ROOT/$repo/" "$BUILD_SOURCE_ROOT/$repo/"
    if [[ -d "$SOURCE_ROOT/$repo/third_party/skia" && ! -f "$BUILD_SOURCE_ROOT/$repo/third_party/skia/BUILD.gn" ]]; then
        rsync -a "$SOURCE_ROOT/$repo/third_party/skia/" "$BUILD_SOURCE_ROOT/$repo/third_party/skia/"
    fi
    if [[ -d "$SOURCE_ROOT/$repo/third_party/pdfium" && ! -f "$BUILD_SOURCE_ROOT/$repo/third_party/pdfium/public/fpdfview.h" ]]; then
        rsync -a "$SOURCE_ROOT/$repo/third_party/pdfium/" "$BUILD_SOURCE_ROOT/$repo/third_party/pdfium/"
    fi
}
if [[ "$STAGE_ARG" != deps && "$STAGE_ARG" != verify ]]; then
    sync_ext4_headers
fi

for repo in onyx-toolkit onyx-framework onyx-core onyx-compositor filemanager settings terminal text-editor calculator calendar system-monitor video-player preview qt-plugins; do
    if [[ -d "$SOURCE_ROOT/$repo/po" ]]; then
        for catalog in "$SOURCE_ROOT/$repo/po/"*.po; do
            [[ -f "$catalog" ]] || continue
            msgfmt --check -o /dev/null "$catalog"
        done
    fi
done

run_stage() {
    local name="$1"
    shift
    if [[ "$STAGE_ARG" == all || "$STAGE_ARG" == "$name" || ( "$STAGE_ARG" == verify && "$name" == verify ) ]]; then
        echo "[ONYX] $name"
        "$@"
    fi
}

require_modules() {
    local module
    for module in "$@"; do
        pkg-config --exists "$module" || {
            echo "Onyx target dependency missing: $module" >&2
            echo "Build it into $SYSROOT before running this stage." >&2
            return 1
        }
    done
}

ensure_dep_module() {
    local module="$1"
    local script="$2"
    if [[ "${AKAOS_ONYX_REBUILD_DEPS:-0}" == "1" ]] || ! pkg-config --exists "$module" 2>/dev/null; then
        [[ ! -f "$ROOT_DIR/tools/$script" ]] || bash "$ROOT_DIR/tools/$script"
    fi
}

ensure_dep_lib() {
    local file="$1"
    local script="$2"
    if [[ "${AKAOS_ONYX_REBUILD_DEPS:-0}" == "1" || ! -e "$file" ]]; then
        [[ ! -f "$ROOT_DIR/tools/$script" ]] || bash "$ROOT_DIR/tools/$script"
    fi
}

build_deps() {
    # akaOS libc.so.6 provides iconv() natively; stage an empty libiconv.a stub for upstream -liconv checks.
    local iconv_stub="$ROOT_DIR/build/upstream-sysroot/glib-x86_64/usr/lib/libiconv.a"
    if [[ ! -f "$iconv_stub" ]]; then
        mkdir -p "$(dirname "$iconv_stub")" "$SYSROOT/usr/lib"
        llvm-ar rcs "$iconv_stub"
        cp -f "$iconv_stub" "$SYSROOT/usr/lib/libiconv.a"
    fi
    ensure_dep_module libpcre2-8 build-upstream-pcre2-10.49.sh
    ensure_dep_module zlib build-upstream-zlib.sh
    ensure_dep_module expat build-upstream-expat.sh
    ensure_dep_module libpng build-upstream-libpng.sh
    ensure_dep_module libjpeg build-upstream-libjpeg-turbo.sh
    ensure_dep_module libtiff-4 build-upstream-libtiff.sh
    ensure_dep_module glib-2.0 build-upstream-glib.sh
    ensure_dep_module gdk-pixbuf-2.0 build-upstream-gdk-pixbuf.sh
    if [[ "${AKAOS_ONYX_REBUILD_DEPS:-0}" == "1" ]] || ! pkg-config --exists freetype2 2>/dev/null; then
        bash "$ROOT_DIR/tools/build-upstream-cairo.sh" --prep-only
        bash "$ROOT_DIR/tools/build-upstream-freetype.sh"
    fi
    ensure_dep_module harfbuzz build-upstream-harfbuzz.sh
    ensure_dep_module fontconfig build-upstream-fontconfig.sh
    if [[ "${AKAOS_ONYX_REBUILD_DEPS:-0}" == "1" ]] || ! pkg-config --exists x11 xft 2>/dev/null; then
        AKAOS_X11_PACKAGES="xorg-macros,xtrans,xorgproto,libpthread-stubs,libXau,libXdmcp,xcb-proto,libxcb,libX11,libXext,libXrender,libXft" \
            bash "$ROOT_DIR/tools/build-upstream-x11.sh"
    fi
    ensure_dep_module cairo-xlib build-upstream-cairo-freetype.sh
    ensure_dep_module fribidi build-upstream-fribidi.sh
    ensure_dep_module pango build-upstream-pango.sh
    ensure_dep_module wayland-client build-upstream-wayland.sh
    ensure_dep_lib "$SYSROOT/usr/local/share/pkgconfig/wayland-protocols.pc" build-upstream-wayland-protocols.sh
    ensure_dep_module xkbcommon build-upstream-xkbcommon.sh
    ensure_dep_module icu-uc build-upstream-icu.sh
    ensure_dep_module egl build-upstream-mesa.sh
    ensure_dep_module dbus-1 build-upstream-libdbus.sh
    ensure_dep_module libsystemd build-sd-bus-compat.sh
    if [[ ! -x "$ROOT_DIR/build/onyx-dependencies/ghostty-vt/zig-x86_64-linux-0.17.1/zig" || ! -d "$ROOT_DIR/build/onyx-dependencies/ghostty-vt/libghostty-vt-1.0.1" ]]; then
        bash "$ROOT_DIR/tools/fetch-onyx-dependencies.sh"
    fi
    ensure_dep_module onyx-ghostty-vt build-ghostty-vt.sh
    ensure_dep_module libwebp build-upstream-webp.sh
    ensure_dep_module libheif build-upstream-heif.sh
    ensure_dep_module libjxl build-upstream-jxl.sh
    require_modules wayland-client wayland-server fontconfig freetype2 harfbuzz xkbcommon \
        egl glesv2 libsystemd icu-uc icu-i18n libpng libwebp libwebpdemux libtiff-4 libheif \
        libjxl libjxl_threads zlib libjpeg expat libpcre2-8 onyx-ghostty-vt
}

configure_project() {
    local repo="$1"
    shift
    sync_ext4_repo "$repo"
    local source="$BUILD_SOURCE_ROOT/$repo"
    local build="$BUILD_ROOT/$repo"
    mkdir -p "$build"
    cmake -S "$source" -B "$build" -G Ninja \
        -DCMAKE_TOOLCHAIN_FILE="$ROOT_DIR/tools/akaos-onyx-toolchain.cmake" \
        -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTING=OFF \
        -DCMAKE_INSTALL_PREFIX=/usr "$@"
}

build_project() {
    local repo="$1"
    shift
    configure_project "$repo" "$@"
    if [[ "$CONFIGURE_ONLY" == 0 ]]; then
        cmake --build "$BUILD_ROOT/$repo" --parallel "$JOBS"
        DESTDIR="$SYSROOT" cmake --install "$BUILD_ROOT/$repo"
        sync_ext4_onyx_headers
    fi
}

build_toolkit() {
    build_deps
    sync_ext4_headers
    if [[ ! -f "$SOURCE_ROOT/onyx-toolkit/third_party/skia/BUILD.gn" ]]; then
        bash "$ROOT_DIR/tools/fetch-onyx-dependencies.sh"
    fi
    if [[ ! -f "$SOURCE_ROOT/onyx-toolkit/third_party/skia/bin/gn" ]]; then
        (cd "$SOURCE_ROOT/onyx-toolkit/third_party/skia" && python3 bin/fetch-gn)
    fi
    chmod +x "$SOURCE_ROOT/onyx-toolkit/third_party/skia/bin/gn" || true
    if [[ -f "$BUILD_SOURCE_ROOT/onyx-toolkit/third_party/skia/bin/gn" ]]; then
        chmod +x "$BUILD_SOURCE_ROOT/onyx-toolkit/third_party/skia/bin/gn"
    fi
    python3 "$ROOT_DIR/tools/patch-onyx-skia.py" "$SOURCE_ROOT/onyx-toolkit"
    build_project onyx-toolkit -DAKAOS_TOOL_ROOT="$ROOT_DIR/tools"
}

build_framework() {
    if [[ ! -f "$SYSROOT/usr/lib/cmake/OnyxToolkit/OnyxToolkitConfig.cmake" ]]; then
        echo "Onyx toolkit is not installed; build the toolkit stage first" >&2
        return 1
    fi
    if [[ ! -f "$SOURCE_ROOT/onyx-framework/third_party/pdfium/public/fpdfview.h" ]]; then
        bash "$ROOT_DIR/tools/fetch-onyx-dependencies.sh"
    fi
    ensure_dep_module lcms2 build-upstream-lcms2.sh
    ensure_dep_module libopenjp2 build-upstream-openjpeg.sh
    ensure_dep_lib "$SYSROOT/usr/local/lib/libhwy.so.1" build-upstream-highway.sh
    ensure_dep_module absl_flat_hash_set build-upstream-abseil.sh
    # Install native libaka_audio + pkg-config metadata (zero PipeWire/WirePlumber bloat).
    mkdir -p "$SYSROOT/usr/local/lib/pkgconfig" "$SYSROOT/usr/local/include/akaos"
    if [[ -f "$ROOT_DIR/build/libaka_audio.so" ]]; then
        cp -f "$ROOT_DIR/build/libaka_audio.so" "$SYSROOT/usr/local/lib/libaka_audio.so"
    else
        echo "Missing build/libaka_audio.so; run build.sh first" >&2
        return 1
    fi
    for hdr in audio.h audio_ipc.h aka_audio.h; do
        cp -f "$ROOT_DIR/sdk/include/akaos/$hdr" "$SYSROOT/usr/local/include/akaos/$hdr"
        cp -f "$ROOT_DIR/sdk/include/akaos/$hdr" "$EXT4_ROOT/sdk/include/akaos/$hdr"
    done
    cat >"$SYSROOT/usr/local/lib/pkgconfig/aka-audio.pc" <<'PC'
prefix=/usr/local
libdir=${prefix}/lib
includedir=${prefix}/include

Name: aka-audio
Description: akaOS lightweight audio daemon client library
Version: 1.0.0
Libs: -L${libdir} -laka_audio
Cflags: -I${includedir}
PC
    build_project onyx-framework
}

build_qt_plugins() {
    ensure_dep_module libxml-2.0 build-upstream-libxml2.sh
    ensure_dep_module librsvg-2.0 build-upstream-librsvg.sh
    local qt_root="${AKAOS_QT_ROOT:-$HOME/.cache/akaos/qt6.12.0}"
    local qt_target="$qt_root/build-target-x86_64-akaos"
    local qt_qml_target="$qt_root/build-target-qtdeclarative"
    local qt_host="$qt_root/build-host"
    local qt_qml_host="$qt_root/build-host-qtdeclarative"
    local qt_sysroot="$ROOT_DIR/build/upstream-sysroot/qtbase-6.12.0-x86_64/usr/local"
    if [[ ! -d "$qt_target/lib/cmake/Qt6" || ! -d "$qt_qml_target/lib/cmake/Qt6Quick" || ! -f "$qt_sysroot/lib/libQt6Quick.so" ]]; then
        bash "$ROOT_DIR/tools/build-upstream-qt6.sh"
    fi
    local cmake_extra=()
    if [[ -d "$qt_target/lib/cmake/Qt6" && -d "$qt_qml_target/lib/cmake/Qt6Quick" ]]; then
        export PATH="$qt_host/bin:$qt_qml_host/bin:$PATH"
        cmake_extra+=(
            "-DCMAKE_FIND_ROOT_PATH=$SYSROOT;$ROOT_DIR/build;$ROOT_DIR/build/cxx-runtime/llvm-21.1.8/x86_64;$qt_sysroot;$qt_target;$qt_qml_target;$qt_host;$qt_qml_host"
            "-DCMAKE_PREFIX_PATH=$SYSROOT/usr;$SYSROOT/usr/local;$qt_sysroot;$qt_target;$qt_qml_target;$qt_host;$qt_qml_host"
            "-DQT_ADDITIONAL_PACKAGES_PREFIX_PATH=$qt_qml_target"
            "-DQT_HOST_PATH=$qt_host"
            "-DQT_HOST_PATH_CMAKE_DIR=$qt_host/lib/cmake"
            "-DQt6_DIR=$qt_target/lib/cmake/Qt6"
            "-DQT_PATHS_EXECUTABLE=$ROOT_DIR/tools/qtpaths-akaos.sh"
            "-DWAYLAND_SCANNER_EXECUTABLE=$(command -v wayland-scanner)"
        )
        for qt_cmake_dir in "$qt_target"/lib/cmake/Qt6* "$qt_qml_target"/lib/cmake/Qt6*; do
            [[ -d "$qt_cmake_dir" ]] || continue
            qt_mod="$(basename "$qt_cmake_dir")"
            [[ "$qt_mod" != "Qt6" && "$qt_mod" != *Tools ]] || continue
            cmake_extra+=("-D${qt_mod}_DIR=$qt_cmake_dir")
        done
        for qt_cmake_dir in "$qt_host"/lib/cmake/Qt6* "$qt_qml_host"/lib/cmake/Qt6*; do
            [[ -d "$qt_cmake_dir" ]] || continue
            qt_mod="$(basename "$qt_cmake_dir")"
            [[ "$qt_mod" == *Tools || "$qt_mod" == "Qt6HostInfo" ]] || continue
            cmake_extra+=("-D${qt_mod}_DIR=$qt_cmake_dir")
        done
        # Ensure libQt6Quick.so.6 / libQt6Qml*.so.6 are staged in SYSROOT for runtime & link resolution
        for qt_lib in "$qt_qml_target"/lib/libQt6{Qml,Quick}*.so*; do
            [[ -e "$qt_lib" ]] || continue
            cp -an "$qt_lib" "$SYSROOT/usr/local/lib/" 2>/dev/null || true
        done
    fi
    build_project qt-plugins "${cmake_extra[@]}"
}
build_icons() {
    local repo=icons
    local build="$BUILD_ROOT/$repo"
    mkdir -p "$build"
    if [[ "${AKAOS_ONYX_REBUILD_ICONS:-0}" != "1" && -f "$SYSROOT/usr/share/icons/Onyx/index.theme" && -f "$SYSROOT/usr/share/icons/Onyx/icon-theme.cache" ]]; then
        echo "Reusing installed Onyx icon theme in $SYSROOT/usr/share/icons/Onyx"
        return 0
    fi
    if [[ -f "$SOURCE_ROOT/$repo/CMakeLists.txt" ]]; then
        build_project "$repo"
    else
        echo "Onyx icon source has no CMake project; installing its SVG theme directly."
        mkdir -p "$SYSROOT/usr/share/icons"
        cp -a "$SOURCE_ROOT/$repo/." "$SYSROOT/usr/share/icons/"
    fi
}
build_wallpapers() {
    build_project wallpapers
}
build_core() {
    ensure_dep_module libavcodec build-upstream-ffmpeg.sh
    ensure_dep_module libva build-upstream-libva.sh
    build_project onyx-core
}
build_filemanager() {
    ensure_dep_module libarchive build-upstream-libarchive.sh
    ensure_dep_module fuse3 build-upstream-fuse3.sh
    ensure_dep_module libssh build-upstream-libssh.sh
    ensure_dep_module smbclient build-upstream-smbclient.sh
    ensure_dep_module libmtp build-upstream-libmtp.sh
    ensure_dep_module libudev build-upstream-libudev.sh
    ensure_dep_module bzip2 build-upstream-bzip2.sh
    ensure_dep_module liblzma build-upstream-liblzma.sh
    ensure_dep_module lzfse build-upstream-lzfse.sh
    ensure_dep_module libzip build-upstream-libzip.sh
    build_project filemanager
}
build_terminal() {
    require_modules onyx-ghostty-vt
    build_project terminal
}
build_apps() {
    ensure_dep_module mpv build-upstream-mpv.sh
    ensure_dep_module libical build-upstream-libical.sh
    ensure_dep_module libcurl build-upstream-curl.sh
    ensure_dep_module pam build-upstream-pam.sh
    local repo
    for repo in settings text-editor calculator calendar system-monitor video-player preview; do
        build_project "$repo"
    done
}
build_compositor() {
    ensure_dep_module libseat build-upstream-libseat.sh
    ensure_dep_module libinput build-upstream-libinput.sh
    ensure_dep_module libudev build-upstream-libudev.sh
    ensure_dep_module pam build-upstream-pam.sh
    build_project onyx-compositor -DONYX_ENABLE_XWAYLAND=OFF
}
verify_onyx() {
    python3 "$ROOT_DIR/tools/test-onyx-privacy.py" \
        --source-root "$SOURCE_ROOT" --sysroot "$SYSROOT" --stage "$STAGE"
    local binary
    for binary in onyx-session onyx-compositor onyx-services onyx-filemanager \
                  onyx-terminal onyx-settings \
                  onyx-text-editor onyx-calculator onyx-calendar onyx-system-monitor \
                  onyx-video-player onyx-preview; do
        [[ -x "$SYSROOT/usr/bin/$binary" ]] || { echo "Missing Onyx binary: /usr/bin/$binary" >&2; return 1; }
    done
    for binary in onyx-filemanager-daemon onyx-mountd onyx-auth-helper onyx-screenrecorder; do
        [[ -x "$SYSROOT/usr/libexec/$binary" || -x "$SYSROOT/usr/bin/$binary" ]] || {
            echo "Missing Onyx libexec binary: $binary" >&2
            return 1
        }
    done
    if find "$SYSROOT/usr" -iname '*computer-use*' -o -iname '*computer-control*' | grep -q .; then
        echo "Onyx staging contains forbidden computer-control artifacts" >&2
        return 1
    fi
    local legacy_brand
    legacy_brand="$(python3 -c 'print(bytes.fromhex("6375746566697368").decode())')"
    if find "$SYSROOT/usr" "$STAGE" -iname "*${legacy_brand}*" | grep -q .; then
        echo "Onyx staging contains forbidden unbranded filenames" >&2
        return 1
    fi
    local onyx_elfs=()
    local candidate
    for candidate in "$SYSROOT"/usr/bin/onyx-* "$SYSROOT"/usr/libexec/onyx-* \
                     "$SYSROOT"/usr/lib/libonyx*.so* \
                     "$SYSROOT"/usr/local/plugins/imageformats/libqheif.so \
                     "$SYSROOT"/usr/local/plugins/imageformats/libqjxl.so \
                     "$SYSROOT"/usr/local/plugins/imageformats/libqsvg-rsvg.so \
                     "$SYSROOT"/usr/local/plugins/platformthemes/libonyxplatformtheme.so; do
        if [[ -e "$candidate" && ! -L "$candidate" ]] && head -c4 "$candidate" | grep -q $'\x7fELF'; then
            if grep -aqi "$legacy_brand" "$candidate"; then
                echo "Forbidden legacy branding string found in binary: $candidate" >&2
                return 1
            fi
            onyx_elfs+=("$candidate")
        fi
    done
    bash "$ROOT_DIR/tools/test-userspace-hardening.sh" "${onyx_elfs[@]}"
}

run_stage deps build_deps
run_stage toolkit build_toolkit
run_stage framework build_framework
run_stage qt-plugins build_qt_plugins
run_stage icons build_icons
run_stage wallpapers build_wallpapers
run_stage core build_core
run_stage filemanager build_filemanager
run_stage terminal build_terminal
run_stage apps build_apps
run_stage compositor build_compositor
run_stage verify verify_onyx

echo "[ONYX] stage complete: $STAGE_ARG"

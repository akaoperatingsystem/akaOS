#!/usr/bin/env bash
# Cross-build Qt 6.12.0 (qtbase + Wayland client + qtshadertools + qtdeclarative)
# for akaOS x86_64 from official Qt release archives.
set -euo pipefail
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH
unset PKG_CONFIG_PATH PKG_CONFIG_LIBDIR PKG_CONFIG_SYSROOT_DIR
unset CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS LIBS AR RANLIB LD STRIP
export LC_ALL=C TZ=UTC PYTHONDONTWRITEBYTECODE=1

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
QT_ROOT="${AKAOS_QT_ROOT:-$HOME/.cache/akaos/qt6.12.0}"
QT_SYSROOT="$BUILD_DIR/upstream-sysroot/qtbase-6.12.0-x86_64"
VERSION="6.12.0"
QTBASE_SHA256="a951bd163c7b80fc6b8c88d7668fb56abf91c152373e13c10666763238131307"
QTSHADERTOOLS_SHA256="c7d84f436e1aaef39fdcadebf2bd71bdf24dc69497e13f2e0198873cbbfea2ab"
QTDECLARATIVE_SHA256="311f3a2603e1973bb59baef9dfa740a376de713157d4782ee043681e889c9260"
BASE_URL="https://download.qt.io/official_releases/qt/6.12/$VERSION/submodules"
JOBS="${AKAOS_QT_BUILD_JOBS:-$(nproc 2>/dev/null || echo 4)}"

QTBASE_ARCHIVE="$QT_ROOT/qtbase-everywhere-src-$VERSION.tar.xz"
QTSHADERTOOLS_ARCHIVE="$QT_ROOT/qtshadertools-$VERSION/qtshadertools-everywhere-src-$VERSION.tar.xz"
QTDECLARATIVE_ARCHIVE="$QT_ROOT/qtdeclarative-$VERSION/qtdeclarative-everywhere-src-$VERSION.tar.xz"

QTBASE_SRC="$QT_ROOT/source"
QTSHADERTOOLS_SRC="$QT_ROOT/qtshadertools-$VERSION/source"
QTDECLARATIVE_SRC="$QT_ROOT/qtdeclarative-$VERSION/source"

HOST_BUILD="$QT_ROOT/build-host"
HOST_PREFIX="$QT_ROOT/host-prefix"
HOST_SHADER_BUILD="$QT_ROOT/build-host-qtshadertools"
HOST_DECL_BUILD="$QT_ROOT/build-host-qtdeclarative"

TARGET_BUILD="$QT_ROOT/build-target-x86_64-akaos"
TARGET_DECL_BUILD="$QT_ROOT/build-target-qtdeclarative"
TARGET_PREFIX="$QT_ROOT/target-prefix"

for command_name in curl sha256sum tar cmake ninja clang clang++ llvm-ar llvm-strip g++ python3 pkg-config; do
    command -v "$command_name" >/dev/null 2>&1 || {
        echo "Missing upstream Qt6 build tool: $command_name" >&2
        exit 2
    }
done
for required_file in \
    "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6" \
    "$BUILD_DIR/libc++.so.1" "$BUILD_DIR/libc++abi.so.1" "$BUILD_DIR/libunwind.so.1" \
    "$BUILD_DIR/user-dynamic-crt0.o" \
    "$ROOT_DIR/tools/qtbase-akaos-x86_64.cmake" \
    "$ROOT_DIR/tools/patch-upstream-qtbase.py" \
    "$ROOT_DIR/tools/patch-upstream-qtdeclarative.py"; do
    [[ -f "$required_file" ]] || {
        echo "Missing akaOS Qt6 prerequisite: $required_file" >&2
        exit 2
    }
done

fetch_archive() {
    local url="$1" expected="$2" destination="$3" temporary="$3.part"
    mkdir -p "$(dirname "$destination")"
    if [[ -s "$destination" ]] && printf '%s  %s\n' "$expected" "$destination" | sha256sum -c - >/dev/null 2>&1; then
        return
    fi
    rm -f "$temporary"
    curl -fL --retry 3 --max-time 1800 "$url" -o "$temporary"
    printf '%s  %s\n' "$expected" "$temporary" | sha256sum -c -
    mv "$temporary" "$destination"
}

export PKG_CONFIG_LIBDIR="$SYSROOT/usr/local/lib/pkgconfig:$SYSROOT/usr/lib/pkgconfig:$SYSROOT/usr/local/share/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$SYSROOT"
if ! pkg-config --exists wayland-client || [[ ! -x "$BUILD_DIR/host-tools/wayland-1.26.0/bin/wayland-scanner" ]]; then
    bash "$ROOT_DIR/tools/build-upstream-wayland.sh"
fi
if ! pkg-config --exists wayland-protocols; then
    bash "$ROOT_DIR/tools/build-upstream-wayland-protocols.sh"
fi
if ! pkg-config --exists xkbcommon; then
    bash "$ROOT_DIR/tools/build-upstream-xkbcommon.sh"
fi
if ! pkg-config --exists fontconfig; then
    bash "$ROOT_DIR/tools/build-upstream-fontconfig.sh"
fi
if ! pkg-config --exists harfbuzz; then
    bash "$ROOT_DIR/tools/build-upstream-harfbuzz.sh"
fi

WAYLAND_SCANNER="$BUILD_DIR/host-tools/wayland-1.26.0/bin/wayland-scanner"
[[ -x "$WAYLAND_SCANNER" ]] || WAYLAND_SCANNER="$(command -v wayland-scanner)"

mkdir -p "$QT_ROOT" "$HOST_BUILD" "$HOST_PREFIX" "$HOST_SHADER_BUILD" "$HOST_DECL_BUILD" \
    "$TARGET_BUILD" "$TARGET_DECL_BUILD" "$TARGET_PREFIX"

fetch_archive "$BASE_URL/qtbase-everywhere-src-$VERSION.tar.xz" "$QTBASE_SHA256" "$QTBASE_ARCHIVE"
fetch_archive "$BASE_URL/qtshadertools-everywhere-src-$VERSION.tar.xz" "$QTSHADERTOOLS_SHA256" "$QTSHADERTOOLS_ARCHIVE"
fetch_archive "$BASE_URL/qtdeclarative-everywhere-src-$VERSION.tar.xz" "$QTDECLARATIVE_SHA256" "$QTDECLARATIVE_ARCHIVE"

if [[ ! -f "$QTBASE_SRC/CMakeLists.txt" ]]; then
    rm -rf "$QTBASE_SRC"
    mkdir -p "$QTBASE_SRC"
    tar -xf "$QTBASE_ARCHIVE" -C "$QTBASE_SRC" --strip-components=1
fi
python3 "$ROOT_DIR/tools/patch-upstream-qtbase.py" "$QTBASE_SRC"

if [[ ! -f "$QTSHADERTOOLS_SRC/CMakeLists.txt" ]]; then
    rm -rf "$QTSHADERTOOLS_SRC"
    mkdir -p "$QTSHADERTOOLS_SRC"
    tar -xf "$QTSHADERTOOLS_ARCHIVE" -C "$QTSHADERTOOLS_SRC" --strip-components=1
fi
if [[ ! -f "$QTDECLARATIVE_SRC/CMakeLists.txt" ]]; then
    rm -rf "$QTDECLARATIVE_SRC"
    mkdir -p "$QTDECLARATIVE_SRC"
    tar -xf "$QTDECLARATIVE_ARCHIVE" -C "$QTDECLARATIVE_SRC" --strip-components=1
fi
python3 "$ROOT_DIR/tools/patch-upstream-qtdeclarative.py" "$QTDECLARATIVE_SRC"

# 1. Host QtBase + tools
if [[ ! -x "$HOST_BUILD/libexec/moc" || ! -x "$HOST_BUILD/libexec/qtwaylandscanner" ]]; then
    (
        cd "$HOST_BUILD"
        "$QTBASE_SRC/configure" \
            -prefix "$HOST_PREFIX" \
            -release -nomake tests -nomake examples -no-opengl -no-icu -no-openssl \
            -- -DAKAOS_QTWAYLANDSCANNER_HOST=ON -DAKAOS_WAYLAND_SCANNER="$WAYLAND_SCANNER"
    )
    cmake --build "$HOST_BUILD" --parallel "$JOBS"
    cmake --install "$HOST_BUILD"
fi

# 2. Host QtShaderTools (for host/target qtdeclarative)
if [[ ! -f "$HOST_BUILD/lib/cmake/Qt6ShaderToolsTools/Qt6ShaderToolsToolsConfig.cmake" ]]; then
    cmake -G Ninja -S "$QTSHADERTOOLS_SRC" -B "$HOST_SHADER_BUILD" \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_PREFIX_PATH="$HOST_BUILD" \
        -DCMAKE_INSTALL_PREFIX="$HOST_BUILD" \
        -DQT_BUILD_TESTS=OFF -DQT_BUILD_EXAMPLES=OFF
    cmake --build "$HOST_SHADER_BUILD" --parallel "$JOBS"
    cmake --install "$HOST_SHADER_BUILD"
fi

# 3. Host QtDeclarative tools
if [[ ! -x "$HOST_BUILD/libexec/qmltyperegistrar" ]]; then
    cmake -G Ninja -S "$QTDECLARATIVE_SRC" -B "$HOST_DECL_BUILD" \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_PREFIX_PATH="$HOST_BUILD" \
        -DCMAKE_INSTALL_PREFIX="$HOST_BUILD" \
        -DCMAKE_DISABLE_FIND_PACKAGE_Qt6Test=TRUE \
        -DCMAKE_DISABLE_FIND_PACKAGE_Qt6Widgets=TRUE \
        -DQT_BUILD_TESTS=OFF -DQT_BUILD_EXAMPLES=OFF
    cmake --build "$HOST_DECL_BUILD" --parallel "$JOBS"
    cmake --install "$HOST_DECL_BUILD"
fi

# 4. Target QtBase + QtWaylandClient for akaOS x86_64
if [[ ! -f "$TARGET_PREFIX/lib/libQt6Gui.so.$VERSION" || ! -f "$TARGET_PREFIX/lib/libQt6WaylandClient.so.$VERSION" ]]; then
    (
        cd "$TARGET_BUILD"
        "$QTBASE_SRC/configure" \
            -qt-host-path "$HOST_BUILD" \
            -prefix /usr/local \
            -extprefix "$TARGET_PREFIX" \
            -release -nomake tests -nomake examples -no-opengl -no-icu -no-openssl \
            -- \
            -DCMAKE_TOOLCHAIN_FILE="$ROOT_DIR/tools/qtbase-akaos-x86_64.cmake" \
            -DAKAOS_PROJECT_ROOT="$ROOT_DIR" \
            -DAKAOS_WAYLAND_SCANNER="$WAYLAND_SCANNER" \
            -DAKAOS_QTWAYLANDSCANNER="$HOST_BUILD/libexec/qtwaylandscanner"
    )
    cmake --build "$TARGET_BUILD" --parallel "$JOBS"
    cmake --install "$TARGET_BUILD"
fi

# 5. Target QtDeclarative (QtQuick + QuickPrivate) for akaOS x86_64
if [[ ! -f "$TARGET_DECL_BUILD/lib/libQt6Quick.so.$VERSION" ]]; then
    cmake -G Ninja -S "$QTDECLARATIVE_SRC" -B "$TARGET_DECL_BUILD" \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_TOOLCHAIN_FILE="$ROOT_DIR/tools/qtbase-akaos-x86_64.cmake" \
        -DAKAOS_PROJECT_ROOT="$ROOT_DIR" \
        -DQT_HOST_PATH="$HOST_BUILD" \
        -DQT_HOST_PATH_CMAKE_DIR="$HOST_BUILD/lib/cmake" \
        -DCMAKE_PREFIX_PATH="$TARGET_BUILD;$TARGET_PREFIX" \
        -DQt6ShaderToolsTools_DIR="$HOST_BUILD/lib/cmake/Qt6ShaderToolsTools" \
        -DCMAKE_DISABLE_FIND_PACKAGE_Qt6Test=TRUE \
        -DCMAKE_DISABLE_FIND_PACKAGE_Qt6Widgets=TRUE \
        -DQT_BUILD_TOOLS_BY_DEFAULT=OFF \
        -DQT_BUILD_TESTS=OFF -DQT_BUILD_EXAMPLES=OFF
    cmake --build "$TARGET_DECL_BUILD" --parallel "$JOBS"
    cmake --install "$TARGET_DECL_BUILD" --prefix "$TARGET_PREFIX" || true
fi

if [[ -d "$TARGET_DECL_BUILD/lib" && ! -f "$TARGET_PREFIX/lib/libQt6Quick.so.$VERSION" ]]; then
    cmake --install "$TARGET_DECL_BUILD" --prefix "$TARGET_PREFIX" || true
    mkdir -p "$TARGET_PREFIX/lib" "$TARGET_PREFIX/qml" "$TARGET_PREFIX/plugins"
    cp -a "$TARGET_DECL_BUILD/lib/." "$TARGET_PREFIX/lib/"
    [[ ! -d "$TARGET_DECL_BUILD/qml" ]] || cp -a "$TARGET_DECL_BUILD/qml/." "$TARGET_PREFIX/qml/"
    [[ ! -d "$TARGET_DECL_BUILD/plugins" ]] || cp -a "$TARGET_DECL_BUILD/plugins/." "$TARGET_PREFIX/plugins/"
fi

mkdir -p "$QT_SYSROOT/usr"
ln -sfn "$TARGET_PREFIX" "$QT_SYSROOT/usr/local"

if [[ ! -f "$SYSROOT/usr/local/lib/libQt6Svg.so.$VERSION" ]]; then
    bash "$ROOT_DIR/tools/build-upstream-qtsvg.sh"
fi

echo "[DONE] Upstream Qt $VERSION ready at $TARGET_PREFIX"

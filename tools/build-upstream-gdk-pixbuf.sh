#!/usr/bin/env bash
# Cross-build upstream gdk-pixbuf for akaOS with Clang/LLD.
set -euo pipefail
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH PKG_CONFIG_PATH
unset CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS LIBS AR RANLIB LD STRIP
export LC_ALL=C TZ=UTC PYTHONDONTWRITEBYTECODE=1 SOURCE_DATE_EPOCH=1792683981 ZERO_AR_DATE=1

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/tools/host-common.sh"
BUILD_DIR="$ROOT_DIR/build"
GRAPHICS_SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
VERSION="2.43.3"
ARCHIVE_SHA256="ed4c5d16346a5b4e95326731de9700fad70d03bbd2f9324732e6c94f42d869d7"
URL="https://download.gnome.org/sources/gdk-pixbuf/2.43/gdk-pixbuf-$VERSION.tar.xz"
ARCHIVE="$BUILD_DIR/upstream-source/gdk-pixbuf-$VERSION.tar.xz"
WORKROOT="${AKAOS_GDK_PIXBUF_WORKROOT:-$HOME/.cache/akaos/gdk-pixbuf-$VERSION/x86_64-akaos}"
SOURCE_TREE="$WORKROOT/source"
BUILD_TREE="$WORKROOT/build"
LLVM_RESOURCE_DIR="$(akaos_clang_resource_include || printf '%s' /usr/lib/llvm-21/lib/clang/21/include)"
JOBS="${AKAOS_GDK_PIXBUF_BUILD_JOBS:-2}"

for command_name in curl sha256sum tar clang meson ninja llvm-ar llvm-strip llvm-readelf pkg-config; do
    command -v "$command_name" >/dev/null 2>&1 || {
        echo "Missing upstream gdk-pixbuf build tool: $command_name" >&2
        exit 2
    }
done
for required_file in "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6" "$LLVM_RESOURCE_DIR/stddef.h"; do
    [[ -f "$required_file" ]] || {
        echo "Missing akaOS x86_64 prerequisite: $required_file" >&2
        exit 2
    }
done
if [[ ! -f "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/zlib.pc" ]]; then
    bash "$ROOT_DIR/tools/build-upstream-zlib.sh"
fi
if [[ ! -f "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/libpng16.pc" ]]; then
    bash "$ROOT_DIR/tools/build-upstream-libpng.sh"
fi
if [[ ! -f "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/libjpeg.pc" ]]; then
    bash "$ROOT_DIR/tools/build-upstream-libjpeg-turbo.sh"
fi
if [[ ! -f "$GRAPHICS_SYSROOT/usr/lib/pkgconfig/glib-2.0.pc" ]]; then
    bash "$ROOT_DIR/tools/build-upstream-glib.sh"
fi

fetch_archive() {
    local url="$1" expected="$2" destination="$3" temporary="$3.resume"
    if [[ -s "$destination" ]] && printf '%s  %s\n' "$expected" "$destination" | sha256sum -c - >/dev/null 2>&1; then
        return
    fi
    rm -f "$temporary"
    curl -fL --retry 3 --max-time 600 "$url" -o "$temporary"
    printf '%s  %s\n' "$expected" "$temporary" | sha256sum -c -
    mv "$temporary" "$destination"
}

mkdir -p "$(dirname "$ARCHIVE")" "$SOURCE_TREE" "$BUILD_TREE"
fetch_archive "$URL" "$ARCHIVE_SHA256" "$ARCHIVE"
if [[ ! -f "$SOURCE_TREE/meson.build" ]]; then
    rm -rf "$SOURCE_TREE"
    mkdir -p "$SOURCE_TREE"
    tar -xf "$ARCHIVE" -C "$SOURCE_TREE" --strip-components=1
fi

export PKG_CONFIG_LIBDIR="$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig:$GRAPHICS_SYSROOT/usr/lib/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$GRAPHICS_SYSROOT"
pkg-config --print-errors --exists glib-2.0 gobject-2.0 gio-2.0 zlib libpng libjpeg

export CFLAGS="-O2 -g0 -ffunction-sections -fdata-sections -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC -ffreestanding -fno-builtin -nostdinc -idirafter $LLVM_RESOURCE_DIR -D__AKAOS__ -I$ROOT_DIR/sdk/include -I$ROOT_DIR/userspace/libc/include -I$GRAPHICS_SYSROOT/usr/local/include -I$GRAPHICS_SYSROOT/usr/local/include/libpng16 -I$GRAPHICS_SYSROOT/usr/include"
export LDFLAGS="-nostdlib -fuse-ld=lld -Wl,--gc-sections -Wl,--allow-shlib-undefined -Wl,--as-needed -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-s -L$GRAPHICS_SYSROOT/usr/local/lib -L$GRAPHICS_SYSROOT/usr/lib -L$BUILD_DIR $BUILD_DIR/libm.so.6 $BUILD_DIR/libc.so.6"

meson_args=(
    --cross-file "$ROOT_DIR/tools/meson-akaos-pango-x86_64.ini"
    --prefix=/usr/local --libdir=lib --includedir=include
    -Ddefault_library=shared -Dbuildtype=release
    -Dpng=enabled -Djpeg=enabled -Dtiff=disabled -Dgif=disabled
    -Dglycin=disabled -Dandroid=disabled
    -Dbuiltin_loaders=png,jpeg
    -Ddocumentation=false -Dman=false -Dintrospection=disabled
    -Dtests=false -Dinstalled_tests=false -Dgio_sniffing=false -Dthumbnailer=disabled
)
if [[ ! -f "$BUILD_TREE/meson-private/coredata.dat" || ! -f "$BUILD_TREE/build.ninja" ]]; then
    meson setup "${meson_args[@]}" "$BUILD_TREE" "$SOURCE_TREE"
fi
meson compile -C "$BUILD_TREE" --jobs "$JOBS"
DESTDIR="$GRAPHICS_SYSROOT" meson install -C "$BUILD_TREE"

pkg-config --exists gdk-pixbuf-2.0
echo "[DONE] Upstream gdk-pixbuf $VERSION for akaOS"

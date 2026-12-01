#!/usr/bin/env bash
# Cross-build upstream LittleCMS for PDFium on akaOS with Clang/LLD.
set -euo pipefail
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH
unset PKG_CONFIG_PATH PKG_CONFIG_LIBDIR PKG_CONFIG_SYSROOT_DIR
unset CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS LIBS AR RANLIB LD STRIP CONFIG_SITE
export LC_ALL=C TZ=UTC PYTHONDONTWRITEBYTECODE=1 SOURCE_DATE_EPOCH=1792683981 ZERO_AR_DATE=1

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
GRAPHICS_SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
VERSION="2.17"
RELEASE="lcms2.17"
ARCHIVE_SHA256="d11af569e42a1baa1650d20ad61d12e41af4fead4aa7964a01f93b08b53ab074"
URL="https://github.com/mm2/Little-CMS/releases/download/$RELEASE/lcms2-$VERSION.tar.gz"
CACHE_DIR="${AKAOS_LCMS2_CACHE_DIR:-$HOME/.cache/akaos/pdfium-support}"
WORKROOT="${AKAOS_LCMS2_WORKROOT:-$CACHE_DIR/lcms2-$VERSION/x86_64-akaos}"
ARCHIVE="$CACHE_DIR/downloads/lcms2-$VERSION.tar.gz"
SOURCE_TREE="$WORKROOT/source"
BUILD_TREE="$WORKROOT/build"
CC_WRAPPER="$ROOT_DIR/tools/akaos-cc-x86_64.sh"
PATCH_FILE="$ROOT_DIR/tools/lcms2-akaos.patch"
LLVM_RESOURCE_DIR="${AKAOS_LLVM_RESOURCE_DIR:-/usr/lib/llvm-21/lib/clang/21/include}"
JOBS="${AKAOS_LCMS2_BUILD_JOBS:-2}"

fail_log() {
    local log="$1"
    echo "lcms2 build failed; see $log" >&2
    tail -n 80 "$log" >&2
    exit 1
}

[[ "$(uname -s)" == Linux ]] || {
    echo "Run this cross-build in Ubuntu WSL" >&2
    exit 2
}
for command_name in curl sha256sum tar make patch clang llvm-ar llvm-ranlib llvm-strip \
                     llvm-readelf llvm-nm pkg-config python3 install grep sed; do
    command -v "$command_name" >/dev/null 2>&1 || {
        echo "Missing lcms2 build tool: $command_name" >&2
        echo "On Ubuntu: sudo apt install curl coreutils tar make clang lld llvm pkg-config python3" >&2
        exit 2
    }
done
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || { echo "AKAOS_LCMS2_BUILD_JOBS must be a positive integer" >&2; exit 2; }
for required_file in "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6" \
                     "$CC_WRAPPER" "$PATCH_FILE" "$LLVM_RESOURCE_DIR/stddef.h"; do
    [[ -f "$required_file" ]] || {
        echo "Missing akaOS x86_64 lcms2 prerequisite: $required_file" >&2
        echo "Build the akaOS x86_64 userspace first." >&2
        exit 2
    }
done

fetch_archive() {
    local url="$1" expected="$2" destination="$3" temporary="$3.resume"
    if [[ -s "$destination" ]] && printf '%s  %s\n' "$expected" "$destination" | sha256sum -c - >/dev/null 2>&1; then
        return
    fi
    if [[ ! -s "$temporary" && -s "$destination" ]]; then
        cp "$destination" "$temporary"
    fi
    local resume=()
    [[ ! -s "$temporary" ]] || resume=(-C -)
    curl -fL --retry 3 --max-time 600 "${resume[@]}" "$url" -o "$temporary"
    printf '%s  %s\n' "$expected" "$temporary" | sha256sum -c -
    mv "$temporary" "$destination"
}

apply_patch() {
    local marker="$SOURCE_TREE/.akaos-lcms2-patched"
    if [[ -f "$marker" ]] && ! grep -q '#include <memory.h>' "$SOURCE_TREE/include/lcms2_plugin.h"; then
        return
    fi
    if patch --dry-run --forward --batch -p1 -d "$SOURCE_TREE" -i "$PATCH_FILE" >/dev/null 2>&1; then
        patch --forward --batch --no-backup-if-mismatch -p1 -d "$SOURCE_TREE" -i "$PATCH_FILE"
    elif ! patch --dry-run --reverse --batch -p1 -d "$SOURCE_TREE" -i "$PATCH_FILE" >/dev/null 2>&1; then
        echo "lcms2 source does not match tools/lcms2-akaos.patch; remove $WORKROOT and retry" >&2
        exit 1
    fi
    touch "$marker"
}

mkdir -p "$CACHE_DIR/downloads" "$WORKROOT" "$BUILD_TREE"
fetch_archive "$URL" "$ARCHIVE_SHA256" "$ARCHIVE"
PATCH_SHA256="$(sha256sum "$PATCH_FILE" | cut -d' ' -f1)"
SOURCE_STAMP="$WORKROOT/.source-$ARCHIVE_SHA256-$PATCH_SHA256"
if [[ ! -f "$SOURCE_TREE/configure" || ! -f "$SOURCE_STAMP" ]]; then
    rm -rf "$SOURCE_TREE"
    mkdir -p "$SOURCE_TREE"
    tar -xf "$ARCHIVE" -C "$SOURCE_TREE" --strip-components=1
    touch "$SOURCE_STAMP"
fi
apply_patch

export PKG_CONFIG_LIBDIR="$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig:$GRAPHICS_SYSROOT/usr/local/share/pkgconfig:$GRAPHICS_SYSROOT/usr/lib/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$GRAPHICS_SYSROOT"

cflags=(
    -O2 -g0 -ffunction-sections -fdata-sections
    -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC
    -ffreestanding -fno-builtin -nostdinc
    -idirafter "$LLVM_RESOURCE_DIR"
    -D__AKAOS__ -D__linux__ -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE
    -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include"
)
cxxflags=(
    -O2 -g0 -ffunction-sections -fdata-sections
    -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC
    -ffreestanding -fhosted -fno-builtin -fexceptions -frtti -nostdinc -nostdinc++
    -idirafter "$LLVM_RESOURCE_DIR"
    -std=c++17
    -I"$BUILD_DIR/cxx-runtime/llvm-21.1.8/x86_64/include/c++/v1"
    -D_LIBCPP_PROVIDES_DEFAULT_RUNE_TABLE
    -D__AKAOS__ -D__linux__ -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE
    -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include"
)
ldflags=(
    -nostdlib -fuse-ld=lld -Wl,--gc-sections -Wl,--no-undefined
    -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-s -Wl,--strip-all
    -Wl,-z,max-page-size=0x1000
    -L"$BUILD_TREE/target-lib" -L"$GRAPHICS_SYSROOT/usr/local/lib" \
    -L"$GRAPHICS_SYSROOT/usr/lib" -L"$BUILD_DIR"
    -Wl,--no-as-needed "$BUILD_DIR/libm.so.6" "$BUILD_DIR/libc.so.6" -Wl,--as-needed
)

SCRIPT_SHA256="$(sha256sum "${BASH_SOURCE[0]}" | cut -d' ' -f1)"
BUILD_STAMP="$BUILD_TREE/.akaos-$ARCHIVE_SHA256-$PATCH_SHA256-$SCRIPT_SHA256"
if [[ ! -f "$BUILD_TREE/Makefile" || ! -f "$BUILD_STAMP" ]]; then
    echo "[lcms2] configuring upstream lcms2 $VERSION for akaOS x86_64"
    rm -rf "$BUILD_TREE"
    mkdir -p "$BUILD_TREE/target-lib"
    ln -sfn "$BUILD_DIR/libc.so.6" "$BUILD_TREE/target-lib/libc.so"
    ln -sfn "$BUILD_DIR/libm.so.6" "$BUILD_TREE/target-lib/libm.so"
    (
        cd "$BUILD_TREE"
        env \
            CC="$CC_WRAPPER" CXX="clang++ --target=x86_64-unknown-none-elf" \
            CPP="$CC_WRAPPER -E" \
            CXXCPP="clang++ --target=x86_64-unknown-none-elf -E ${cxxflags[*]}" \
            AR=llvm-ar RANLIB=llvm-ranlib STRIP=llvm-strip LD=ld.lld \
            CFLAGS="${cflags[*]}" CXXFLAGS="${cxxflags[*]}" \
            CPPFLAGS="-D__AKAOS__ -D__linux__ -D_REENTRANT" \
            LDFLAGS="${ldflags[*]}" LIBS= CONFIG_SITE=/dev/null \
            PKG_CONFIG_PATH= PKG_CONFIG_LIBDIR="$WORKROOT/empty-pkgconfig" \
            ac_cv_prog_cc_cross=yes ac_cv_c_bigendian=no \
            "$SOURCE_TREE/configure" \
                --build=x86_64-pc-linux-gnu --host=x86_64-akaos-linux-gnu \
                --prefix=/usr/local --libdir=/usr/local/lib \
                --enable-shared --disable-static --with-pic \
                --without-jpeg --without-tiff --without-zlib \
                --without-threads --without-fastfloat --without-threaded \
                --disable-dependency-tracking
    ) >"$WORKROOT/configure.log" 2>&1 || fail_log "$WORKROOT/configure.log"
    touch "$BUILD_STAMP"
fi

# libtool adds an implicit -lc. Resolve that name only to akaOS's PIC DSO,
# never to the static libc archive that is also present in build/.
mkdir -p "$BUILD_TREE/target-lib"
ln -sfn "$BUILD_DIR/libc.so.6" "$BUILD_TREE/target-lib/libc.so"
ln -sfn "$BUILD_DIR/libm.so.6" "$BUILD_TREE/target-lib/libm.so"

echo "[lcms2] building shared library"
# Build and install only the library/header/pkg-config components. Upstream's
# utility programs and testbed are target executables and must not enter staging.
make -C "$BUILD_TREE/src" -j "$JOBS" V=1 \
    LCMS_LIB_DEPLIBS="-lm" >"$WORKROOT/build.log" 2>&1 || fail_log "$WORKROOT/build.log"
make -C "$BUILD_TREE/src" DESTDIR="$GRAPHICS_SYSROOT" prefix=/usr/local libdir=/usr/local/lib \
    install >"$WORKROOT/install-library.log" 2>&1 || fail_log "$WORKROOT/install-library.log"
make -C "$BUILD_TREE/include" DESTDIR="$GRAPHICS_SYSROOT" prefix=/usr/local \
    install >"$WORKROOT/install-headers.log" 2>&1 || fail_log "$WORKROOT/install-headers.log"
mkdir -p "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig"
install -m 0644 "$BUILD_TREE/lcms2.pc" "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/lcms2.pc" \
    >"$WORKROOT/install-pkgconfig.log" 2>&1 || fail_log "$WORKROOT/install-pkgconfig.log"

python3 - "$BUILD_TREE/src/Makefile" "$WORKROOT/build.log" <<'PY'
import pathlib
import re
import sys

makefile = pathlib.Path(sys.argv[1]).read_text(errors="replace")
log = pathlib.Path(sys.argv[2]).read_text(errors="replace")
for flag in ("-fPIC", "-fstack-protector-strong", "-D_FORTIFY_SOURCE=2", "-nostdinc"):
    if flag not in makefile:
        raise SystemExit(f"lcms2 compile flags lack {flag}")
for pattern in (r"(?:^|\s)-I/usr/include", r"(?:^|\s)-L/usr/(?:lib|lib64)",
                r"(?:^|\s)-l(?:stdc\+\+|pthread|dl|rt)(?:\s|$)"):
    if re.search(pattern, log):
        raise SystemExit(f"lcms2 build used a host include/library: {pattern}")
print(f"[PASS] lcms2 compile flags: PIC, stack protector, FORTIFY, isolated includes")
PY

library="$GRAPHICS_SYSROOT/usr/local/lib/liblcms2.so.2.0.17"
[[ -s "$library" && ! -L "$library" ]] || { echo "Missing real lcms2 DSO: $library" >&2; exit 1; }
header="$(llvm-readelf -hW "$library")"
programs="$(llvm-readelf -lW "$library")"
dynamic="$(llvm-readelf -dW "$library")"
sections="$(llvm-readelf -SW "$library")"
dynsyms="$(llvm-readelf --dyn-syms -W "$library")"
grep -Eq 'Class:[[:space:]]+ELF64' <<<"$header"
grep -Eq 'Type:[[:space:]]+DYN' <<<"$header"
grep -Eq 'Machine:[[:space:]]+Advanced Micro Devices X86-64' <<<"$header"
grep -Fq 'Library soname: [liblcms2.so.2]' <<<"$dynamic"
grep -q 'GNU_RELRO' <<<"$programs"
grep -Eq '\(BIND_NOW\)|\(FLAGS_1\).*[[:space:]]NOW([[:space:]]|$)' <<<"$dynamic"
grep -Eq 'GNU_STACK.*[[:space:]]RW[[:space:]]+0x' <<<"$programs"
! grep -Eq '[[:space:]]\.symtab[[:space:]]' <<<"$sections"
! grep -Eq '\((RPATH|RUNPATH|TEXTREL)\)' <<<"$dynamic"
grep -Eq '(__stack_chk_fail|__stack_chk_fail_local)' <<<"$dynsyms"
while read -r needed; do
    case "$needed" in
        libc.so.6|libm.so.6) ;;
        *) echo "Unexpected runtime dependency $needed in $library" >&2; exit 1 ;;
    esac
    [[ -f "$GRAPHICS_SYSROOT/usr/local/lib/$needed" || -f "$GRAPHICS_SYSROOT/usr/lib/$needed" || -f "$BUILD_DIR/$needed" ]] || {
        echo "Missing target runtime dependency $needed" >&2; exit 1;
    }
done < <(awk '/NEEDED/ {gsub(/[][]/, "", $NF); print $NF}' <<<"$dynamic")

for required_file in "$GRAPHICS_SYSROOT/usr/local/include/lcms2.h" \
                     "$GRAPHICS_SYSROOT/usr/local/include/lcms2_plugin.h" \
                     "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/lcms2.pc"; do
    [[ -s "$required_file" ]] || { echo "Missing lcms2 install file: $required_file" >&2; exit 1; }
done
grep -Eq '^#define LCMS_VERSION[[:space:]]+2170([[:space:]]|$)' \
    "$GRAPHICS_SYSROOT/usr/local/include/lcms2.h"
llvm-nm -D --defined-only "$library" | grep ' cmsGetEncodedCMMversion$' >/dev/null
pkg-config --exists lcms2
[[ "$(pkg-config --modversion lcms2)" == "$VERSION" ]]
metadata="$(pkg-config --cflags --libs lcms2)"
[[ "$metadata" == *"$GRAPHICS_SYSROOT/usr/local/include"* && "$metadata" == *"-llcms2"* ]]
[[ ! -e "$GRAPHICS_SYSROOT/usr/local/lib/liblcms2.a" ]]
for tool in jpgicc tificc linkicc transicc psicc; do
    [[ ! -e "$GRAPHICS_SYSROOT/usr/local/bin/$tool" ]] || {
        echo "lcms2 tools must not be installed, found $tool" >&2; exit 1;
    }
done

echo "[PASS] liblcms2.so.2: ELF64 x86_64, full RELRO/NOW, NX stack, stripped, stack protector"
echo "[PASS] pkg-config lcms2 $VERSION: $metadata"
echo "[DONE] Upstream lcms2 $VERSION installed in $GRAPHICS_SYSROOT/usr/local"

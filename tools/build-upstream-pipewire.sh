#!/usr/bin/env bash
# Cross-build the PipeWire 1.4.2 client library and its bundled SPA 0.2 ABI.
set -Eeuo pipefail

unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH
unset PKG_CONFIG_PATH PKG_CONFIG_LIBDIR PKG_CONFIG_SYSROOT_DIR
unset CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS LIBS AR RANLIB LD STRIP
export LC_ALL=C TZ=UTC PYTHONDONTWRITEBYTECODE=1
export SOURCE_DATE_EPOCH=1792683981 ZERO_AR_DATE=1
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
GRAPHICS_SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
VERSION="1.4.2"
SPA_VERSION="0.2"
ARCHIVE_SHA256="4712aada64b9b49ad41fbb8b440914481432a560f2619ffbdd49461f8d22994f"
URL="https://github.com/PipeWire/pipewire/archive/refs/tags/$VERSION/pipewire-$VERSION.tar.gz"
CACHE_ROOT="${AKAOS_PIPEWIRE_CACHE_ROOT:-$HOME/.cache/akaos/desktop-support}"
WORKROOT="${AKAOS_PIPEWIRE_WORKROOT:-$CACHE_ROOT/pipewire-$VERSION/x86_64-akaos}"
ARCHIVE="${AKAOS_PIPEWIRE_ARCHIVE:-$CACHE_ROOT/downloads/pipewire-$VERSION.tar.gz}"
SOURCE_ROOT="$WORKROOT/source"
SOURCE_DIR="$SOURCE_ROOT/pipewire-$VERSION"
TARGET_BUILD="$WORKROOT/build"
STAGE="$WORKROOT/stage"
LOG_DIR="$WORKROOT/logs"
CC_WRAPPER="$ROOT_DIR/tools/akaos-cc-x86_64.sh"
CROSS_FILE="$WORKROOT/meson-akaos-x86_64.ini"
PATCH_FILE="$ROOT_DIR/tools/pipewire-akaos.patch"
LLVM_RESOURCE_DIR="${AKAOS_LLVM_RESOURCE_DIR:-/usr/lib/llvm-21/lib/clang/21/include}"
JOBS="${AKAOS_PIPEWIRE_BUILD_JOBS:-2}"

fail() { printf '[pipewire] %s\n' "$*" >&2; exit 1; }
fail_log() {
    local log="$1"
    printf '[pipewire] build failed; see %s\n' "$log" >&2
    tail -n 100 "$log" >&2
    exit 1
}
fetch_archive() {
    local destination="$1" temporary="$1.part"
    if [[ -s "$destination" ]] && printf '%s  %s\n' "$ARCHIVE_SHA256" "$destination" | sha256sum -c - >/dev/null 2>&1; then
        return
    fi
    if [[ ! -s "$temporary" && -s "$destination" ]]; then
        cp "$destination" "$temporary"
    fi
    local resume=()
    [[ ! -s "$temporary" ]] || resume=(-C -)
    curl -fL --retry 3 --connect-timeout 30 --max-time 600 "${resume[@]}" "$URL" -o "$temporary" ||
        fail "download failed: $URL"
    printf '%s  %s\n' "$ARCHIVE_SHA256" "$temporary" | sha256sum -c - ||
        fail 'archive checksum mismatch'
    mv "$temporary" "$destination"
}

[[ "$(uname -s)" == Linux ]] || fail 'run this cross-build in Ubuntu WSL'
[[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || fail 'AKAOS_PIPEWIRE_BUILD_JOBS must be a positive integer'
for tool in curl sha256sum tar patch clang llvm-ar llvm-strip llvm-nm llvm-readelf \
    meson ninja pkg-config python3 install; do
    command -v "$tool" >/dev/null 2>&1 || fail "missing build tool: $tool"
done
for prerequisite in "$CC_WRAPPER" "$PATCH_FILE" "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6" \
    "$LLVM_RESOURCE_DIR/stddef.h" "$GRAPHICS_SYSROOT/usr/include/glib-2.0/glib.h" \
    "$GRAPHICS_SYSROOT/usr/lib/pkgconfig/glib-2.0.pc"; do
    [[ -f "$prerequisite" ]] || fail "missing akaOS prerequisite: $prerequisite"
done

mkdir -p "$SOURCE_ROOT" "$TARGET_BUILD" "$STAGE" "$LOG_DIR" "$(dirname "$ARCHIVE")"
fetch_archive "$ARCHIVE"
PATCH_SHA256="$(sha256sum "$PATCH_FILE" | cut -d' ' -f1)"
SOURCE_STAMP="$SOURCE_ROOT/.akaos-$ARCHIVE_SHA256-$PATCH_SHA256"
if [[ ! -f "$SOURCE_DIR/meson.build" || ! -f "$SOURCE_STAMP" ]]; then
    echo "[pipewire] extracting PipeWire $VERSION with bundled SPA $SPA_VERSION"
    rm -rf "$SOURCE_DIR"
    mkdir -p "$SOURCE_DIR"
    tar -xf "$ARCHIVE" -C "$SOURCE_DIR" --strip-components=1
    touch "$SOURCE_STAMP"
fi
if (cd "$SOURCE_DIR" && patch --dry-run --fuzz=0 --reverse -p1 < "$PATCH_FILE") >/dev/null 2>&1; then
    echo '[pipewire] akaOS client-library patch already applied'
elif (cd "$SOURCE_DIR" && patch --dry-run --fuzz=0 -p1 < "$PATCH_FILE") >/dev/null 2>&1; then
    (cd "$SOURCE_DIR" && patch --no-backup-if-mismatch --fuzz=0 -p1 < "$PATCH_FILE")
else
    fail "source does not match $PATCH_FILE; remove $SOURCE_ROOT and retry"
fi
grep -q "spaversion = '0.2'" "$SOURCE_DIR/meson.build" || fail 'unexpected bundled SPA ABI version'

# akaOS implements these compatibility names in libc.so.6.  Private linker
# aliases satisfy upstream feature probes without ever searching host DSOs.
PRIVATE_LIB_DIR="$WORKROOT/target-libs"
mkdir -p "$PRIVATE_LIB_DIR"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/libpthread.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/libdl.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$PRIVATE_LIB_DIR/librt.so"
ln -sfn "$BUILD_DIR/libm.so.6" "$PRIVATE_LIB_DIR/libm.so"

cat >"$CROSS_FILE" <<EOF
[binaries]
c = ['$CC_WRAPPER']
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
EOF

export PKG_CONFIG_LIBDIR="$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig:$GRAPHICS_SYSROOT/usr/local/share/pkgconfig:$GRAPHICS_SYSROOT/usr/lib/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR="$GRAPHICS_SYSROOT"
export CFLAGS="-O2 -g0 -ffunction-sections -fdata-sections -fno-strict-aliasing -fno-omit-frame-pointer -fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIC -mno-red-zone -mcmodel=small -ffreestanding -fno-builtin -nostdinc -idirafter $LLVM_RESOURCE_DIR -D__AKAOS__ -D__linux__ -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE -I$ROOT_DIR/sdk/include -I$ROOT_DIR/userspace/libc/include -I$GRAPHICS_SYSROOT/usr/local/include -I$GRAPHICS_SYSROOT/usr/include -ffile-prefix-map=$ROOT_DIR=/akaos -ffile-prefix-map=$WORKROOT=/akaos-pipewire-build"
export LDFLAGS="-nostdlib -fuse-ld=lld -Wl,--no-undefined -Wl,--as-needed -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-z,max-page-size=0x1000 -Wl,-s -Wl,--strip-all -L$PRIVATE_LIB_DIR -L$GRAPHICS_SYSROOT/usr/local/lib -L$GRAPHICS_SYSROOT/usr/lib -L$BUILD_DIR -Wl,--no-as-needed $BUILD_DIR/libm.so.6 $BUILD_DIR/libc.so.6 -Wl,--as-needed"

MESON_ARGS=(
    --cross-file "$CROSS_FILE"
    --prefix=/usr/local --libdir=lib --includedir=include
    --default-library=shared --buildtype=release --optimization=2 --wrap-mode=nofallback
    -Ddocs=disabled -Dman=disabled -Dexamples=disabled -Dtests=disabled -Dinstalled_tests=disabled
    -Dpipewire-daemon=disabled -Dpipewire-tools=disabled -Dpipewire-modules=disabled -Dspa-tools=disabled
    -Dspa-plugins=disabled -Dpipewire-alsa=disabled -Dpipewire-jack=disabled -Dpipewire-v4l2=disabled
    -Dsession-managers=[] -Djack-devel=false -Dgstreamer=disabled -Dgstreamer-device-provider=disabled
    -Dsystemd=disabled -Dlogind=disabled -Dsystemd-system-service=disabled -Dsystemd-user-service=disabled
    -Dselinux=disabled -Ddbus=disabled -Dflatpak=disabled -Dgsettings=disabled -Dgsettings-pulse-schema=disabled
    -Djack=disabled -Dalsa=disabled -Dbluez5=disabled -Dv4l2=disabled -Dlibcamera=disabled -Dudev=disabled
    -Dlv2=disabled -Decho-cancel-webrtc=disabled -Dffmpeg=disabled -Dpw-cat=disabled -Dpw-cat-ffmpeg=disabled
    -Dsdl2=disabled -Dsndfile=disabled -Dlibpulse=disabled -Droc=disabled -Davahi=disabled -Dlibusb=disabled
    -Draop=disabled -Dx11=disabled -Dx11-xfixes=disabled -Dlibcanberra=disabled -Davb=disabled
    -Dreadline=disabled -Dsnap=disabled -Dlibffado=disabled -Dopus=disabled -Debur128=disabled
    -Dlegacy-rtkit=false -Drlimits-install=false -Dpam-defaults-install=false
)
SCRIPT_SHA256="$(sha256sum "${BASH_SOURCE[0]}" | cut -d' ' -f1)"
WRAPPER_SHA256="$(sha256sum "$CC_WRAPPER" | cut -d' ' -f1)"
BUILD_SIGNATURE="$(printf '%s\n' "$ARCHIVE_SHA256" "$PATCH_SHA256" "$SCRIPT_SHA256" "$WRAPPER_SHA256" | sha256sum | cut -d' ' -f1)"
BUILD_STAMP="$TARGET_BUILD/.akaos-$BUILD_SIGNATURE"
if [[ ! -f "$TARGET_BUILD/build.ninja" || ! -f "$BUILD_STAMP" ]]; then
    echo "[pipewire] configuring PipeWire $VERSION client libraries for akaOS x86_64"
    rm -rf "$TARGET_BUILD"
    mkdir -p "$TARGET_BUILD"
    meson setup "${MESON_ARGS[@]}" "$TARGET_BUILD" "$SOURCE_DIR" >"$LOG_DIR/configure.log" 2>&1 || fail_log "$LOG_DIR/configure.log"
    touch "$BUILD_STAMP"
fi

echo "[pipewire] building libpipewire and libspa with $JOBS jobs"
meson compile -C "$TARGET_BUILD" --jobs "$JOBS" >"$LOG_DIR/build.log" 2>&1 || fail_log "$LOG_DIR/build.log"
echo '[pipewire] installing target headers, libraries, and pkg-config metadata'
DESTDIR="$STAGE" meson install --no-rebuild -C "$TARGET_BUILD" >"$LOG_DIR/install.log" 2>&1 || fail_log "$LOG_DIR/install.log"
mkdir -p "$GRAPHICS_SYSROOT/usr/local"
for subtree in include lib share; do
    if [[ -d "$STAGE/usr/local/$subtree" ]]; then
        mkdir -p "$GRAPHICS_SYSROOT/usr/local/$subtree"
        cp -a "$STAGE/usr/local/$subtree/." "$GRAPHICS_SYSROOT/usr/local/$subtree/"
    fi
done
PIPEWIRE_LIB="$GRAPHICS_SYSROOT/usr/local/lib/libpipewire-0.3.so.0.1402.0"
SPA_LIB="$GRAPHICS_SYSROOT/usr/local/lib/spa-0.2/libspa.so"
verify_library() {
    local library="$1" soname="$2" require_stack_chk="${3:-yes}"
    local header programs dynamic sections needed dependency
    [[ -s "$library" && ! -L "$library" ]] || fail "missing real target DSO: $library"
    header="$(llvm-readelf -hW "$library")"
    programs="$(llvm-readelf -lW "$library")"
    dynamic="$(llvm-readelf -dW "$library")"
    sections="$(llvm-readelf -SW "$library")"
    grep -Eq 'Class:[[:space:]]+ELF64' <<<"$header" || fail "$library is not ELF64"
    grep -Eq 'Type:[[:space:]]+DYN' <<<"$header" || fail "$library is not a shared object"
    grep -Eq 'Machine:[[:space:]]+Advanced Micro Devices X86-64' <<<"$header" || fail "$library is not x86_64"
    if [[ -n "$soname" ]]; then
        grep -Fq "Library soname: [$soname]" <<<"$dynamic" || fail "$library has an invalid SONAME"
    fi
    grep -q 'GNU_RELRO' <<<"$programs" || fail "$library lacks GNU_RELRO"
    grep -Eq '\(BIND_NOW\)|\(FLAGS_1\).*[[:space:]]NOW([[:space:]]|$)' <<<"$dynamic" || fail "$library lacks BIND_NOW"
    grep -Eq 'GNU_STACK.*[[:space:]]RW[[:space:]]+0x' <<<"$programs" || fail "$library has an executable stack"
    ! grep -Eq '[[:space:]]\.symtab[[:space:]]' <<<"$sections" || fail "$library is not stripped"
    ! grep -Eq '\((RPATH|RUNPATH|TEXTREL)\)|Requesting program interpreter' <<<"$dynamic$programs" || fail "$library contains an rpath, text relocation, or interpreter"
    if [[ "$require_stack_chk" == yes ]]; then
        llvm-nm -D --undefined-only "$library" | grep -Eq '[[:space:]](__stack_chk_fail|__stack_chk_fail_local)$' ||
            fail "$library has no stack-protector reference"
    fi
    while IFS= read -r dependency; do
        [[ -n "$dependency" ]] || continue
        case "$dependency" in
            *GLIBC_*|*libstdc++*|*libgcc_s*|*libpthread.so.0*|*libdl.so.2*|*librt.so.1*|/*)
                fail "$library has a host runtime dependency: $dependency" ;;
        esac
        if [[ ! -f "$GRAPHICS_SYSROOT/usr/local/lib/$dependency" &&
              ! -f "$GRAPHICS_SYSROOT/usr/lib/$dependency" &&
              ! -f "$BUILD_DIR/$dependency" ]]; then
            fail "$library dependency is absent from the akaOS sysroot: $dependency"
        fi
    done < <(sed -n 's/.*Shared library: \[\(.*\)\]/\1/p' <<<"$dynamic")
    printf '[PASS] %s: ELF64 x86_64, full RELRO/NOW, NX stack, stripped, target-only dependencies\n' "$soname"
}
verify_library "$PIPEWIRE_LIB" libpipewire-0.3.so.0 yes
verify_library "$SPA_LIB" libspa.so no
pipewire_syms="$(llvm-nm -D --defined-only "$PIPEWIRE_LIB")"
grep -Eq '[[:space:]]pw_init$' <<<"$pipewire_syms" || fail 'libpipewire does not export pw_init'
grep -Eq '[[:space:]]pw_stream_connect$' <<<"$pipewire_syms" || fail 'libpipewire does not export pw_stream_connect'

for required in "$GRAPHICS_SYSROOT/usr/local/include/pipewire-0.3/pipewire/pipewire.h" \
    "$GRAPHICS_SYSROOT/usr/local/include/pipewire-0.3/pipewire/stream.h" \
    "$GRAPHICS_SYSROOT/usr/local/include/spa-0.2/spa/utils/defs.h" \
    "$GRAPHICS_SYSROOT/usr/local/include/spa-0.2/spa/support/plugin.h" \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/libpipewire-0.3.pc" \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/libspa-0.2.pc"; do
    [[ -s "$required" ]] || fail "missing installed development file: $required"
done
[[ "$(pkg-config --modversion libpipewire-0.3)" == "$VERSION" ]] || fail 'unexpected libpipewire pkg-config version'
[[ "$(pkg-config --modversion libspa-0.2)" == "$SPA_VERSION" ]] || fail 'unexpected libspa pkg-config version'
for package in libpipewire-0.3 libspa-0.2; do
    metadata="$(pkg-config --cflags --libs "$package")"
    [[ "$metadata" == *"$GRAPHICS_SYSROOT/usr/local/include"* ]] || fail "$package pkg-config metadata leaks host includes"
    [[ "$metadata" != *libstdc++* && "$metadata" != *libgcc_s* && "$metadata" != *"$WORKROOT"* ]] || fail "$package pkg-config metadata leaks build-host libraries"
    printf '[PASS] pkg-config %s %s: %s\n' "$package" "$(pkg-config --modversion "$package")" "$metadata"
done

python3 - "$TARGET_BUILD/compile_commands.json" "$LLVM_RESOURCE_DIR" "$ROOT_DIR" "$GRAPHICS_SYSROOT" "$WORKROOT" <<'PY'
import json
import os
import pathlib
import shlex
import sys

commands_file, resource, root, sysroot, workroot = sys.argv[1:]
allowed = [os.path.realpath(p) for p in (resource, root, sysroot, workroot)]
commands = json.loads(pathlib.Path(commands_file).read_text())
compiles = 0
for entry in commands:
    args = shlex.split(entry.get('command', ''))
    if not any(arg.endswith(('.c', '.cc', '.cpp', '.cxx')) for arg in args):
        continue
    compiles += 1
    for flag in ('-fPIC', '-fstack-protector-strong', '-D_FORTIFY_SOURCE=2', '-nostdinc'):
        if flag not in args:
            raise SystemExit(f'PipeWire compile command lacks {flag}: {entry["file"]}')
    for index, arg in enumerate(args):
        include = None
        if arg in ('-I', '-isystem', '-idirafter') and index + 1 < len(args):
            include = args[index + 1]
        elif arg.startswith(('-I', '-isystem')):
            include = arg[len('-isystem'):] if arg.startswith('-isystem') else arg[2:]
        if include and os.path.isabs(include):
            real = os.path.realpath(include)
            if not any(real == base or real.startswith(base + os.sep) for base in allowed):
                raise SystemExit(f'PipeWire used a non-target include path: {include}')
if not compiles:
    raise SystemExit('PipeWire produced no compile commands')
print(f'[PASS] PipeWire/SPA compile commands ({compiles}): PIC, stack protector, FORTIFY, isolated includes')
PY

SMOKE="$TARGET_BUILD/akaos-pipewire-smoke.c"
cat >"$SMOKE" <<'EOF'
#include <pipewire/pipewire.h>
#include <spa/utils/defs.h>

void *akaos_pipewire_smoke(void)
{
    struct pw_stream_events events = { .version = PW_VERSION_STREAM_EVENTS };
    struct pw_stream *stream;
    pw_init(NULL, NULL);
    stream = pw_stream_new_simple(NULL, "akaos-smoke", NULL, &events, NULL);
    if (stream != NULL)
        pw_stream_destroy(stream);
    pw_deinit();
    return (void *)(uintptr_t)PW_DIRECTION_OUTPUT;
}
EOF
read -r -a SMOKE_PC_FLAGS <<<"$(pkg-config --cflags --libs libpipewire-0.3 libspa-0.2)"
"$CC_WRAPPER" -std=gnu11 -O2 -fPIC -shared -nostdlib -fuse-ld=lld \
    -Wl,--no-undefined -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack \
    -I"$GRAPHICS_SYSROOT/usr/local/include" -L"$GRAPHICS_SYSROOT/usr/local/lib" \
    -L"$GRAPHICS_SYSROOT/usr/local/lib/spa-0.2" -L"$BUILD_DIR" \
    "${SMOKE_PC_FLAGS[@]}" "$SMOKE" "$BUILD_DIR/libm.so.6" "$BUILD_DIR/libc.so.6" \
    -o "$TARGET_BUILD/akaos-pipewire-smoke.so"
smoke_h="$(llvm-readelf -hW "$TARGET_BUILD/akaos-pipewire-smoke.so")"
grep -Eq 'Machine:[[:space:]]+Advanced Micro Devices X86-64' <<<"$smoke_h" || fail 'consumer smoke link has the wrong architecture'
smoke_u="$(llvm-nm -D --undefined-only "$TARGET_BUILD/akaos-pipewire-smoke.so")"
grep -Eq '[[:space:]]pw_stream_new_simple(@@|$)' <<<"$smoke_u" || fail 'consumer smoke link did not resolve the PipeWire stream ABI'

printf '[DONE] Upstream PipeWire %s + SPA %s installed in %s/usr/local\n' "$VERSION" "$SPA_VERSION" "$GRAPHICS_SYSROOT"

#!/usr/bin/env bash
# Cross-build Mesa 25.2.8 for akaOS x86_64 in Ubuntu WSL.
set -euo pipefail

unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH
unset PKG_CONFIG_PATH PKG_CONFIG_LIBDIR PKG_CONFIG_SYSROOT_DIR
unset CC CXX CPP CFLAGS CXXFLAGS CPPFLAGS LDFLAGS LIBS AR RANLIB LD STRIP
unset LD_LIBRARY_PATH
export LC_ALL=C
export TZ=UTC
export PYTHONDONTWRITEBYTECODE=1

if [[ "$(uname -s)" != "Linux" ]]; then
    echo "Run this script on Linux or Ubuntu WSL." >&2
    exit 2
fi

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/tools/host-common.sh"
BUILD_DIR="$ROOT_DIR/build"
GRAPHICS_SYSROOT="$BUILD_DIR/upstream-sysroot/graphics-x86_64"
CXX_RUNTIME="$BUILD_DIR/cxx-runtime/llvm-21.1.8/x86_64"
LLVM_RESOURCE_DIR="$(akaos_clang_resource_include || printf '%s' /usr/lib/llvm-21/lib/clang/21/include)"
VERSION=25.2.8
ARCHIVE_SHA256=097842f3e49d996868b38688db87b006f7d4541e93ce86d2f341d8b3e7be7c93
WORKROOT="${AKAOS_MESA_WORKROOT:-$HOME/.cache/akaos/mesa-$VERSION/x86_64-akaos}"
MESA_SOURCE_ROOT="$WORKROOT/source/mesa"
MESA_ARCHIVE="$MESA_SOURCE_ROOT/mesa-$VERSION.tar.xz"
MESA_SOURCE="$MESA_SOURCE_ROOT/mesa-$VERSION"
PATCH_FILE="$ROOT_DIR/tools/mesa-akaos-x86_64.patch"
LIBDRM_VERSION=2.4.126
LIBDRM_PATCH_VERSION="${LIBDRM_VERSION##*.}"
LIBDRM_SHA256=6cab16d4d259b6abc9f485233863454114a3c307eca806679aad3edbe967bf42
LIBDRM_SOURCE_ROOT="$WORKROOT/source/libdrm"
LIBDRM_ARCHIVE="$LIBDRM_SOURCE_ROOT/libdrm-$LIBDRM_VERSION.tar.xz"
LIBDRM_SOURCE="$LIBDRM_SOURCE_ROOT/libdrm-$LIBDRM_VERSION"
LIBDRM_PATCH_FILE="$ROOT_DIR/tools/libdrm-akaos.patch"
LIBDRM_BUILD="$WORKROOT/libdrm-build"
TARGET_BUILD="$WORKROOT/mesa-build"
CROSS_FILE="$WORKROOT/meson-akaos-mesa-x86_64.ini"
NATIVE_FILE="$WORKROOT/meson-native-akaos-mesa.ini"
TARGET_PKG_CONFIG="$WORKROOT/target-pkg-config"
SHARED_LIB_DIR="$WORKROOT/target-linker-libs"
JOBS="${AKAOS_MESA_BUILD_JOBS:-4}"
MESON_PATH="${AKAOS_MESON_PATH:-/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin}"

fail_log() {
    local log="$1"
    echo "Mesa build failed; see $log" >&2
    tail -n 100 "$log" >&2
    exit 1
}

for command_name in \
    curl sha256sum tar patch clang clang++ ld.lld llvm-ar llvm-strip \
    llvm-readelf llvm-nm meson ninja pkg-config python3 install readlink; do
    if ! command -v "$command_name" >/dev/null 2>&1; then
        echo "Missing Mesa build tool: $command_name" >&2
        echo "On Ubuntu: sudo apt install curl coreutils tar patch clang lld llvm meson ninja-build pkg-config python3" >&2
        exit 2
    fi
done
if [[ ! "$JOBS" =~ ^[1-9][0-9]*$ ]]; then
    echo "AKAOS_MESA_BUILD_JOBS must be a positive integer" >&2
    exit 2
fi

# bison and flex generate Mesa's GLSL and NIR parsers on the build host.  They
# are never linked into akaOS libraries.  Prefer a rootless local extraction.
HOST_TOOLS="${AKAOS_MESA_HOST_TOOLS:-$HOME/.cache/akaos/host-tools/bison-flex/root/usr/bin}"
BUILD_PATH="$MESON_PATH"
if [[ -x "$HOST_TOOLS/bison" && -x "$HOST_TOOLS/flex" ]]; then
    BUILD_PATH="$HOST_TOOLS:$MESON_PATH"
    export PATH="$BUILD_PATH"
    if [[ -d "$HOST_TOOLS/../share/bison" ]]; then
        export BISON_PKGDATADIR="$HOST_TOOLS/../share/bison"
    fi
elif command -v bison >/dev/null 2>&1 && command -v flex >/dev/null 2>&1; then
    export PATH="$BUILD_PATH"
else
    echo "Missing host parser generators: bison and flex" >&2
    echo "Install them with apt, or set AKAOS_MESA_HOST_TOOLS to a directory containing both binaries." >&2
    exit 2
fi
for command_name in bison flex; do
    if ! command -v "$command_name" >/dev/null 2>&1; then
        echo "Missing host parser generator: $command_name" >&2
        exit 2
    fi
done
WAYLAND_HOST_PREFIX="$BUILD_DIR/host-tools/wayland-1.26.0"
if [[ -d "$WAYLAND_HOST_PREFIX/bin" ]]; then
    BUILD_PATH="$WAYLAND_HOST_PREFIX/bin:$BUILD_PATH"
fi
export PATH="$BUILD_PATH"
export PKG_CONFIG_PATH_FOR_BUILD="$WAYLAND_HOST_PREFIX/lib/pkgconfig"
export PKG_CONFIG_PATH="$WAYLAND_HOST_PREFIX/lib/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR_FOR_BUILD=""

for required_file in \
    "$BUILD_DIR/libc.so.6" "$BUILD_DIR/libm.so.6" \
    "$BUILD_DIR/libc++.so.1" "$BUILD_DIR/libc++abi.so.1" \
    "$BUILD_DIR/libunwind.so.1" "$BUILD_DIR/user-dynamic-crt0.o" \
    "$CXX_RUNTIME/include/c++/v1/cstddef" \
    "$CXX_RUNTIME/libakaos-compiler-builtins.a" \
    "$LLVM_RESOURCE_DIR/stddef.h" \
    "$ROOT_DIR/tools/mesa-akaos-x86_64/include/linux/types.h" \
    "$ROOT_DIR/tools/mesa-akaos-x86_64/include/asm/ioctl.h" \
    "$ROOT_DIR/tools/mesa-akaos-x86_64/include/asm-generic/ioctl.h" \
    "$ROOT_DIR/userspace/linker/user-dynamic.ld" \
    "$ROOT_DIR/xscore/kernel/gpu/drm.c" \
    "$GRAPHICS_SYSROOT/usr/local/lib/libwayland-client.so.0" \
    "$GRAPHICS_SYSROOT/usr/local/lib/libwayland-server.so.0" \
    "$GRAPHICS_SYSROOT/usr/local/lib/libwayland-egl.so.1" \
    "$GRAPHICS_SYSROOT/usr/local/include/wayland-client.h" \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/wayland-client.pc" \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/wayland-server.pc" \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/wayland-egl.pc" \
    "$GRAPHICS_SYSROOT/usr/local/share/pkgconfig/wayland-protocols.pc" \
    "$GRAPHICS_SYSROOT/usr/local/lib/libexpat.so.1" \
    "$GRAPHICS_SYSROOT/usr/lib/libz.so.1" \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig/expat.pc" \
    "$GRAPHICS_SYSROOT/usr/lib/pkgconfig/zlib.pc"; do
    if [[ ! -f "$required_file" ]]; then
        echo "Missing akaOS Mesa prerequisite: $required_file" >&2
        echo "Build the akaOS x86_64 userspace, C++ runtime, Wayland, Expat, and zlib first." >&2
        exit 2
    fi
done

mkdir -p "$MESA_SOURCE_ROOT" "$LIBDRM_SOURCE_ROOT" "$WORKROOT" \
    "$GRAPHICS_SYSROOT/usr/local/lib/pkgconfig" "$SHARED_LIB_DIR"

if [[ ! -s "$MESA_ARCHIVE" ]]; then
    echo "[mesa] fetching Mesa $VERSION"
    curl -fL --retry 3 --max-time 600 \
        "https://archive.mesa3d.org/mesa-$VERSION.tar.xz" \
        -o "$MESA_ARCHIVE.part"
    mv "$MESA_ARCHIVE.part" "$MESA_ARCHIVE"
fi
printf '%s  %s\n' "$ARCHIVE_SHA256" "$MESA_ARCHIVE" | sha256sum -c -

if [[ ! -s "$LIBDRM_ARCHIVE" ]]; then
    echo "[mesa] fetching libdrm $LIBDRM_VERSION"
    curl -fL --retry 3 --max-time 600 \
        "https://dri.freedesktop.org/libdrm/libdrm-$LIBDRM_VERSION.tar.xz" \
        -o "$LIBDRM_ARCHIVE.part"
    mv "$LIBDRM_ARCHIVE.part" "$LIBDRM_ARCHIVE"
fi
printf '%s  %s\n' "$LIBDRM_SHA256" "$LIBDRM_ARCHIVE" | sha256sum -c -

MESA_PATCH_SHA256="$(sha256sum "$PATCH_FILE" | cut -d' ' -f1)"
if [[ ! -f "$MESA_SOURCE/meson.build" || "$(cat "$MESA_SOURCE/.akaos-patch-sha256" 2>/dev/null || true)" != "$MESA_PATCH_SHA256" ]]; then
    echo "[mesa] extracting Mesa $VERSION"
    rm -rf "$MESA_SOURCE"
    mkdir -p "$MESA_SOURCE"
    tar -xf "$MESA_ARCHIVE" -C "$MESA_SOURCE" --strip-components=1
fi
IFS= read -r source_version < "$MESA_SOURCE/VERSION"
if [[ "$source_version" != "$VERSION" ]]; then
    echo "Mesa source version mismatch: expected $VERSION, found $source_version" >&2
    exit 1
fi
if [[ ! -f "$LIBDRM_SOURCE/meson.build" ]]; then
    echo "[mesa] extracting libdrm $LIBDRM_VERSION"
    rm -rf "$LIBDRM_SOURCE"
    mkdir -p "$LIBDRM_SOURCE"
    tar -xf "$LIBDRM_ARCHIVE" -C "$LIBDRM_SOURCE" --strip-components=1
fi
if (cd "$LIBDRM_SOURCE" && patch --dry-run --fuzz=0 --reverse -p1 < "$LIBDRM_PATCH_FILE") >/dev/null 2>&1; then
    echo "[mesa] libdrm akaOS patch already applied"
elif (cd "$LIBDRM_SOURCE" && patch --dry-run --fuzz=0 -p1 < "$LIBDRM_PATCH_FILE") >/dev/null 2>&1; then
    echo "[mesa] applying libdrm akaOS compatibility patch"
    (cd "$LIBDRM_SOURCE" && patch --no-backup-if-mismatch --fuzz=0 -p1 < "$LIBDRM_PATCH_FILE")
else
    echo "libdrm source does not match $LIBDRM_PATCH_FILE" >&2
    (cd "$LIBDRM_SOURCE" && patch --dry-run --fuzz=0 -p1 < "$LIBDRM_PATCH_FILE") >&2 || true
    exit 1
fi

if (cd "$MESA_SOURCE" && patch --dry-run --fuzz=0 --reverse -p1 < "$PATCH_FILE") >/dev/null 2>&1; then
    echo "[mesa] akaOS patch already applied"
elif (cd "$MESA_SOURCE" && patch --dry-run --fuzz=0 -p1 < "$PATCH_FILE") >/dev/null 2>&1; then
    echo "[mesa] applying akaOS compatibility patch"
    (cd "$MESA_SOURCE" && patch --no-backup-if-mismatch --fuzz=0 -p1 < "$PATCH_FILE")
    printf '%s\n' "$MESA_PATCH_SHA256" > "$MESA_SOURCE/.akaos-patch-sha256"
else
    echo "Mesa source does not match $PATCH_FILE" >&2
    (cd "$MESA_SOURCE" && patch --dry-run --fuzz=0 -p1 < "$PATCH_FILE") >&2 || true
    exit 1
fi

# The akaOS C runtime implements pthread, dl, and rt entry points in libc.  These
# are linker-name aliases for the real target library, not replacement stubs.
ln -sfn "$BUILD_DIR/libc.so.6" "$SHARED_LIB_DIR/libc.so"
ln -sfn "$BUILD_DIR/libm.so.6" "$SHARED_LIB_DIR/libm.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$SHARED_LIB_DIR/libpthread.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$SHARED_LIB_DIR/libdl.so"
ln -sfn "$BUILD_DIR/libc.so.6" "$SHARED_LIB_DIR/librt.so"
ln -sfn "$BUILD_DIR/libc++.so.1" "$SHARED_LIB_DIR/libc++.so"
ln -sfn "$BUILD_DIR/libc++abi.so.1" "$SHARED_LIB_DIR/libc++abi.so"
ln -sfn "$BUILD_DIR/libunwind.so.1" "$SHARED_LIB_DIR/libunwind.so"

python3 - \
    "$CROSS_FILE" "$NATIVE_FILE" "$TARGET_PKG_CONFIG" \
    "$ROOT_DIR" "$GRAPHICS_SYSROOT" "$BUILD_DIR" "$CXX_RUNTIME" \
    "$LLVM_RESOURCE_DIR" "$SHARED_LIB_DIR" <<'PYTHON'
import os
import shlex
import sys

(cross_file, native_file, pkg_wrapper, root, sysroot, build_dir,
 cxx_runtime, llvm_resource, shared_lib_dir) = sys.argv[1:]
pc_dirs = [
    os.path.join(sysroot, "usr/local/lib/pkgconfig"),
    os.path.join(sysroot, "usr/local/share/pkgconfig"),
    os.path.join(sysroot, "usr/lib/pkgconfig"),
    os.path.join(sysroot, "usr/share/pkgconfig"),
]

def array(values):
    return "[" + ", ".join(repr(value) for value in values) + "]"

common_args = [
    "-O2", "-g0", "-ffunction-sections", "-fdata-sections",
    "-fno-strict-aliasing", "-ffreestanding", "-fno-builtin",
    "-fstack-protector-strong", "-fPIC", "-D_FORTIFY_SOURCE=2",
    "-D__AKAOS__", "-D__linux__", "-D_FILE_OFFSET_BITS=64",
    "-D_LARGEFILE_SOURCE", "-nostdinc", "-idirafter", llvm_resource,
    "-I" + os.path.join(root, "sdk/include"),
    "-I" + os.path.join(root, "userspace/libc/include"),
    "-isystem", os.path.join(sysroot, "usr/local/include"),
    "-isystem", os.path.join(sysroot, "usr/include"),
    "-isystem", os.path.join(root, "tools/mesa-akaos-x86_64/include"),
    "-Wno-unused-command-line-argument",
]
cpp_args = [
    "-nostdinc++", "-I" + os.path.join(cxx_runtime, "include/c++/v1"),
    "-D_LIBCPP_PROVIDES_DEFAULT_RUNE_TABLE", "-fexceptions", "-frtti",
] + common_args
base_link_args = [
    "-nostdlib", "-fuse-ld=lld", "-Wl,--no-undefined",
    "-Wl,-z,relro", "-Wl,-z,now",
    "-Wl,-z,noexecstack", "-Wl,-s", "-Wl,--strip-all",
    "-Wl,--dynamic-linker,/lib/ld-akaos.so",
    "-L" + shared_lib_dir, "-L" + build_dir,
    "-L" + os.path.join(sysroot, "usr/local/lib"),
    "-L" + os.path.join(sysroot, "usr/lib"), "-L" + cxx_runtime,
    "-Wl,--no-as-needed",
]
builtins = os.path.join(cxx_runtime, "libakaos-compiler-builtins.a")
c_link_args = base_link_args + [
    os.path.join(build_dir, "libm.so.6"),
    os.path.join(build_dir, "libc.so.6"),
    "-Wl,--whole-archive", builtins, "-Wl,--no-whole-archive",
    "-Wl,--as-needed",
]
cpp_link_args = base_link_args + [
    os.path.join(build_dir, "libc++.so.1"),
    os.path.join(build_dir, "libc++abi.so.1"),
    os.path.join(build_dir, "libunwind.so.1"),
    os.path.join(build_dir, "libm.so.6"),
    os.path.join(build_dir, "libc.so.6"),
    "-Wl,--whole-archive", builtins, "-Wl,--no-whole-archive",
    "-Wl,--as-needed", "-nostdlib++",
]

cross_text = f"""[binaries]
c = {array(['clang', '--target=x86_64-unknown-none-elf', '--sysroot=' + sysroot])}
cpp = {array(['clang++', '--target=x86_64-unknown-none-elf', '--sysroot=' + sysroot])}
ar = 'llvm-ar'
strip = 'llvm-strip'
pkg-config = {array([pkg_wrapper])}

[host_machine]
system = 'linux'
cpu_family = 'x86_64'
cpu = 'x86_64'
endian = 'little'

[properties]
needs_exe_wrapper = true
sys_root = {sysroot!r}

[built-in options]
buildtype = 'release'
b_ndebug = 'if-release'
b_staticpic = true
b_lto = false
b_colorout = 'never'
c_std = 'c11'
cpp_std = 'c++17'
c_args = {array(common_args)}
cpp_args = {array(cpp_args)}
c_link_args = {array(c_link_args)}
cpp_link_args = {array(cpp_link_args)}
"""
native_text = f"""[binaries]
c = 'clang'
cpp = 'clang++'
ar = 'llvm-ar'
strip = 'llvm-strip'
pkg-config = '/usr/bin/pkg-config'

[host_machine]
system = 'linux'
cpu_family = 'x86_64'
cpu = 'x86_64'
endian = 'little'

[properties]
needs_exe_wrapper = false
"""
wrapper_text = """#!/usr/bin/env bash
set -euo pipefail
export PKG_CONFIG_PATH=
export PKG_CONFIG_LIBDIR=%s
export PKG_CONFIG_SYSROOT_DIR=%s
exec /usr/bin/pkg-config "$@"
""" % (shlex.quote(":".join(pc_dirs)), shlex.quote(sysroot))

with open(cross_file, "w", encoding="utf-8") as handle:
    handle.write(cross_text)
with open(native_file, "w", encoding="utf-8") as handle:
    handle.write(native_text)
with open(pkg_wrapper, "w", encoding="utf-8") as handle:
    handle.write(wrapper_text)
os.chmod(pkg_wrapper, 0o755)
PYTHON

LIBDRM_SIGNATURE="$(sha256sum "${BASH_SOURCE[0]}" "$CROSS_FILE" "$NATIVE_FILE" \
    "$TARGET_PKG_CONFIG" "$LIBDRM_PATCH_FILE" | sha256sum | cut -d' ' -f1)"
LIBDRM_STAMP="$WORKROOT/.akaos-libdrm-config-$LIBDRM_SIGNATURE"
export PATH="$BUILD_PATH"

LIBDRM_ARGS=(
    --cross-file "$CROSS_FILE" --native-file "$NATIVE_FILE"
    --prefix=/usr/local --libdir=lib --includedir=include
    --default-library=shared --buildtype=release --wrap-mode=nofallback
    -Dtests=false -Dinstall-test-programs=false -Dudev=false
    -Dvalgrind=disabled -Dman-pages=disabled -Dcairo-tests=disabled
    -Dintel=disabled -Dradeon=disabled -Damdgpu=disabled -Dnouveau=disabled
    -Dvmwgfx=disabled -Domap=disabled -Dexynos=disabled -Dfreedreno=disabled
    -Dtegra=disabled -Dvc4=disabled -Detnaviv=disabled -Dfreedreno-kgsl=false
)
if [[ -f "$LIBDRM_STAMP" && -f "$LIBDRM_BUILD/build.ninja" && \
      -f "$LIBDRM_BUILD/meson-private/coredata.dat" ]]; then
    echo "[mesa] reusing libdrm $LIBDRM_VERSION configuration"
else
    echo "[mesa] configuring libdrm $LIBDRM_VERSION"
    rm -rf "$LIBDRM_BUILD"
    PATH="$BUILD_PATH" meson setup "${LIBDRM_ARGS[@]}" \
        "$LIBDRM_BUILD" "$LIBDRM_SOURCE" >"$WORKROOT/libdrm-configure.log" 2>&1 || \
        fail_log "$WORKROOT/libdrm-configure.log"
    : > "$LIBDRM_STAMP"
fi
echo "[mesa] building libdrm $LIBDRM_VERSION"
PATH="$BUILD_PATH" ninja -C "$LIBDRM_BUILD" -j "$JOBS" \
    >"$WORKROOT/libdrm-build.log" 2>&1 || fail_log "$WORKROOT/libdrm-build.log"
PATH="$BUILD_PATH" DESTDIR="$GRAPHICS_SYSROOT" meson install --no-rebuild -C "$LIBDRM_BUILD" \
    >"$WORKROOT/libdrm-install.log" 2>&1 || fail_log "$WORKROOT/libdrm-install.log"

verify_library() {
    local library="$1" soname="$2" require_stack_chk="${3:-yes}"
    local header programs dynamic sections dynsyms
    if [[ ! -f "$library" ]]; then
        echo "Required Mesa support library is missing: $library" >&2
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
        echo "Invalid ELF architecture, type, or SONAME: $library" >&2
        exit 1
    fi
    if grep -q 'Requesting program interpreter' <<<"$programs"; then
        echo "A Mesa shared library unexpectedly has a program interpreter: $library" >&2
        exit 1
    fi
    if ! grep -q 'GNU_RELRO' <<<"$programs" || \
       ! grep -Eq '\(BIND_NOW\)|\(FLAGS_1\).*[[:space:]]NOW([[:space:]]|$)' <<<"$dynamic"; then
        echo "Mesa library lacks full RELRO/NOW: $library" >&2
        exit 1
    fi
    if ! grep -Eq 'GNU_STACK.*[[:space:]]RW[[:space:]]+0x' <<<"$programs"; then
        echo "Mesa library lacks a non-executable writable stack: $library" >&2
        exit 1
    fi
    if grep -Eq '[[:space:]]\.symtab[[:space:]]' <<<"$sections"; then
        echo "Mesa library is not stripped: $library" >&2
        exit 1
    fi
    if [[ "$require_stack_chk" == yes ]] && ! grep -q '__stack_chk_fail' <<<"$dynsyms"; then
        echo "Mesa library has no stack-protector reference: $library" >&2
        exit 1
    fi
    if grep -Eq '\((RPATH|RUNPATH)\)|\[lib(stdc\+\+|gcc_s|pthread|dl|rt|util)' <<<"$dynamic"; then
        echo "Mesa library contains a host rpath or host runtime dependency: $library" >&2
        exit 1
    fi
    echo "[PASS] $soname: ELF64 x86_64, full RELRO/NOW, NX stack, stripped, stack protector"
}

LIBDRM_LIBRARY="$GRAPHICS_SYSROOT/usr/local/lib/libdrm.so.2.$LIBDRM_PATCH_VERSION.0"
verify_library "$LIBDRM_LIBRARY" libdrm.so.2

MESA_ARGS=(
    --cross-file "$CROSS_FILE" --native-file "$NATIVE_FILE"
    --prefix=/usr/local --libdir=lib --includedir=include
    --default-library=shared --buildtype=release --wrap-mode=nofallback
    -Dplatforms=wayland -Degl-native-platform=wayland
    -Dgallium-drivers=softpipe -Dvulkan-drivers=[] -Dllvm=disabled
    -Dshared-llvm=disabled -Ddraw-use-llvm=false
    -Dopengl=false -Dgles1=disabled -Dgles2=enabled
    -Dglx=disabled -Dglvnd=disabled -Degl=enabled
    -Dgbm=enabled -Dlibgbm-external=false
    -Dexpat=enabled -Dxmlconfig=enabled -Dzlib=enabled
    -Dlibunwind=disabled -Dvalgrind=disabled -Dlmsensors=disabled
    -Dbuild-tests=false -Denable-glcpp-tests=false -Dtools=[] -Dvulkan-layers=[]
    -Dgallium-extra-hud=false -Dgallium-vdpau=disabled -Dgallium-va=disabled
    -Dgallium-rusticl=false -Dgallium-d3d12-video=disabled
    -Dshader-cache=disabled -Dallow-kcmp=disabled -Dlegacy-wayland=[]
)
MESA_SIGNATURE="$(sha256sum "${BASH_SOURCE[0]}" "$CROSS_FILE" "$NATIVE_FILE" \
    "$TARGET_PKG_CONFIG" "$PATCH_FILE" | sha256sum | cut -d' ' -f1)"
MESA_STAMP="$WORKROOT/.akaos-mesa-config-$MESA_SIGNATURE"
if [[ -f "$MESA_STAMP" && -f "$TARGET_BUILD/build.ninja" && \
      -f "$TARGET_BUILD/meson-private/coredata.dat" ]]; then
    echo "[mesa] reusing Mesa $VERSION configuration"
else
    echo "[mesa] configuring Mesa $VERSION"
    if [[ -f "$TARGET_BUILD/build.ninja" && -f "$TARGET_BUILD/meson-private/coredata.dat" ]]; then
        PATH="$BUILD_PATH" meson setup --wipe "${MESA_ARGS[@]}" \
            "$TARGET_BUILD" "$MESA_SOURCE" >"$WORKROOT/mesa-configure.log" 2>&1 || \
            fail_log "$WORKROOT/mesa-configure.log"
    else
        rm -rf "$TARGET_BUILD"
        PATH="$BUILD_PATH" meson setup "${MESA_ARGS[@]}" \
            "$TARGET_BUILD" "$MESA_SOURCE" >"$WORKROOT/mesa-configure.log" 2>&1 || \
            fail_log "$WORKROOT/mesa-configure.log"
    fi
    : > "$MESA_STAMP"
fi

python3 - "$TARGET_BUILD/meson-info/intro-buildoptions.json" <<'PYTHON'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    options = {entry["name"]: entry["value"] for entry in json.load(handle)}
expected = {
    "platforms": ["wayland"],
    "gallium-drivers": ["softpipe"],
    "vulkan-drivers": [],
    "llvm": "disabled",
    "gbm": "enabled",
    "egl": "enabled",
    "gles2": "enabled",
    "glvnd": "disabled",
    "opengl": False,
}
for name, value in expected.items():
    if options.get(name) != value:
        raise SystemExit(f"unexpected Mesa option {name}: {options.get(name)!r}")
print("[PASS] Mesa configuration: softpipe/swrast, Wayland + GBM, EGL + GLES2")
PYTHON

if grep -Eq '/usr/(lib|include)/x86_64-linux-gnu|/lib/x86_64-linux-gnu|-lstdc\+\+' \
        "$TARGET_BUILD/build.ninja"; then
    echo "Mesa build commands contain host glibc or libstdc++ paths" >&2
    exit 1
fi

echo "[mesa] building Mesa $VERSION"
PATH="$BUILD_PATH" ninja -C "$TARGET_BUILD" -j "$JOBS" \
    >"$WORKROOT/mesa-build.log" 2>&1 || fail_log "$WORKROOT/mesa-build.log"
PATH="$BUILD_PATH" DESTDIR="$GRAPHICS_SYSROOT" meson install --no-rebuild -C "$TARGET_BUILD" \
    >"$WORKROOT/mesa-install.log" 2>&1 || fail_log "$WORKROOT/mesa-install.log"

MESA_LIB_DIR="$GRAPHICS_SYSROOT/usr/local/lib"
grep -Fq -- '-fstack-protector-strong' "$TARGET_BUILD/build.ninja" || { echo 'Mesa build lacks -fstack-protector-strong' >&2; exit 1; }
grep -Fq -- '-D_FORTIFY_SOURCE=2' "$TARGET_BUILD/build.ninja" || { echo 'Mesa build lacks -D_FORTIFY_SOURCE=2' >&2; exit 1; }
verify_library "$MESA_LIB_DIR/libEGL.so.1.0.0" libEGL.so.2 yes
verify_library "$MESA_LIB_DIR/libGLESv2.so.2.0.0" libGLESv2.so.2 no
verify_library "$MESA_LIB_DIR/libgallium-$VERSION.so" "libgallium-$VERSION.so"
verify_library "$MESA_LIB_DIR/libgbm.so.1.0.0" libgbm.so.1
verify_library "$MESA_LIB_DIR/gbm/dri_gbm.so" dri_gbm.so

check_link() {
    local link="$1" target="$2"
    if [[ ! -L "$link" ]] || \
       [[ "$(readlink -f "$link")" != "$(readlink -f "$target")" ]]; then
        echo "Missing or incorrect library symlink: $link -> $target" >&2
        exit 1
    fi
}
check_link "$MESA_LIB_DIR/libEGL.so.2" "$MESA_LIB_DIR/libEGL.so.1.0.0"
check_link "$MESA_LIB_DIR/libEGL.so" "$MESA_LIB_DIR/libEGL.so.1.0.0"
check_link "$MESA_LIB_DIR/libGLESv2.so.2" "$MESA_LIB_DIR/libGLESv2.so.2.0.0"
check_link "$MESA_LIB_DIR/libGLESv2.so" "$MESA_LIB_DIR/libGLESv2.so.2.0.0"
check_link "$MESA_LIB_DIR/libgbm.so.1" "$MESA_LIB_DIR/libgbm.so.1.0.0"
check_link "$MESA_LIB_DIR/libgbm.so" "$MESA_LIB_DIR/libgbm.so.1.0.0"
check_link "$MESA_LIB_DIR/libdrm.so.2" "$LIBDRM_LIBRARY"
check_link "$MESA_LIB_DIR/libdrm.so" "$LIBDRM_LIBRARY"

for symbol_check in \
    "$MESA_LIB_DIR/libEGL.so.1.0.0:eglGetDisplay" \
    "$MESA_LIB_DIR/libEGL.so.1.0.0:eglGetProcAddress" \
    "$MESA_LIB_DIR/libGLESv2.so.2.0.0:glGetString" \
    "$MESA_LIB_DIR/libGLESv2.so.2.0.0:glShaderSource" \
    "$MESA_LIB_DIR/libgbm.so.1.0.0:gbm_create_device" \
    "$LIBDRM_LIBRARY:drmGetVersion" \
    "$MESA_LIB_DIR/libgallium-$VERSION.so:driCreateNewScreen3"; do
    library="${symbol_check%%:*}"
    symbol="${symbol_check#*:}"
    mesa_syms="$(llvm-nm -D --defined-only "$library")"
    if ! grep -Fq "$symbol" <<<"$mesa_syms"; then
        echo "Required Mesa symbol is missing: $symbol in $library" >&2
        exit 1
    fi
done

for pkgconfig_file in \
    egl.pc glesv2.pc gbm.pc libdrm.pc; do
    if [[ ! -f "$MESA_LIB_DIR/pkgconfig/$pkgconfig_file" ]]; then
        echo "Mesa pkg-config metadata is missing: $pkgconfig_file" >&2
        exit 1
    fi
done
for package_version in \
    "egl:$VERSION" "glesv2:$VERSION" "gbm:$VERSION" "libdrm:$LIBDRM_VERSION"; do
    package="${package_version%%:*}"
    expected_version="${package_version#*:}"
    actual_version="$("$TARGET_PKG_CONFIG" --modversion "$package")"
    if [[ "$actual_version" != "$expected_version" ]]; then
        echo "pkg-config $package version mismatch: expected $expected_version, found $actual_version" >&2
        exit 1
    fi
done
MESA_PKG_CONFIG_FLAGS="$("$TARGET_PKG_CONFIG" --cflags --libs egl glesv2)"
MESA_STATIC_FLAGS="$("$TARGET_PKG_CONFIG" --cflags --libs --static egl glesv2)"
if [[ "$MESA_PKG_CONFIG_FLAGS" != *"-lEGL"* || \
      "$MESA_PKG_CONFIG_FLAGS" != *"-lGLESv2"* || \
      "$MESA_PKG_CONFIG_FLAGS" == *"/usr/lib/x86_64-linux-gnu"* || \
      "$MESA_STATIC_FLAGS" == *"/usr/lib/x86_64-linux-gnu"* || \
      "$MESA_STATIC_FLAGS" == *"libstdc++"* ]]; then
    echo "Mesa pkg-config metadata is not self-contained: $MESA_PKG_CONFIG_FLAGS ; $MESA_STATIC_FLAGS" >&2
    exit 1
fi
echo "[PASS] pkg-config egl/glesv2/gbm $VERSION and libdrm $LIBDRM_VERSION"
echo "[DONE] Mesa $VERSION x86_64 installed in $GRAPHICS_SYSROOT/usr/local"

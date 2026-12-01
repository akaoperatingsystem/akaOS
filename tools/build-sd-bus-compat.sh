#!/usr/bin/env bash
set -euo pipefail

# Keep host include/library paths from leaking into the freestanding cross build.
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH
unset PKG_CONFIG_PATH

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCE_DIR="$ROOT_DIR/userspace/libcompat/sd-bus"
BUILD_DIR="$SOURCE_DIR/build"
SYSROOT="$ROOT_DIR/build/upstream-sysroot/graphics-x86_64"
DBUS_INCLUDE="$SYSROOT/usr/local/include/dbus-1.0"
DBUS_ARCH_INCLUDE="$SYSROOT/usr/local/lib/dbus-1.0/include"
DBUS_LIBRARY="$SYSROOT/usr/local/lib/libdbus-1.so.3"
LLVM_RESOURCE_DIR="${AKAOS_LLVM_RESOURCE_DIR:-/usr/lib/llvm-21/lib/clang/21/include}"
CLANG="${AKAOS_CLANG:-clang}"
LLD="${AKAOS_LLD:-ld.lld}"
READELF="${AKAOS_LLVM_READELF:-llvm-readelf}"

for command_name in "$CLANG" "$LLD" "$READELF"; do
    if ! command -v "$command_name" >/dev/null 2>&1; then
        echo "Missing sd-bus compatibility build tool: $command_name" >&2
        exit 2
    fi
done
for required_file in \
    "$DBUS_LIBRARY" "$DBUS_INCLUDE/dbus/dbus.h" "$DBUS_ARCH_INCLUDE/dbus/dbus-arch-deps.h" \
    "$ROOT_DIR/build/libc.so.6" "$ROOT_DIR/build/libm.so.6"; do
    if [[ ! -f "$required_file" ]]; then
        echo "Missing sd-bus compatibility prerequisite: $required_file" >&2
        echo "Build the x86_64 akaOS libc and upstream libdbus first." >&2
        exit 2
    fi
done

mkdir -p "$BUILD_DIR"
CFLAGS=(
    --target=x86_64-unknown-none-elf -std=c17 -O2
    -Wall -Wextra -Werror -ffreestanding -fno-builtin
    -fstack-protector-strong -fPIC -D_FORTIFY_SOURCE=2
    -mno-red-zone -mcmodel=small
    -nostdinc -idirafter "$LLVM_RESOURCE_DIR"
    -D__AKAOS__
    -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include"
    -I"$SOURCE_DIR/include"
    -I"$DBUS_INCLUDE" -I"$DBUS_ARCH_INCLUDE"
)
OBJECTS=()
for unit in sd-bus sd-bus-message sd-bus-object sd-bus-error; do
    object="$BUILD_DIR/$unit.o"
    "$CLANG" "${CFLAGS[@]}" -c "$SOURCE_DIR/src/$unit.c" -o "$object"
    OBJECTS+=("$object")
done

LIBRARY="$BUILD_DIR/libsystemd.so.0"
"$LLD" -m elf_x86_64 -shared --no-undefined --as-needed \
    -z relro -z now -z noexecstack -z max-page-size=0x1000 \
    --hash-style=both -soname libsystemd.so.0 -s \
    -L"$SYSROOT/usr/local/lib" -L"$ROOT_DIR/build" \
    "${OBJECTS[@]}" "$DBUS_LIBRARY" "$ROOT_DIR/build/libm.so.6" "$ROOT_DIR/build/libc.so.6" \
    -o "$LIBRARY"

ELF_INFO="$("$READELF" -h -l -d "$LIBRARY")"
if ! grep -Fq 'Class:                             ELF64' <<<"$ELF_INFO" || \
   ! grep -Fq 'Machine:                           Advanced Micro Devices X86-64' <<<"$ELF_INFO" || \
   ! grep -Fq 'Library soname: [libsystemd.so.0]' <<<"$ELF_INFO" || \
   ! grep -Fq 'Shared library: [libdbus-1.so.3]' <<<"$ELF_INFO" || \
   ! grep -Fq 'GNU_RELRO' <<<"$ELF_INFO" || \
   ! grep -Fq 'BIND_NOW' <<<"$ELF_INFO" || \
   ! grep -Fq 'GNU_STACK' <<<"$ELF_INFO"; then
    echo "libsystemd compatibility output has an invalid ABI, dependency, or hardening" >&2
    exit 1
fi
if grep -Fq 'GNU_STACK' <<<"$ELF_INFO" && grep -Eq 'GNU_STACK.*RWE' <<<"$ELF_INFO"; then
    echo "libsystemd compatibility output has an executable stack" >&2
    exit 1
fi

install -d "$SYSROOT/usr/local/lib" "$SYSROOT/usr/local/lib/pkgconfig" "$SYSROOT/usr/local/include/systemd"
install -m 0755 "$LIBRARY" "$SYSROOT/usr/local/lib/libsystemd.so.0"
if ! ln -sfn libsystemd.so.0 "$SYSROOT/usr/local/lib/libsystemd.so"; then
    install -m 0755 "$LIBRARY" "$SYSROOT/usr/local/lib/libsystemd.so"
fi
install -m 0644 "$SOURCE_DIR/include/systemd/sd-bus.h" "$SYSROOT/usr/local/include/systemd/sd-bus.h"
printf '%s\n' \
    'prefix=/usr/local' \
    'libdir=${prefix}/lib' \
    'includedir=${prefix}/include' \
    '' \
    'Name: libsystemd' \
    'Description: akaOS sd-bus compatibility library backed by libdbus' \
    'Version: 0' \
    'Libs: -L${libdir} -lsystemd' \
    'Cflags: -I${includedir}' \
    'Requires.private: dbus-1' \
    > "$SYSROOT/usr/local/lib/pkgconfig/libsystemd.pc"

echo "[DONE] sd-bus compatibility library: $SYSROOT/usr/local/lib/libsystemd.so.0"

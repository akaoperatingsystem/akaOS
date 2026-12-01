#!/usr/bin/env bash
set -euo pipefail

unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH
unset PKG_CONFIG_PATH

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCE_DIR="$ROOT_DIR/userspace/libcompat/sd-bus"
BUILD_DIR="$SOURCE_DIR/build"
SYSROOT="$ROOT_DIR/build/upstream-sysroot/graphics-x86_64"
LLVM_RESOURCE_DIR="${AKAOS_LLVM_RESOURCE_DIR:-/usr/lib/llvm-21/lib/clang/21/include}"
CLANG="${AKAOS_CLANG:-clang}"
LLD="${AKAOS_LLD:-ld.lld}"
READELF="${AKAOS_LLVM_READELF:-llvm-readelf}"

if [[ "${AKAOS_SD_BUS_SKIP_BUILD:-0}" != "1" ]]; then
    "$ROOT_DIR/tools/build-sd-bus-compat.sh"
fi
for command_name in "$CLANG" "$LLD" "$READELF"; do
    if ! command -v "$command_name" >/dev/null 2>&1; then
        echo "Missing sd-bus smoke build tool: $command_name" >&2
        exit 2
    fi
done
for required_file in \
    "$SYSROOT/usr/local/lib/libsystemd.so.0" \
    "$SYSROOT/usr/local/lib/libdbus-1.so.3" \
    "$SYSROOT/usr/local/lib/pkgconfig/libsystemd.pc" \
    "$ROOT_DIR/build/libc.so.6" "$ROOT_DIR/build/libm.so.6" \
    "$ROOT_DIR/build/user-dynamic-crt0.o" \
    "$ROOT_DIR/userspace/linker/user-dynamic.ld"; do
    if [[ ! -f "$required_file" ]]; then
        echo "Missing sd-bus smoke prerequisite: $required_file" >&2
        exit 2
    fi
done

mkdir -p "$BUILD_DIR"
CFLAGS=(
    --target=x86_64-unknown-none-elf -std=c17 -O2
    -Wall -Wextra -Werror -ffreestanding -fno-builtin
    -fstack-protector-strong -fPIE -D_FORTIFY_SOURCE=2
    -mno-red-zone -mcmodel=small
    -nostdinc -idirafter "$LLVM_RESOURCE_DIR"
    -D__AKAOS__
    -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include"
    -I"$SOURCE_DIR/include"
)
"$CLANG" "${CFLAGS[@]}" -c "$SOURCE_DIR/tests/smoke.c" -o "$BUILD_DIR/smoke.o"
SMOKE="$BUILD_DIR/sd-bus-compat-smoke.ELF"
"$LLD" -m elf_x86_64 -pie --eh-frame-hdr \
    -z relro -z now -z noexecstack -z max-page-size=0x1000 -s --strip-all \
    --dynamic-linker /lib/ld-akaos.so \
    -T "$ROOT_DIR/userspace/linker/user-dynamic.ld" \
    "$ROOT_DIR/build/user-dynamic-crt0.o" "$BUILD_DIR/smoke.o" \
    --no-as-needed "$SYSROOT/usr/local/lib/libsystemd.so.0" \
    "$SYSROOT/usr/local/lib/libdbus-1.so.3" \
    "$ROOT_DIR/build/libm.so.6" "$ROOT_DIR/build/libc.so.6" \
    -o "$SMOKE"

ELF_INFO="$("$READELF" -h -l -d "$SMOKE")"
if ! grep -Fq 'Class:                             ELF64' <<<"$ELF_INFO" || \
   ! grep -Fq 'Machine:                           Advanced Micro Devices X86-64' <<<"$ELF_INFO" || \
   ! grep -Fq 'Requesting program interpreter: /lib/ld-akaos.so' <<<"$ELF_INFO" || \
   ! grep -Fq 'Shared library: [libsystemd.so.0]' <<<"$ELF_INFO" || \
   ! grep -Fq 'Shared library: [libdbus-1.so.3]' <<<"$ELF_INFO" || \
   ! grep -Fq 'GNU_RELRO' <<<"$ELF_INFO" || \
   ! grep -Fq 'BIND_NOW' <<<"$ELF_INFO"; then
    echo "sd-bus smoke executable has an invalid ABI, dependency, or hardening" >&2
    exit 1
fi

echo "[PASS] sd-bus compatibility cross-build, exported ABI, hardening, and smoke link"
if [[ -n "${AKAOS_SD_BUS_GUEST_RUNNER:-}" ]]; then
    "$AKAOS_SD_BUS_GUEST_RUNNER" "$SMOKE"
    echo "[PASS] sd-bus compatibility target smoke"
else
    echo "[SKIP] target execution; set AKAOS_SD_BUS_GUEST_RUNNER to a guest command runner"
fi

#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/tools/host-common.sh"
LLVM_RESOURCE_DIR="$(akaos_clang_resource_include || printf '%s' /usr/lib/llvm-21/lib/clang/21/include)"
EXT4="${AKAOS_EXT4_ROOT:-}"
if [[ -n "$EXT4" && -d "$EXT4/cxx/include/c++/v1" && -d "$EXT4/sys/usr/local/include" ]]; then
    CXX_INC="$EXT4/cxx/include/c++/v1"
    SDK_INC="$EXT4/sdk/include"
    LIBC_INC="$EXT4/libc/include"
    SHIM_INC="$EXT4/shim"
    SYS_LOCAL_INC="$EXT4/sys/usr/local/include"
    SYS_USR_INC="$EXT4/sys/usr/include"
else
    SYSROOT="$ROOT_DIR/build/upstream-sysroot/graphics-x86_64"
    CXX_RUNTIME="$ROOT_DIR/build/cxx-runtime/llvm-21.1.8/x86_64"
    CXX_INC="$CXX_RUNTIME/include/c++/v1"
    SDK_INC="$ROOT_DIR/sdk/include"
    LIBC_INC="$ROOT_DIR/userspace/libc/include"
    SHIM_INC="$ROOT_DIR/xscore/include/shim"
    SYS_LOCAL_INC="$SYSROOT/usr/local/include"
    SYS_USR_INC="$SYSROOT/usr/include"
fi
args=()
while (($#)); do
    arg="$1"; shift
    case "$arg" in
        -I/usr/include*|-isystem/usr/include*) ;;
        -I|-isystem)
            if [[ "${1:-}" == /usr/include* ]]; then
                shift
            else
                args+=("$arg")
            fi
            ;;
        *) args+=("$arg") ;;
    esac
done
exec clang++ --target=x86_64-unknown-none-elf \
    -nostdinc -nostdinc++ -idirafter "$LLVM_RESOURCE_DIR" \
    -I"$CXX_INC" -D_LIBCPP_PROVIDES_DEFAULT_RUNE_TABLE \
    -ffreestanding -fno-builtin -fstack-protector-strong -fPIC \
    -D_FORTIFY_SOURCE=2 -D__AKAOS__ -D__linux__ -D__linux -DSK_BUILD_FOR_UNIX \
    -D_FILE_OFFSET_BITS=64 -D_LARGEFILE_SOURCE \
    -fexceptions -frtti \
    -I"$SDK_INC" -I"$LIBC_INC" -I"$SHIM_INC" \
    -isystem "$SYS_LOCAL_INC/freetype2" \
    -isystem "$SYS_LOCAL_INC/harfbuzz" \
    -isystem "$SYS_LOCAL_INC/libpng16" \
    -isystem "$SYS_LOCAL_INC" -isystem "$SYS_USR_INC" \
    "${args[@]}"

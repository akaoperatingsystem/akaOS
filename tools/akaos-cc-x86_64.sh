#!/usr/bin/env bash
# Cross compiler wrapper: compile with Clang, link directly with LLD.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/tools/host-common.sh"
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH
LLVM_RESOURCE_DIR="$(akaos_clang_resource_include || printf '%s' /usr/lib/llvm-21/lib/clang/21/include)"
if [[ $# -eq 1 && "$1" == "-dumpmachine" ]]; then
    printf '%s\n' "${AKAOS_AUTOCONF_HOST:-x86_64-akaos-linux-gnu}"
    exit 0
fi
if [[ $# -eq 1 && ( "$1" == "-dumpversion" || "$1" == "--version" ) ]]; then
    exec clang "$1"
fi
compile_mode=0
has_source=0
shared_link=0
relocatable_link=0
static_link=0
optimization=""
for arg in "$@"; do
    case "$arg" in
        -c|-E|-S|-M|-MM) compile_mode=1 ;;
        *.c|*.cc|*.cpp|*.cxx|*.C|*.m|*.mm|*.S|*.s) has_source=1 ;;
        -shared) shared_link=1 ;;
        -r) relocatable_link=1 ;;
        -static) static_link=1 ;;
        -O0|-O|-O1|-O2|-O3|-O4|-Og|-Os|-Oz|-Ofast) optimization="$arg" ;;
    esac
done
args=()
while (($#)); do
    arg="$1"; shift
    case "$arg" in
        -c|-E|-S|-M|-MM)
            compile_mode=1; args+=("$arg")
            ;;
        -o)
            args+=("-o" "$1"); shift
            ;;
        -o*)
            args+=("-o" "${arg#-o}")
            ;;
        -Wl,*)
            if (( compile_mode || has_source )); then
                args+=("$arg")
            else
                # Direct LLD invocation needs comma-separated driver options
                # expanded into separate linker arguments.
                IFS=',' read -r -a linker_args <<< "${arg#-Wl,}"
                args+=("${linker_args[@]}")
            fi
            ;;
        -I|-D|-include|-isystem|-idirafter|-x)
            # The include paths and the definitions belong to the compiler,
            # and a test that compiles and links in one step needs them as
            # well.  A step that only links does not.
            if (( compile_mode || has_source )); then args+=("$arg" "$1"); fi
            shift
            ;;
        -D_FORTIFY_SOURCE=*|-U_FORTIFY_SOURCE)
            # The wrapper selects level 2 only for optimized compilations.
            ;;
        -I*|-D*)
            # The build systems pass the include paths and the definitions
            # with the value attached to the option.
            if (( compile_mode || has_source )); then args+=("$arg"); fi
            ;;
        -T|-z|-m|-soname|-version-script)
            args+=("$arg" "$1")
            shift
            ;;
        -fno-stack-*|-fstack-protector-*|-no-pie|-nopie)
            # Userspace hardening is mandatory even when an upstream build
            # system supplies its older, unprotected defaults.
            ;;
        -nostdinc|-f*|-O*|-std=*|-W*) if (( compile_mode || has_source )); then args+=("$arg"); fi ;;
        -fuse-ld=*) ;;
        -pie)
            if (( ! shared_link )); then args+=("$arg"); fi
            ;;
        -lc)
            if (( ! compile_mode && ! static_link )) && [[ -f "$ROOT_DIR/build/libc.so.6" ]]; then
                args+=("$ROOT_DIR/build/libc.so.6")
            else
                args+=("$arg")
            fi
            ;;
        -lm)
            if (( ! compile_mode && ! static_link )) && [[ -f "$ROOT_DIR/build/libm.so.6" ]]; then
                args+=("$ROOT_DIR/build/libm.so.6")
            else
                args+=("$arg")
            fi
            ;;
        *.c|*.cc|*.cpp|*.cxx|*.C|*.m|*.mm|*.S|*.s|*.o|*.lo|*.a|*.so|*.so.*|-L*|-l*|-shared|-static|-nostdlib|-s|-r|--gc-sections|--eh-frame-hdr|--allow-shlib-undefined|--no-undefined|--as-needed|--no-as-needed)
            args+=("$arg")
            ;;
        --*) args+=("$arg") ;;
        -*) if (( compile_mode || has_source )); then args+=("$arg"); fi ;;
        *) args+=("$arg");;
    esac
done

position_flag=-fPIE
if (( shared_link )); then
    position_flag=-fPIC
fi
compile_flags=(-ffreestanding -fno-builtin -fstack-protector-strong "$position_flag")
if [[ -n "$optimization" && "$optimization" != "-O0" ]]; then
    compile_flags+=(-D_FORTIFY_SOURCE=2)
fi
if (( compile_mode || has_source )); then
    link_flags=()
    if (( ! compile_mode )); then
        link_flags=(-nostartfiles -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-s -Wl,--strip-all)
        if (( ! shared_link && ! relocatable_link )); then
            link_flags+=(-pie)
        fi
        # A one-step source build has a known output kind; enforce its
        # position-independence after any legacy upstream CFLAGS.
        link_flags+=("$position_flag")
    fi
    exec clang --target=x86_64-unknown-none-elf -fuse-ld=lld -nostdinc -idirafter "$LLVM_RESOURCE_DIR" \
        "${compile_flags[@]}" \
        -D__AKAOS__ -I"$ROOT_DIR/sdk/include" -I"$ROOT_DIR/userspace/libc/include" \
        "${args[@]}" "${link_flags[@]}"
fi

link_flags=(-z relro -z now -z noexecstack -s --strip-all)
if (( ! shared_link && ! relocatable_link )); then
    link_flags+=(-pie)
fi
exec ld.lld -m elf_x86_64 "${args[@]}" "${link_flags[@]}"

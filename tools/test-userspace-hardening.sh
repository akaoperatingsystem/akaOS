#!/usr/bin/env bash
# Verify hardening on rebuilt akaOS userspace ELF executables and libraries.
set -euo pipefail
export LC_ALL=C

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    printf 'Usage: %s [ELF ...]\n' "$0"
    printf 'Without arguments, inspect representative rebuilt x86_64 artifacts and any available architecture/desktop artifacts.\n'
    exit 0
fi

if [[ -n "${AKAOS_READELF:-}" ]]; then
    READELF="$AKAOS_READELF"
elif command -v llvm-readelf >/dev/null 2>&1; then
    READELF="$(command -v llvm-readelf)"
elif command -v readelf >/dev/null 2>&1; then
    READELF="$(command -v readelf)"
else
    echo "Missing readelf (install llvm or binutils)" >&2
    exit 2
fi

failures=0
checked=0
skipped=0

fail() {
    printf '  FAIL: %s\n' "$*" >&2
    failures=$((failures + 1))
}

inspect_elf() {
    local file="$1"
    local kind header programs sections dynamic type machine stack_line
    local resolved relro=0
    resolved="$(readlink -f "$file")"

    case "$resolved" in
        *.so|*.so.*) kind=shared ;;
        *) kind=executable ;;
    esac

    printf '[CHECK] %s (%s)\n' "$file" "$kind"
    if ! header="$("$READELF" -hW "$resolved" 2>&1)"; then
        fail "cannot read ELF header: $header"
        return
    fi
    if ! programs="$("$READELF" -lW "$resolved" 2>&1)"; then
        fail "cannot read program headers"
        return
    fi
    if ! sections="$("$READELF" -SW "$resolved" 2>&1)"; then
        fail "cannot read section headers"
        return
    fi
    dynamic="$("$READELF" -dW "$resolved" 2>&1 || true)"

    type="$(awk '/^[[:space:]]*Type:/ { sub(/^[^:]*:[[:space:]]*/, ""); print $1; exit }' <<<"$header")"
    machine="$(awk -F: '/^[[:space:]]*Machine:/ { sub(/^[[:space:]]*/, "", $2); print $2; exit }' <<<"$header")"
    if [[ "$type" != "DYN" ]]; then
        fail "expected ET_DYN, got ${type:-unknown}"
    fi
    if [[ "$kind" == "executable" ]] && grep -q '^There is no dynamic section' <<<"$dynamic"; then
        printf '  PIE: ET_DYN static PIE (no dynamic section)\n'
    elif [[ "$kind" == "executable" ]] &&
         ! grep -Eq '\(FLAGS_1\).*[[:space:]]PIE([[:space:]]|$)' <<<"$dynamic"; then
        fail "dynamic executable lacks DF_1_PIE"
    else
        printf '  PIE: ET_DYN%s\n' "$([[ "$kind" == "shared" ]] && printf ' shared object' || printf '')"
    fi

    if grep -q 'GNU_RELRO' <<<"$programs"; then
        relro=1
    else
        fail "missing PT_GNU_RELRO"
    fi
    if grep -Eq '\(BIND_NOW\)|\(FLAGS_1\).*[[:space:]]NOW([[:space:]]|$)' <<<"$dynamic"; then
        printf '  RELRO: full (BIND_NOW/DF_1_NOW)\n'
    elif grep -q '^There is no dynamic section' <<<"$dynamic"; then
        if (( relro )); then
            printf '  RELRO: PT_GNU_RELRO present; NOW is not applicable to static PIE\n'
        fi
    else
        fail "missing BIND_NOW/DF_1_NOW"
    fi

    stack_line="$(awk '/GNU_STACK/ { print; exit }' <<<"$programs")"
    if [[ -z "$stack_line" ]]; then
        fail "missing PT_GNU_STACK"
    elif grep -Eq 'GNU_STACK.*[[:space:]]RWE([[:space:]]|$)' <<<"$stack_line" ||
         ! grep -Eq 'GNU_STACK.*[[:space:]]RW([[:space:]]|$)' <<<"$stack_line"; then
        fail "PT_GNU_STACK is executable or not writable: $stack_line"
    else
        printf '  STACK: non-executable PT_GNU_STACK (%s)\n' "${machine:-unknown machine}"
    fi

    if grep -Eq '[[:space:]]\.symtab[[:space:]]' <<<"$sections"; then
        fail "unstripped .symtab remains"
    fi
    checked=$((checked + 1))
}

if (( $# )); then
    artifacts=("$@")
else
    required=(
        "$ROOT_DIR/build/HELLO.ELF"
        "$ROOT_DIR/build/CAT.ELF"
        "$ROOT_DIR/build/XSERVER.ELF"
        "$ROOT_DIR/build/LD_AKAOS.ELF"
        "$ROOT_DIR/build/DYNAMIC_HELLO.ELF"
        "$ROOT_DIR/build/CXXABI_TEST.ELF"
        "$ROOT_DIR/build/libc.so.6"
        "$ROOT_DIR/build/libm.so.6"
        "$ROOT_DIR/build/libc++.so.1"
        "$ROOT_DIR/build/libakaos-demo.so"
    )
    optional=(
        "$ROOT_DIR/build/QT_WAYLAND_SMOKE.ELF"
        "$ROOT_DIR/build/QT_QUICK_WAYLAND_SMOKE.ELF"
        "$ROOT_DIR/build/upstream-sysroot/graphics-x86_64/usr/local/bin/openbox"
        "$ROOT_DIR/build/upstream-sysroot/graphics-x86_64/usr/local/lib/libsysstat-qt6.so.1.1.0"
        "$ROOT_DIR/build/upstream-sysroot/qtbase-6.12.0-x86_64/usr/local/lib/libQt6Core.so.6.12.0"
        "$ROOT_DIR/build/user32/HELLO.ELF"
        "$ROOT_DIR/build/user32/DYNAMIC_HELLO.ELF"
        "$ROOT_DIR/build/user32/libc.so.6"
        "$ROOT_DIR/build/user_aarch64/HELLO.ELF"
        "$ROOT_DIR/build/user_aarch64/DYNAMIC_HELLO.ELF"
        "$ROOT_DIR/build/user_aarch64/libc.so.6"
        "$ROOT_DIR/build/user_arm32/HELLO.ELF"
        "$ROOT_DIR/build/user_arm32/DYNAMIC_HELLO.ELF"
        "$ROOT_DIR/build/user_arm32/libc.so.6"
        "$ROOT_DIR/build/user_riscv64/HELLO.ELF"
        "$ROOT_DIR/build/user_riscv64/DYNAMIC_HELLO.ELF"
        "$ROOT_DIR/build/user_riscv64/libc.so.6"
        "$ROOT_DIR/build/user_riscv32/HELLO.ELF"
        "$ROOT_DIR/build/user_riscv32/DYNAMIC_HELLO.ELF"
        "$ROOT_DIR/build/user_riscv32/libc.so.6"
    )
    artifacts=()
    for file in "${required[@]}"; do
        if [[ -f "$file" ]]; then
            artifacts+=("$file")
        else
            fail "required rebuilt artifact is missing: $file"
        fi
    done
    for file in "${optional[@]}"; do
        reference=""
        case "$file" in
            "$ROOT_DIR/build/user32/"*) reference="$ROOT_DIR/tools/build-user-32.sh" ;;
            "$ROOT_DIR/build/user_aarch64/"*) reference="$ROOT_DIR/tools/build-user-aarch64.sh" ;;
            "$ROOT_DIR/build/user_arm32/"*) reference="$ROOT_DIR/tools/build-user-arm32.sh" ;;
            "$ROOT_DIR/build/user_riscv64/"*) reference="$ROOT_DIR/tools/build-user-riscv64.sh" ;;
            "$ROOT_DIR/build/user_riscv32/"*) reference="$ROOT_DIR/tools/build-user-riscv32.sh" ;;
            "$ROOT_DIR/build/QT_"*|"$ROOT_DIR/build/upstream-sysroot/qtbase-"*|\
            "$ROOT_DIR/build/upstream-sysroot/graphics-x86_64/usr/local/lib/libsysstat-qt6.so.1.1.0")
                reference="$ROOT_DIR/tools/qtbase-akaos-x86_64.cmake"
                ;;
            "$ROOT_DIR/build/upstream-sysroot/graphics-x86_64/usr/local/bin/openbox")
                reference="$ROOT_DIR/tools/build-upstream-openbox.sh"
                if [[ ! -f "$HOME/.cache/akaos/openbox/build/.akaos-userspace-hardening-v2" &&
                      ! -f "${AKAOS_OPENBOX_WORKROOT:-$HOME/.cache/akaos/openbox}/build/.akaos-userspace-hardening-v2" ]]; then
                    reference="$file"
                fi
                ;;
        esac
        if [[ -f "$file" && ( -z "$reference" || "$file" -nt "$reference" ) ]]; then
            artifacts+=("$file")
        else
            printf '[SKIP] %s\n' "$file"
            skipped=$((skipped + 1))
        fi
    done
fi

for file in "${artifacts[@]}"; do
    if [[ -f "$file" ]]; then
        inspect_elf "$file"
    else
        fail "artifact is missing: $file"
    fi
done

if (( failures )); then
    printf '[FAIL] %d artifact(s) checked, %d skipped, %d hardening failure(s)\n' \
        "$checked" "$skipped" "$failures" >&2
    exit 1
fi
printf '[PASS] %d artifact(s) checked, %d optional artifact(s) skipped\n' "$checked" "$skipped"

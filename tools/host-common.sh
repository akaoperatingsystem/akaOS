#!/usr/bin/env bash
# Cross-distribution host resource discovery. This file is sourced.

# Prevent host SDK environment variables (e.g., CPATH/C_INCLUDE_PATH) from
# leaking foreign libc headers ahead of freestanding toolchain includes.
unset CPATH C_INCLUDE_PATH CPLUS_INCLUDE_PATH OBJC_INCLUDE_PATH LIBRARY_PATH

akaos_find_dejavu_font() {
    local candidate
    if [[ -n "${AKAOS_FONT_FILE:-}" ]]; then
        if [[ -f "$AKAOS_FONT_FILE" ]]; then
            printf '%s\n' "$AKAOS_FONT_FILE"
            return 0
        fi
        echo "AKAOS_FONT_FILE does not exist: $AKAOS_FONT_FILE" >&2
        return 1
    fi

    for candidate in \
        /usr/share/fonts/truetype/dejavu/DejaVuSans.ttf \
        /usr/share/fonts/dejavu/DejaVuSans.ttf \
        /usr/share/fonts/TTF/DejaVuSans.ttf \
        /usr/share/fonts/truetype/ttf-dejavu/DejaVuSans.ttf; do
        if [[ -f "$candidate" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    echo "Unable to locate DejaVu Sans. Install your distribution's DejaVu font package." >&2
    return 1
}

akaos_find_dejavu_mono_font() {
    local candidate
    if [[ -n "${AKAOS_MONO_FONT_FILE:-}" ]]; then
        if [[ -f "$AKAOS_MONO_FONT_FILE" ]]; then
            printf '%s\n' "$AKAOS_MONO_FONT_FILE"
            return 0
        fi
        echo "AKAOS_MONO_FONT_FILE does not exist: $AKAOS_MONO_FONT_FILE" >&2
        return 1
    fi

    for candidate in \
        /usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf \
        /usr/share/fonts/dejavu/DejaVuSansMono.ttf \
        /usr/share/fonts/TTF/DejaVuSansMono.ttf \
        /usr/share/fonts/truetype/ttf-dejavu/DejaVuSansMono.ttf; do
        if [[ -f "$candidate" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

akaos_find_grub_platform_dir() {
    local platform="$1"
    local override="${2:-}"
    local candidate

    if [[ -n "$override" ]]; then
        if [[ -d "$override" ]]; then
            printf '%s\n' "$override"
            return 0
        fi
        return 1
    fi

    for candidate in \
        "/usr/lib/grub/$platform" \
        "/usr/lib/grub2/$platform" \
        "/usr/lib64/grub2/$platform" \
        "/usr/share/grub/$platform" \
        "/usr/share/grub2/$platform"; do
        if [[ -d "$candidate" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

akaos_detect_cpu_count() {
    local count
    count="$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4)"
    if [[ ! "$count" =~ ^[0-9]+$ ]] || [[ "$count" -lt 1 ]]; then
        count=4
    fi
    printf '%s\n' "$count"
}

akaos_clang_resource_include() {
    if [[ -n "${AKAOS_LLVM_RESOURCE_DIR:-}" && -d "$AKAOS_LLVM_RESOURCE_DIR" ]]; then
        printf '%s\n' "$AKAOS_LLVM_RESOURCE_DIR"
        return 0
    fi
    if command -v clang >/dev/null 2>&1; then
        local res_dir
        res_dir="$(clang -print-resource-dir 2>/dev/null || true)"
        if [[ -n "$res_dir" && -d "$res_dir/include" ]]; then
            printf '%s\n' "$res_dir/include"
            return 0
        fi
    fi
    if [[ -d /usr/lib/llvm-21/lib/clang/21/include ]]; then
        printf '%s\n' "/usr/lib/llvm-21/lib/clang/21/include"
        return 0
    fi
    return 1
}

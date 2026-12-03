#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
BIOS_ROOT="$BUILD_DIR/bios-root"
KERNEL="${AKAOS_BIOS_KERNEL:-$BUILD_DIR/XSCORE-BIOS.ELF}"
UEFI_LOADER="$BUILD_DIR/esp/EFI/BOOT/BOOTX64.EFI"
UEFI_KERNEL="${AKAOS_UEFI_KERNEL:-$BUILD_DIR/XSCORE.ELF}"
EFI_IMAGE="$BUILD_DIR/akaos-efi-boot.img"
OUTPUT="${AKAOS_ISO_OUTPUT:-$BUILD_DIR/akaos.iso}"

usage() {
    cat <<'EOF'
Usage: ./tools/build-bios.sh [--firmware uefi|bios|both] [--boot-mode splash|text|both] [--test] [--verbose] [--no-build]

Creates an x86_64 ISO strictly scoped to the selected firmware target:
  --firmware bios : Legacy BIOS GRUB Multiboot2 only (no UEFI artifacts)
  --firmware uefi : Native UEFI El Torito FAT image only (no BIOS GRUB artifacts)
  --firmware both : Hybrid BIOS GRUB + native UEFI El Torito ISO (default)
The internal --no-build option is used by build.sh after the common build.

Optional environment overrides: AKAOS_BIOS_KERNEL, AKAOS_UEFI_KERNEL, and
AKAOS_ISO_OUTPUT select alternate kernel and output paths.
EOF
}

source "$ROOT_DIR/tools/host-common.sh"

test_mode=0
verbose_mode=0
build_kernel=1
boot_mode=splash
firmware=both
while [[ $# -gt 0 ]]; do
    case "$1" in
        --firmware)
            firmware="${2:-}"
            shift 2
            ;;
        --test)
            test_mode=1
            shift
            ;;
        --verbose)
            verbose_mode=1
            boot_mode=text
            shift
            ;;
        --boot-mode)
            if [[ $# -ge 2 ]]; then
                boot_mode="$2"
                case "$boot_mode" in
                    text|verbose)
                        boot_mode=text
                        verbose_mode=1
                        ;;
                    splash|quiet)
                        boot_mode=splash
                        verbose_mode=0
                        ;;
                    both)
                        boot_mode=both
                        ;;
                    *)
                        echo "Unsupported boot mode '$boot_mode' (expected splash, text, or both)" >&2
                        exit 2
                        ;;
                esac
                shift 2
            else
                shift
            fi
            ;;
        --no-build)
            build_kernel=0
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option '$1'" >&2
            usage >&2
            exit 2
            ;;
    esac
done

case "$firmware" in
    uefi|bios|both) ;;
    *)
        echo "Unsupported firmware '$firmware' (expected uefi, bios, or both)" >&2
        exit 2
        ;;
esac

need_bios=0
need_uefi=0
if [[ "$firmware" == "bios" || "$firmware" == "both" ]]; then need_bios=1; fi
if [[ "$firmware" == "uefi" || "$firmware" == "both" ]]; then need_uefi=1; fi

missing_prereq=0
if [[ "$need_bios" -eq 1 && ! -f "$KERNEL" ]]; then missing_prereq=1; fi
if [[ "$need_uefi" -eq 1 && ( ! -f "$UEFI_LOADER" || ! -f "$UEFI_KERNEL" ) ]]; then missing_prereq=1; fi
if [[ "$missing_prereq" -eq 1 ]]; then
    if [[ "$build_kernel" -eq 0 ]]; then
        echo "Missing required kernel/loader payload for firmware '$firmware'; run ./build.sh first" >&2
        exit 1
    fi
    "$ROOT_DIR/build.sh" --arch x86_64 --firmware "$firmware" --disk-type iso --boot-mode "$boot_mode"
fi

required_tools=(xorriso)
if [[ "$need_bios" -eq 1 ]]; then
    required_tools+=(grub-mkrescue grub-file)
fi
if [[ "$need_uefi" -eq 1 ]]; then
    required_tools+=(mkfs.fat mmd mcopy truncate)
fi
for tool in "${required_tools[@]}"; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "Missing ISO build dependency: $tool" >&2
        exit 1
    fi
done

ISO_STAGING_DIR="$(mktemp -d /tmp/akaos-iso.XXXXXX)"
STAGING_OUTPUT="$ISO_STAGING_DIR/akaos.iso"
STAGING_BIOS_ROOT="$ISO_STAGING_DIR/bios-root"
cleanup_staged_iso() {
    if [[ "$(realpath -- "$ISO_STAGING_DIR")" == /tmp/akaos-iso.* ]]; then
        rm -rf -- "$ISO_STAGING_DIR"
    fi
}
trap cleanup_staged_iso EXIT

rm -rf "$BIOS_ROOT"
mkdir -p "$BIOS_ROOT"

if [[ "$need_bios" -eq 1 ]]; then
    grub-file --is-x86-multiboot2 "$KERNEL"
    mkdir -p "$BIOS_ROOT/boot/grub"
    cp "$KERNEL" "$BIOS_ROOT/boot/XSCORE.ELF"

    test_arg=""
    if [[ "$test_mode" -eq 1 ]]; then test_arg=" AKAOS.TEST"; fi

    {
        if [[ "$boot_mode" == "both" ]]; then
            local_default_entry=0
            if [[ "$verbose_mode" -eq 1 ]]; then local_default_entry=1; fi
            printf 'set timeout=3\n'
            printf 'set default=%s\n' "$local_default_entry"
        else
            printf 'set timeout=0\n'
            printf 'set default=0\n'
        fi
        printf 'set gfxmode=1024x768x32\n'
        printf 'set gfxpayload=keep\n'
        printf 'insmod all_video\n'
        printf 'insmod gfxterm\n'
        if [[ "$boot_mode" != "splash" ]]; then
            printf 'terminal_output gfxterm\n'
        fi
        if [[ "$boot_mode" == "splash" ]]; then
            printf "menuentry 'akaOS' {\n"
            printf '    multiboot2 /boot/XSCORE.ELF splash%s\n' "$test_arg"
            printf '    boot\n'
            printf '}\n'
        elif [[ "$boot_mode" == "text" ]]; then
            printf "menuentry 'akaOS (Text Console)' {\n"
            printf '    multiboot2 /boot/XSCORE.ELF verbose%s\n' "$test_arg"
            printf '    boot\n'
            printf '}\n'
        else
            printf "menuentry 'akaOS (Graphical Splash)' {\n"
            printf '    multiboot2 /boot/XSCORE.ELF splash%s\n' "$test_arg"
            printf '    boot\n'
            printf '}\n'
            printf "menuentry 'akaOS (Text Console)' {\n"
            printf '    multiboot2 /boot/XSCORE.ELF verbose%s\n' "$test_arg"
            printf '    boot\n'
            printf '}\n'
        fi
    } > "$BIOS_ROOT/boot/grub/grub.cfg"
fi

if [[ "$need_uefi" -eq 1 ]]; then
    # UEFI optical boot uses an El Torito no-emulation FAT image sized for XSCORE.ELF + headroom.
    kernel_bytes=$(stat -c '%s' "$UEFI_KERNEL")
    efi_image_bytes=$(((kernel_bytes + 8 * 1024 * 1024 + 1024 * 1024 - 1) /
        (1024 * 1024) * 1024 * 1024))
    if (( efi_image_bytes < 33 * 1024 * 1024 )); then
        efi_image_bytes=$((33 * 1024 * 1024))
        efi_fat_type=16
    else
        efi_fat_type=32
    fi
    truncate -s "$efi_image_bytes" "$EFI_IMAGE"
    mkfs.fat -F "$efi_fat_type" -n AKAOS_EFI "$EFI_IMAGE" >/dev/null
    mmd -i "$EFI_IMAGE" ::/EFI ::/EFI/BOOT
    mcopy -o -i "$EFI_IMAGE" "$UEFI_LOADER" ::/EFI/BOOT/BOOTX64.EFI
    mcopy -o -i "$EFI_IMAGE" "$UEFI_KERNEL" ::/XSCORE.ELF
    if [[ "$test_mode" -eq 1 ]]; then
        : > "$BUILD_DIR/AKAOS.TEST"
        mcopy -o -i "$EFI_IMAGE" "$BUILD_DIR/AKAOS.TEST" ::/AKAOS.TEST
    fi
    if [[ "$boot_mode" == "text" ]]; then
        : > "$BUILD_DIR/VERBOSE"
        mcopy -o -i "$EFI_IMAGE" "$BUILD_DIR/VERBOSE" ::/VERBOSE
    elif [[ "$boot_mode" == "both" ]]; then
        : > "$BUILD_DIR/BOOTBOTH"
        mcopy -o -i "$EFI_IMAGE" "$BUILD_DIR/BOOTBOTH" ::/BOOTBOTH
    else
        : > "$BUILD_DIR/SPLASH"
        mcopy -o -i "$EFI_IMAGE" "$BUILD_DIR/SPLASH" ::/SPLASH
    fi
    mkdir -p "$BIOS_ROOT/boot" "$BIOS_ROOT/EFI/BOOT"
    cp "$EFI_IMAGE" "$BIOS_ROOT/boot/akaos-efi.img"
    cp "$UEFI_LOADER" "$BIOS_ROOT/EFI/BOOT/BOOTX64.EFI"
else
    rm -f "$EFI_IMAGE"
fi

mkdir -p "$STAGING_BIOS_ROOT"
cp -a "$BIOS_ROOT/." "$STAGING_BIOS_ROOT/"

if [[ "$firmware" == "uefi" ]]; then
    xorriso -as mkisofs -R -J -volid AKAOS \
        -eltorito-platform efi -e boot/akaos-efi.img \
        -no-emul-boot -efi-boot-part --efi-boot-image \
        -o "$STAGING_OUTPUT" "$STAGING_BIOS_ROOT" >/dev/null
elif [[ "$firmware" == "bios" ]]; then
    grub_directory_args=()
    if [[ -n "${AKAOS_GRUB_DIRECTORY:-}" ]]; then
        grub_directory_args=(-d "$AKAOS_GRUB_DIRECTORY")
    elif bios_grub_dir="$(akaos_find_grub_platform_dir i386-pc "${AKAOS_GRUB_BIOS_DIRECTORY:-}" 2>/dev/null)"; then
        grub_directory_args=(-d "$bios_grub_dir")
    fi
    grub-mkrescue "${grub_directory_args[@]}" -o "$STAGING_OUTPUT" "$STAGING_BIOS_ROOT" >/dev/null
else
    grub_directory_args=()
    if [[ -n "${AKAOS_GRUB_DIRECTORY:-}" ]]; then
        grub_directory_args=(-d "$AKAOS_GRUB_DIRECTORY")
    elif bios_grub_dir="$(akaos_find_grub_platform_dir i386-pc "${AKAOS_GRUB_BIOS_DIRECTORY:-}" 2>/dev/null)"; then
        grub_directory_args=(-d "$bios_grub_dir")
    fi
    grub-mkrescue "${grub_directory_args[@]}" -o "$STAGING_OUTPUT" "$STAGING_BIOS_ROOT" \
        -eltorito-alt-boot -eltorito-platform efi -e boot/akaos-efi.img \
        -no-emul-boot -efi-boot-part --efi-boot-image >/dev/null
fi

cp -- "$STAGING_OUTPUT" "$OUTPUT"
echo "[DONE] $OUTPUT (firmware=$firmware, boot-mode=$boot_mode)"

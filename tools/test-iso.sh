#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/tools/qemu-common.sh"

if [[ "${AKAOS_TEST_SKIP_BUILD:-0}" != 1 ]]; then
    AKAOS_SKIP_UPSTREAM_REFRESH=1 "$ROOT_DIR/build.sh" --arch x86_64 --firmware both --disk-type iso --desktop none --software minimal --test
fi

ISO_IMAGE="$ROOT_DIR/build/akaos.iso"
STORAGE_IMAGE="$ROOT_DIR/build/akaos-iso-virtio-test.img"
UEFI_LOG="$ROOT_DIR/build/iso-uefi-test.log"
BIOS_LOG="$ROOT_DIR/build/iso-bios-test.log"
UEFI_SERIAL_LOG="$(make_qemu_serial_log)"
BIOS_SERIAL_LOG="$(make_qemu_serial_log)"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/akaos-iso-test.XXXXXX")"
trap 'rm -rf "$UEFI_SERIAL_LOG" "$BIOS_SERIAL_LOG" "$TMP_DIR"' EXIT
OVMF_CODE="$(find_ovmf_code)"
OVMF_VARS_SOURCE="$(find_ovmf_vars)"
OVMF_VARS="$ROOT_DIR/build/OVMF_VARS.iso-regression.fd"
TMP_ISO="$TMP_DIR/akaos.iso"
TMP_STORAGE="$TMP_DIR/akaos-iso-virtio-test.img"
TMP_OVMF_VARS="$TMP_DIR/OVMF_VARS.fd"

cp -f "$ISO_IMAGE" "$TMP_ISO"
cp -f "$OVMF_VARS_SOURCE" "$OVMF_VARS"
cp -f "$OVMF_VARS_SOURCE" "$TMP_OVMF_VARS"

set +e
# Each firmware boot mutates akaFS on the attached VirtIO test disk, so reset
# the disk before both the UEFI run and the subsequent legacy BIOS run.
init_virtio_test_disk "$TMP_STORAGE"
timeout 300s qemu-system-x86_64 \
    -machine q35 -m 256M \
    -drive if=pflash,format=raw,readonly=on,file="$OVMF_CODE" \
    -drive if=pflash,format=raw,file="$TMP_OVMF_VARS" \
    -cdrom "$TMP_ISO" -boot d \
    -drive if=none,format=raw,file="$TMP_STORAGE",id=akaos-storage \
    -device virtio-blk-pci,drive=akaos-storage \
    -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
    -display none -serial file:"$UEFI_SERIAL_LOG" -monitor none -no-reboot
uefi_status=$?
cp -f "$UEFI_SERIAL_LOG" "$UEFI_LOG"

init_virtio_test_disk "$TMP_STORAGE"
timeout 300s qemu-system-x86_64 \
    -machine q35 -m 256M \
    -cdrom "$TMP_ISO" -boot d \
    -drive if=none,format=raw,file="$TMP_STORAGE",id=akaos-storage \
    -device virtio-blk-pci,drive=akaos-storage \
    -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
    -display none -serial file:"$BIOS_SERIAL_LOG" -monitor none -no-reboot
bios_status=$?
cp -f "$BIOS_SERIAL_LOG" "$BIOS_LOG"
cp -f "$TMP_STORAGE" "$STORAGE_IMAGE"
set -e

if [[ "$uefi_status" -ne 33 || "$bios_status" -ne 33 ]]; then
    echo "[FAIL] ISO firmware exits: UEFI=$uefi_status BIOS=$bios_status (expected 33/33)" >&2
    exit 1
fi
grep -Fq "[INFO] akaOS UEFI loader starting" "$UEFI_LOG"
grep -Fq "[INFO] UEFI framebuffer initialized" "$UEFI_LOG"
grep -Fq "[PASS] akaOS user-mode milestone complete" "$UEFI_LOG"
grep -Fq "[INFO] BIOS Multiboot2 loader handoff received" "$BIOS_LOG"
grep -Fq "[INFO] BIOS framebuffer tag accepted" "$BIOS_LOG"
grep -Fq "[PASS] akaOS user-mode milestone complete" "$BIOS_LOG"

echo "[PASS] One akaos.iso booted successfully through UEFI and legacy BIOS."

#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/tools/qemu-common.sh"
TEST_LOG="$ROOT_DIR/build/bios-boot-test.log"
SERIAL_LOG="$(make_qemu_serial_log)"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/akaos-bios-test.XXXXXX")"
trap 'rm -rf "$SERIAL_LOG" "$TMP_DIR"' EXIT
STORAGE_IMAGE="$ROOT_DIR/build/akaos-bios-virtio-test.img"
TMP_ISO="$TMP_DIR/akaos.iso"
TMP_STORAGE="$TMP_DIR/akaos-bios-virtio-test.img"

AKAOS_SKIP_UPSTREAM_REFRESH=1 "$ROOT_DIR/build.sh" --arch x86_64 --firmware bios --disk-type iso --desktop none --software minimal --test

init_virtio_test_disk "$STORAGE_IMAGE"
cp -f "$ROOT_DIR/build/akaos.iso" "$TMP_ISO"
cp -f "$STORAGE_IMAGE" "$TMP_STORAGE"

set +e
timeout 300s qemu-system-x86_64 \
    -machine q35 \
    -m 256M \
    -cdrom "$TMP_ISO" \
    -boot d \
    -drive if=none,format=raw,file="$TMP_STORAGE",id=akaos-storage \
    -device virtio-blk-pci,drive=akaos-storage \
    -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
    -display none \
    -serial file:"$SERIAL_LOG" \
    -monitor none \
    -no-reboot
QEMU_STATUS=$?
set -e
cp -f "$SERIAL_LOG" "$TEST_LOG"
cp -f "$TMP_STORAGE" "$STORAGE_IMAGE"

cat "$TEST_LOG"
if [[ "$QEMU_STATUS" -ne 33 ]]; then
    echo "[FAIL] BIOS QEMU exited with status $QEMU_STATUS (expected 33)." >&2
    exit 1
fi
grep -Fq "[INFO] BIOS Multiboot2 loader handoff received" "$TEST_LOG"
grep -Fq "[INFO] BIOS framebuffer tag accepted" "$TEST_LOG"
grep -Fq "[INFO] GDT initialized" "$TEST_LOG"
grep -Fq "[INFO] XSCore virtual memory active" "$TEST_LOG"
grep -Fq "[INFO] virtio-blk sector read verified" "$TEST_LOG"
grep -Fq "[INFO] Created isolated user process 1" "$TEST_LOG"
grep -Fq "[PASS] akaOS user-mode milestone complete" "$TEST_LOG"
echo "[PASS] Automated BIOS boot test completed."

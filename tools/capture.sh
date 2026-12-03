#!/usr/bin/env bash
# Capture the XSCore boot screen as build/boot-screen.png.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/tools/qemu-common.sh"

BUILD_DIR="$ROOT_DIR/build"
SCREEN_PPM="$BUILD_DIR/boot-screen.ppm"
SCREEN_PNG="$BUILD_DIR/boot-screen.png"
CAPTURE_LOG="$BUILD_DIR/capture.log"
RUN_LOG="$(make_qemu_serial_log)"
trap 'rm -f "$RUN_LOG"' EXIT

"$ROOT_DIR/build.sh" >/dev/null

OVMF_CODE="$(find_ovmf_code)"
OVMF_VARS_SOURCE="$(find_ovmf_vars)"
OVMF_VARS="$BUILD_DIR/OVMF_VARS.capture.fd"
prepare_ovmf_vars "$OVMF_VARS_SOURCE" "$OVMF_VARS"

rm -f "$SCREEN_PPM" "$SCREEN_PNG"
: > "$RUN_LOG"
(
    # Capture right during the active Phase 3 splash window (before
    # xscore_shell_run clears the framebuffer to launch /bin/init), then resume
    # until boot screen milestone is logged.
    for _ in $(seq 1 3000); do
        grep -Fq "[INFO] Splash drawn" "$RUN_LOG" && break
        sleep 0.02
    done
    sleep 0.1
    printf 'stop\nscreendump %s\ncont\n' "$SCREEN_PPM"
    for _ in $(seq 1 300); do
        grep -Fq "[INFO] Kernel boot screen rendered" "$RUN_LOG" && break
        sleep 0.05
    done
    printf 'quit\n'
) | qemu-system-x86_64 \
    -machine q35 \
    -m 256M \
    -drive if=pflash,format=raw,readonly=on,file="$OVMF_CODE" \
    -drive if=pflash,format=raw,file="$OVMF_VARS" \
    -drive format=raw,file="$BUILD_DIR/akaos.img" \
    -serial file:"$RUN_LOG" \
    -monitor stdio \
    -display none \
    -no-reboot >"$BUILD_DIR/capture-monitor.log" 2>&1 || true

cp "$RUN_LOG" "$CAPTURE_LOG"
rm -f "$RUN_LOG"
grep -Fq "[INFO] Kernel boot screen rendered" "$CAPTURE_LOG"
test -s "$SCREEN_PPM"

python3 - "$SCREEN_PPM" "$SCREEN_PNG" <<'EOF'
import sys
from PIL import Image
source, target = sys.argv[1], sys.argv[2]
Image.open(source).convert("RGB").save(target)
print("saved", target)
EOF

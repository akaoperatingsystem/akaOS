#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/tools/qemu-common.sh"
BUILD_DIR="$ROOT_DIR/build"
CACHE_DIR="${AKAOS_EXT4_CACHE:-${HOME:-/tmp}/.cache/akaos}"
mkdir -p "$CACHE_DIR"
OVMF_CODE="$(find_ovmf_code)"
OVMF_VARS_SOURCE="$(find_ovmf_vars)"
OVMF_VARS="$CACHE_DIR/OVMF_VARS.onyx.fd"
rm -f "$OVMF_VARS"
prepare_ovmf_vars "$OVMF_VARS_SOURCE" "$OVMF_VARS"
DISK_IMAGE="$CACHE_DIR/akaos-onyx.img"
if [[ ! -f "$DISK_IMAGE" || "$BUILD_DIR/akaos.img" -nt "$DISK_IMAGE" ]]; then
    cp -f "$BUILD_DIR/akaos.img" "$DISK_IMAGE"
fi
RUN_LOG="$BUILD_DIR/onyx-capture.log"
SERIAL_SOCKET="$CACHE_DIR/onyx-console.sock"
SCREEN_PPM="$BUILD_DIR/akaos-desktop.ppm"
CACHE_PPM="$CACHE_DIR/akaos-desktop.ppm"
SCREEN_PNG="$BUILD_DIR/akaos-desktop.png"
rm -f "$RUN_LOG" "$SERIAL_SOCKET" "$SCREEN_PPM" "$CACHE_PPM" "$SCREEN_PNG"
: > "$RUN_LOG"

python3 - "$OVMF_CODE" "$OVMF_VARS" "$DISK_IMAGE" "$SERIAL_SOCKET" "$RUN_LOG" "$CACHE_PPM" "$SCREEN_PPM" "$SCREEN_PNG" <<'PY'
import os
import socket
import subprocess
import sys
import shutil
import threading
import time
from PIL import Image

ovmf_code, ovmf_vars, disk, serial_socket, log, ppm, out_ppm, png = sys.argv[1:9]
command = [
    "qemu-system-x86_64", "-machine", "q35", "-m", "2048M", "-smp", "2",
    "-drive", f"if=pflash,format=raw,readonly=on,file={ovmf_code}",
    "-drive", f"if=pflash,format=raw,file={ovmf_vars}",
    "-drive", f"format=raw,file.locking=off,file={disk}",
    "-serial", f"unix:{serial_socket},server=on,wait=off",
    "-monitor", "stdio", "-display", "none", "-no-reboot",
]
process = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL, text=True)
console = None
for _ in range(300):
    try:
        console = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        console.connect(serial_socket)
        break
    except OSError:
        console.close()
        console = None
        time.sleep(0.1)
if console is None:
    process.kill()
    raise SystemExit("Onyx guest console did not answer")
handle = open(log, "w", encoding="utf-8", errors="ignore")

def pump():
    while True:
        try:
            data = console.recv(4096)
        except OSError:
            return
        if not data:
            return
        handle.write(data.decode("utf-8", "ignore"))
        handle.flush()

threading.Thread(target=pump, daemon=True).start()

def contents():
    try:
        with open(log, errors="ignore") as stream:
            return stream.read()
    except OSError:
        return ""

def wait_for(marker, timeout):
    deadline = time.time() + timeout
    while time.time() < deadline:
        if marker in contents():
            return True
        if process.poll() is not None:
            return False
        time.sleep(0.05)
    return False

def send(line):
    for ch in line + "\n":
        console.sendall(ch.encode())
        time.sleep(0.025)
    time.sleep(0.8)

try:
    if not wait_for("login: starting Onyx desktop", 150):
        raise SystemExit("Onyx session did not start")
    if not wait_for("root@akaOS:", 60):
        raise SystemExit("Onyx audit shell did not become ready")
    if not wait_for("onyx-compositor started", 160):
        raise SystemExit("Onyx compositor did not finish startup")
    if not wait_for("Trusted shell client adopted", 180):
        raise SystemExit("Onyx shell client was not adopted")

    def grab_ppm(target):
        if os.path.exists(target):
            os.remove(target)
        process.stdin.write(f"screendump {target}\n")
        process.stdin.flush()
        dl = time.time() + 10
        while time.time() < dl:
            if os.path.isfile(target) and os.path.getsize(target) > 64:
                time.sleep(0.1)
                try:
                    return Image.open(target).convert("RGB")
                except Exception:
                    pass
            time.sleep(0.1)
        return None

    def color_count(img):
        if img is None:
            return 0
        c = img.getcolors(maxcolors=img.width * img.height)
        return len(c) if c is not None else img.width * img.height

    # Wait for wallpaper + MenuBar + Dock to settle before launching apps.
    baseline_bytes = None
    wallpaper_deadline = time.time() + 120
    while time.time() < wallpaper_deadline:
        probe = grab_ppm(ppm)
        if color_count(probe) >= 5000:
            time.sleep(4.0)
            probe2 = grab_ppm(ppm)
            if probe2 is not None:
                baseline_bytes = probe2.tobytes()
                break
        time.sleep(3.0)

    for cmd in (
        "/usr/bin/onyx-terminal &",
        "/usr/bin/onyx-text-editor /etc/os-release &",
        "/usr/bin/onyx-calculator &",
        "/usr/bin/onyx-settings -m appearance &",
    ):
        send(cmd)
        time.sleep(3.5)

    # Wait until launched application windows appear over baseline and finish opening (op=1.00).
    time.sleep(45)
    prev_bytes = None
    stable_count = 0
    saw_windows = False
    render_deadline = time.time() + 240
    while time.time() < render_deadline:
        probe = grab_ppm(ppm)
        if probe is not None:
            raw_bytes = probe.tobytes()
            if baseline_bytes is None:
                saw_windows = color_count(probe) >= 5000
            elif not saw_windows:
                diff_bytes = sum(1 for a, b in zip(raw_bytes[::64], baseline_bytes[::64]) if abs(a - b) > 12)
                if diff_bytes >= 500:
                    saw_windows = True
                    time.sleep(45)
                    settled = grab_ppm(ppm)
                    prev_bytes = settled.tobytes() if settled is not None else raw_bytes
                    stable_count = 0
                    time.sleep(15.0)
                    continue
            if saw_windows:
                if prev_bytes is not None and raw_bytes == prev_bytes and color_count(probe) >= 5000:
                    stable_count += 1
                    if stable_count >= 2:
                        break
                else:
                    stable_count = 0
                prev_bytes = raw_bytes
        time.sleep(15.0)

    marker_before = len(contents())
    send("ps > /tmp/onyx-ps")
    time.sleep(2.0)
    send("cat /tmp/onyx-ps")
    time.sleep(1.5)
    send("echo ONYX_PROCESS_AUDIT_DONE")
    deadline = time.time() + 60
    while time.time() < deadline:
        if any(line.strip().endswith("ONYX_PROCESS_AUDIT_DONE") and "echo " not in line
               for line in contents()[marker_before:].splitlines()):
            break
        time.sleep(0.3)
    else:
        raise SystemExit("Onyx process audit did not complete")
    ps_slice = contents()[marker_before:]
    for required_proc in ("onyx-compositor", "onyx-session", "onyx-services",
                          "onyx-filemanager", "onyx-terminal", "onyx-text-editor",
                          "onyx-calculator", "onyx-settings"):
        if required_proc not in ps_slice:
            raise SystemExit(f"{required_proc} process did not remain running")
    grab_ppm(ppm)
finally:
    try:
        process.stdin.write("quit\n")
        process.stdin.flush()
        process.wait(timeout=8)
    except (BrokenPipeError, subprocess.TimeoutExpired):
        process.kill()
    handle.close()

text = contents()
required = ("onyx-session", "onyx-compositor", "onyx-terminal",
            "onyx-text-editor", "onyx-calculator", "onyx-settings")
missing = [name for name in required if name not in text]
if missing:
    raise SystemExit("Missing live Onyx processes: " + ", ".join(missing))
for forbidden in (bytes.fromhex("6375746566697368").decode(), "onyx-computer-use", "onyx-computer-control",
                  "computer-use", "computer-control", "telemetry", "analytics"):
    if forbidden in text:
        raise SystemExit("Forbidden Onyx process or service observed: " + forbidden)
if not os.path.isfile(ppm):
    raise SystemExit("QEMU did not produce an Onyx screendump")
shutil.copy2(ppm, out_ppm)
image = Image.open(ppm).convert("RGB")
if image.width < 800 or image.height < 600:
    raise SystemExit(f"Unexpected Onyx framebuffer dimensions: {image.size}")
colors = image.getcolors(maxcolors=image.width * image.height)
if colors is None or len(colors) < 64:
    raise SystemExit("Onyx framebuffer lacks expected anti-aliased color depth")
image.save(png)
print(f"saved {png}")
print(f"Onyx process audit passed; framebuffer has {len(colors)} colors")
PY

echo "[PASS] Onyx desktop screenshot and process audit captured"

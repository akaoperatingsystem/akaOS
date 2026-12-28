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
QMP_SOCKET="$CACHE_DIR/onyx-qmp.sock"
SCREEN_PPM="$BUILD_DIR/akaos-desktop.ppm"
CACHE_PPM="$CACHE_DIR/akaos-desktop.ppm"
SCREEN_PNG="$BUILD_DIR/akaos-desktop.png"
LOGIN_PNG="$BUILD_DIR/akaos-login.png"
LOCK_PNG="$BUILD_DIR/akaos-lock.png"
rm -f "$RUN_LOG" "$SERIAL_SOCKET" "$QMP_SOCKET" "$SCREEN_PPM" "$CACHE_PPM" "$SCREEN_PNG" "$LOGIN_PNG" "$LOCK_PNG"
: > "$RUN_LOG"

python3 - "$OVMF_CODE" "$OVMF_VARS" "$DISK_IMAGE" "$SERIAL_SOCKET" "$QMP_SOCKET" "$RUN_LOG" "$CACHE_PPM" "$SCREEN_PPM" "$SCREEN_PNG" "$LOGIN_PNG" "$LOCK_PNG" <<'PY'
import json
import os
import socket
import subprocess
import sys
import shutil
import threading
import time
from PIL import Image

ovmf_code, ovmf_vars, disk, serial_socket, qmp_socket, log, ppm, out_ppm, png, login_png, lock_png = sys.argv[1:12]
command = [
    "qemu-system-x86_64", "-machine", "q35", "-m", "2048M", "-smp", "2",
    "-drive", f"if=pflash,format=raw,readonly=on,file={ovmf_code}",
    "-drive", f"if=pflash,format=raw,file={ovmf_vars}",
    "-drive", f"format=raw,file.locking=off,file={disk}",
    "-serial", f"unix:{serial_socket},server=on,wait=off",
    "-qmp", f"unix:{qmp_socket},server=on,wait=off",
    "-display", "none", "-no-reboot",
]
process = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL)

class QMPClient:
    def __init__(self, path):
        self.sock = None
        for _ in range(300):
            try:
                s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                s.connect(path)
                self.sock = s
                break
            except OSError:
                s.close()
                time.sleep(0.1)
        if self.sock is None:
            raise SystemExit("QEMU QMP socket did not answer")
        self.stream = self.sock.makefile("r", encoding="utf-8", errors="ignore")
        self.lock = threading.Lock()
        self.stream.readline()
        self.cmd("qmp_capabilities")

    def cmd(self, execute, arguments=None):
        with self.lock:
            msg = {"execute": execute}
            if arguments is not None:
                msg["arguments"] = arguments
            self.sock.sendall((json.dumps(msg) + "\n").encode("utf-8"))
            while True:
                line = self.stream.readline()
                if not line:
                    raise SystemExit("QMP connection closed")
                obj = json.loads(line)
                if "event" in obj:
                    continue
                if "error" in obj:
                    raise RuntimeError(f"QMP {execute} failed: {obj['error']}")
                return obj.get("return")

    def hmp(self, command_line):
        return self.cmd("human-monitor-command", {"command-line": command_line})

qmp = None
try:
    qmp = QMPClient(qmp_socket)
except Exception:
    process.kill()
    raise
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

def send_hmp_key(key, hold_ms=12):
    qmp.hmp(f"sendkey {key} {hold_ms}")

def move_hmp_mouse_abs(x, y):
    # Keep each relative delta <= 24 so even 10 coalesced PS/2 packets stay within 9-bit deltas without overflow (0xc0).
    for _ in range(56):
        qmp.hmp("mouse_move -24 -24")
        time.sleep(0.04)
    time.sleep(0.35)
    rx, ry = int(x), int(y)
    while rx > 0 or ry > 0:
        dx = min(rx, 24)
        dy = min(ry, 24)
        qmp.hmp(f"mouse_move {dx} {dy}")
        rx -= dx
        ry -= dy
        time.sleep(0.06)

def click_hmp_mouse(x, y):
    move_hmp_mouse_abs(x, y)
    time.sleep(1.5)
    qmp.hmp("mouse_button 1")
    time.sleep(0.15)
    qmp.hmp("mouse_button 0")

def send_hmp_text(line, press_enter=True, delay=0.07):
    mapping = {
        " ": "spc",
        "-": "minus",
        "_": "shift-minus",
        "/": "slash",
        ".": "dot",
        ">": "shift-dot",
        "&": "shift-7",
        "=": "equal",
        "+": "shift-equal",
    }
    for ch in line:
        if "a" <= ch <= "z" or "0" <= ch <= "9":
            send_hmp_key(ch)
        elif "A" <= ch <= "Z":
            send_hmp_key(f"shift-{ch.lower()}")
        elif ch in mapping:
            send_hmp_key(mapping[ch])
        else:
            raise ValueError(f"Unsupported HMP character: {ch!r}")
        time.sleep(delay)
    if press_enter:
        send_hmp_key("ret")
        time.sleep(0.25)

def wait_for_after(marker, offset, timeout):
    deadline = time.time() + timeout
    while time.time() < deadline:
        chunk = contents()[offset:]
        if any(marker in line and "echo " not in line for line in chunk.splitlines()):
            return True
        if process.poll() is not None:
            return False
        time.sleep(0.1)
    return False

try:
    if not wait_for("onyx-dm: graphical login ready", 180):
        raise SystemExit("onyx-dm did not reach graphical login screen")

    def grab_ppm(target):
        if os.path.exists(target):
            os.remove(target)
        qmp.cmd("screendump", {"filename": target})
        if os.path.isfile(target) and os.path.getsize(target) > 64:
            try:
                return Image.open(target).convert("RGB")
            except Exception:
                pass
        return None

    def color_count(img):
        if img is None:
            return 0
        c = img.getcolors(maxcolors=img.width * img.height)
        return len(c) if c is not None else img.width * img.height

    # Capture graphical Login Screen (AuthScreen + PowerBar + wallpaper).
    login_img = None
    login_deadline = time.time() + 240
    while time.time() < login_deadline:
        probe = grab_ppm(ppm)
        if color_count(probe) >= 5000:
            time.sleep(3.0)
            settled = grab_ppm(ppm)
            if settled is not None:
                login_img = settled
                break
        time.sleep(1.5)
    if login_img is None or color_count(login_img) < 64:
        raise SystemExit("Login screen did not render expected anti-aliased UI")
    login_img.save(login_png)
    print(f"saved {login_png}")

    # Verify invalid credentials are rejected cleanly before signing in.
    session_offset = len(contents())
    send_hmp_text("wrongpass")
    if not wait_for_after("onyx-dm: authentication failed for user", session_offset, 20):
        raise SystemExit("Invalid password did not trigger expected auth rejection")
    time.sleep(1.0)
    if "onyx-dm: session started" in contents()[session_offset:]:
        raise SystemExit("Invalid password unexpectedly started a user session")

    # Authenticate default user (`user` / `akaos`) through graphical AuthScreen.
    session_start_offset = len(contents())
    send_hmp_text("akaos")
    if not wait_for_after("onyx-dm: session started for user", session_start_offset, 90):
        raise SystemExit("Graphical login authentication did not start user session")
    if not wait_for_after("onyx-compositor started", session_start_offset, 180):
        raise SystemExit("Onyx compositor did not finish startup")
    if not wait_for_after("Trusted shell client adopted", session_start_offset, 600):
        raise SystemExit("Onyx shell client was not adopted")

    # Wait for wallpaper + MenuBar + Dock to settle before launching apps.
    login_bytes = login_img.tobytes()
    screen_w, screen_h = login_img.size
    baseline_bytes = None
    wallpaper_deadline = time.time() + 360
    while time.time() < wallpaper_deadline:
        probe = grab_ppm(ppm)
        if color_count(probe) >= 5000:
            diff_login = sum(1 for a, b in zip(probe.tobytes()[::64], login_bytes[::64]) if abs(a - b) > 12)
            if diff_login >= 1000:
                time.sleep(4.0)
                probe2 = grab_ppm(ppm)
                if probe2 is not None and color_count(probe2) >= 5000:
                    baseline_bytes = probe2.tobytes()
                    break
        time.sleep(3.0)

    # Let desktop background services finish initial startup before pointer interaction.
    time.sleep(8.0)

    def find_terminal_dock_center(img):
        if img is None:
            return None
        row_y = img.height - 48
        sample_ys = (img.height - 60, img.height - 54, img.height - 42, img.height - 36)
        # Only the Terminal icon is a wide dark neutral square in the left-center of the Dock.
        scan_start = img.width // 3
        scan_end = img.width // 2 + 40
        best_run = None
        cur_start = None
        for x in range(scan_start, scan_end):
            dark_hits = 0
            for y in sample_ys:
                r, g, b = img.getpixel((x, y))
                if max(r, g, b) < 115 and max(r, g, b) - min(r, g, b) < 25:
                    dark_hits += 1
            if dark_hits >= 2 and cur_start is None:
                cur_start = x
            elif dark_hits < 2 and cur_start is not None:
                if x - cur_start >= 30 and (best_run is None or (x - cur_start) > (best_run[1] - best_run[0])):
                    best_run = (cur_start, x - 1)
                cur_start = None
        if cur_start is not None and scan_end - cur_start >= 30:
            if best_run is None or (scan_end - cur_start) > (best_run[1] - best_run[0]):
                best_run = (cur_start, scan_end - 1)
        return ((best_run[0] + best_run[1]) // 2, row_y) if best_run else None

    # Open Onyx Terminal via Dock Terminal icon and wait for its window + child shell to appear.
    term_ready = False
    dock_x, dock_y = screen_w // 2 - 84, screen_h - 48
    work_box = (0, 48, screen_w, max(100, screen_h - 150))
    baseline_work = None
    if baseline_bytes is not None:
        baseline_img_full = Image.frombytes("RGB", (screen_w, screen_h), baseline_bytes)
        baseline_work = baseline_img_full.crop(work_box).tobytes()
        detected_init = find_terminal_dock_center(baseline_img_full)
        if detected_init is not None:
            dock_x, dock_y = detected_init
    print(f"[capture] initial_dock_term=({dock_x},{dock_y})", flush=True)
    for attempt in range(2):
        click_hmp_mouse(dock_x, dock_y)
        win_deadline = time.time() + 180
        shell_started = False
        window_painted = False
        while time.time() < win_deadline:
            log_text = contents()
            term_exec_pos = log_text.find("/usr/bin/onyx-terminal", session_start_offset)
            if not shell_started and term_exec_pos >= 0:
                if "[EXECVE] path=/bin/akash" in log_text[term_exec_pos:]:
                    shell_started = True
            probe = grab_ppm(ppm)
            if shell_started and probe is not None and baseline_work is not None:
                probe_work = probe.crop(work_box).tobytes()
                diff = sum(1 for a, b in zip(probe_work[::64], baseline_work[::64]) if abs(a - b) > 12)
                if diff >= 3000:
                    window_painted = True
                    break
            time.sleep(3.0)
        if window_painted:
            time.sleep(10.0)
            for ping_try in range(2):
                term_marker = len(contents())
                send_hmp_text("echo ONYX_TERM_OK > /dev/tty1")
                if wait_for_after("ONYX_TERM_OK", term_marker, 35):
                    term_ready = True
                    break
                time.sleep(8.0)
            if term_ready:
                break
    if not term_ready:
        raise SystemExit("Unable to focus onyx-terminal inside user session")

    send_hmp_text(
        "/usr/bin/onyx-calculator & /usr/bin/onyx-settings -m appearance & /usr/bin/onyx-text-editor /etc/os-release &",
        delay=0.06,
    )
    time.sleep(2.0)

    # Wait until launched application windows appear over baseline and finish opening (op=1.00).
    time.sleep(45)
    prev_bytes = None
    stable_count = 0
    saw_windows = False
    dock_x_term = screen_w // 2 - 84
    dock_y_term = screen_h - 48

    render_deadline = time.time() + 480
    while time.time() < render_deadline:
        probe = grab_ppm(ppm)
        if probe is not None:
            raw_bytes = probe.tobytes()
            detected = find_terminal_dock_center(probe)
            dock_shifted = detected is not None
            if detected is not None:
                dock_x_term, dock_y_term = detected
            tr, tg, tb = probe.getpixel((dock_x_term, dock_y_term))
            if baseline_bytes is None:
                saw_windows = color_count(probe) >= 5000
            elif not saw_windows:
                diff_bytes = sum(1 for a, b in zip(raw_bytes[::64], baseline_bytes[::64]) if abs(a - b) > 12)
                if diff_bytes >= 500:
                    saw_windows = True
                    time.sleep(30)
                    settled = grab_ppm(ppm)
                    prev_bytes = settled.tobytes() if settled is not None else raw_bytes
                    stable_count = 0
                    time.sleep(15.0)
                    continue
            if saw_windows:
                frame_diff = (sum(1 for a, b in zip(raw_bytes[::64], prev_bytes[::64]) if abs(a - b) > 12)
                              if prev_bytes is not None else 9999)
                if frame_diff < 80 and color_count(probe) >= 5000 and dock_shifted:
                    stable_count += 1
                    if stable_count >= 2:
                        break
                else:
                    stable_count = 0
                prev_bytes = raw_bytes
        time.sleep(15.0)

    # Refocus onyx-terminal (active windows launched above steal keyboard focus) before running audit.
    click_hmp_mouse(dock_x_term, dock_y_term)
    time.sleep(4.0)

    marker_before = len(contents())
    send_hmp_text("whoami > /dev/tty1", delay=0.08)
    time.sleep(1.0)
    send_hmp_text("ps > /tmp/onyx-ps", delay=0.08)
    time.sleep(2.0)
    send_hmp_text("cat /tmp/onyx-ps > /dev/tty1", delay=0.08)
    time.sleep(1.5)
    send_hmp_text("echo ONYX_PROCESS_AUDIT_DONE > /dev/tty1", delay=0.08)
    if not wait_for_after("ONYX_PROCESS_AUDIT_DONE", marker_before, 60):
        raise SystemExit("Onyx process audit did not complete")
    ps_slice = contents()[marker_before:]
    if not any(line.strip() == "user" for line in ps_slice.splitlines()):
        raise SystemExit("Desktop session is not running as user (uid=1000)")
    for required_proc in ("onyx-compositor", "onyx-session", "onyx-services",
                          "onyx-filemanager", "onyx-terminal", "onyx-text-editor",
                          "onyx-calculator", "onyx-settings"):
        if required_proc not in ps_slice:
            raise SystemExit(f"{required_proc} process did not remain running")
    time.sleep(2.5)
    desktop_img = grab_ppm(ppm)
    if desktop_img is None or color_count(desktop_img) < 64:
        raise SystemExit("QEMU did not produce expected Onyx desktop screenshot")
    shutil.copy2(ppm, out_ppm)
    desktop_img.save(png)

    # Lock screen via Control+Command+Q (Ctrl+Alt_L+Q under Command convention), capture lock UI, reject wrong password, then unlock with `akaos`.
    lock_ppm = ppm.replace(".ppm", "-lock.ppm")
    lock_offset = len(contents())
    send_hmp_key("ctrl-alt-q", 30)
    if not wait_for_after("Session state Locked", lock_offset, 60):
        raise SystemExit("Control+Command+Q did not lock session")
    time.sleep(2.5)
    lock_img = None
    lock_deadline = time.time() + 60
    while time.time() < lock_deadline:
        probe = grab_ppm(lock_ppm)
        if color_count(probe) >= 5000:
            time.sleep(1.5)
            settled = grab_ppm(lock_ppm)
            if settled is not None:
                lock_img = settled
                break
        time.sleep(1.0)
    if lock_img is None or color_count(lock_img) < 5000:
        raise SystemExit("Lock screen did not render expected anti-aliased UI")
    lock_img.save(lock_png)
    print(f"saved {lock_png}")

    lock_probe = len(contents())
    send_hmp_text("wronglock")
    if not wait_for_after("exit status 1", lock_probe, 45):
        raise SystemExit("Wrong password did not invoke/reject auth helper")
    if wait_for_after("SHOULD_NOT_RUN", lock_probe, 0.5):
        raise SystemExit("Wrong password unlocked the Lock Screen")
    time.sleep(24.0)
    lock_probe2 = len(contents())
    send_hmp_text("echo SHOULD_NOT_RUN > /dev/tty1")
    if wait_for_after("SHOULD_NOT_RUN", lock_probe2, 4):
        raise SystemExit("Lock screen leaked input to shell after failed password")
    if not wait_for_after("exit status 1", lock_probe2, 45):
        raise SystemExit("Second wrong lock password did not invoke/reject auth helper")
    time.sleep(20.0)

    unlock_offset = len(contents())
    send_hmp_text("akaos")
    if not wait_for_after("Session state Active", unlock_offset, 60):
        raise SystemExit("Lock screen unlock with akaos did not return session to Active")
    time.sleep(2.0)
    unlock_marker = len(contents())
    send_hmp_text("echo ONYX_UNLOCKED > /dev/tty1", delay=0.08)
    if not wait_for_after("ONYX_UNLOCKED", unlock_marker, 45):
        raise SystemExit("Lock screen unlock did not restore input focus to terminal")

    # End session cleanly and confirm onyx-dm returns to the graphical Login Screen.
    logout_marker = len(contents())
    send_hmp_text("pkill onyx-session", delay=0.08)
    if not wait_for_after("onyx-dm: session ended for user", logout_marker, 60):
        raise SystemExit("onyx-dm did not record session exit")
    if not wait_for_after("onyx-dm: graphical login ready", logout_marker, 180):
        raise SystemExit("onyx-dm did not return to graphical login screen after logout")
finally:
    try:
        if qmp is not None:
            qmp.cmd("quit")
        process.wait(timeout=8)
    except Exception:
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
print(f"Onyx login/lock/logout and process audit passed; framebuffer has {len(colors)} colors")
PY

echo "[PASS] Onyx login, desktop screenshot, lock screen, logout, and process audit verified"

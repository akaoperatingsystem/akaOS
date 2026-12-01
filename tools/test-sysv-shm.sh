#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
RUN_LOG="$BUILD_DIR/sysv-shm-test.log"

if [[ "${AKAOS_TEST_SKIP_BUILD:-0}" != 1 ]]; then
    "$ROOT_DIR/build.sh" --arch x86_64 --firmware bios --disk-type iso \
        --desktop none --software minimal >/dev/null
fi
: > "$RUN_LOG"

python3 - "$ROOT_DIR" "$RUN_LOG" <<'PY'
import subprocess
import sys
import time
from pathlib import Path

root, log_name = sys.argv[1:3]
log = Path(log_name)
qemu = subprocess.Popen([
    "qemu-system-x86_64", "-machine", "q35", "-smp", "2", "-m", "256M",
    "-cdrom", f"{root}/build/akaos.iso", "-boot", "d",
    "-serial", f"file:{log}", "-monitor", "stdio",
    "-display", "none", "-no-reboot",
], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL,
   stderr=subprocess.DEVNULL, text=True)

def content():
    return log.read_text(errors="ignore")

def log_tail():
    text = content()
    return text[-6000:] if text else "(no serial output)"

def wait_for(marker, timeout=90):
    deadline = time.time() + timeout
    while time.time() < deadline:
        text = content()
        if marker in text:
            return
        if "System V shared memory test failed" in text:
            raise RuntimeError(f"guest regression failed:\n{log_tail()}")
        if qemu.poll() is not None:
            raise RuntimeError(
                f"QEMU exited before {marker!r}:\n{log_tail()}")
        time.sleep(0.05)
    raise RuntimeError(
        f"timed out waiting for {marker!r}:\n{log_tail()}")

def send_text(text):
    for char in text:
        if char == " ":
            key = "spc"
        elif char == "-":
            key = "minus"
        elif char == "/":
            key = "slash"
        elif char == ".":
            key = "dot"
        elif char.isalnum():
            key = char
        else:
            raise RuntimeError(f"unsupported key: {char!r}")
        qemu.stdin.write(f"sendkey {key} 5\n")
    qemu.stdin.write("sendkey ret 5\n")
    qemu.stdin.flush()

try:
    wait_for("[INFO] akaOS shell active")
    time.sleep(0.4)
    send_text("root")
    wait_for("Password:")
    send_text("root")
    wait_for("root@akaOS:")
    send_text("hello --sysv-shm-test")
    wait_for("[PASS] System V shared memory sizes, permissions, atomic RMID/remap, first-touch sharing, fork/exec/exit cleanup verified")
finally:
    if qemu.poll() is None:
        qemu.stdin.write("quit\n")
        qemu.stdin.flush()
    qemu.wait(timeout=10)

if "System V shared memory test failed" in content():
    raise RuntimeError(f"System V shared-memory regression failed:\n{log_tail()}")
print("[PASS] System V shared-memory QEMU regression completed")
PY

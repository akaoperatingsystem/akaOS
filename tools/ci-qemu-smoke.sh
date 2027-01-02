#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT_DIR/tools/qemu-common.sh"

MODE=""
ISO_PATH=""
FIRMWARE="both"
BACKEND="virtio"
ARCH=""
OUT_DIR="$ROOT_DIR/build/ci-smoke"
TIMEOUT_SECS=180

usage() {
    cat <<'EOF'
Usage: ./tools/ci-qemu-smoke.sh --mode MODE [options]

Modes:
  iso-boot      Boot an ISO under --firmware uefi|bios|both (serial + panic check)
  console-iso   Boot a console ISO and verify login prompt with zero fatal errors
  smp4          Boot x86_64 console ISO or image under -smp 4
  audio         Run bounded headless audio check via AKAOS_AUDIO_WAV (virtio|hda|ac97|none)
  arch          Boot direct-kernel or ISO target for x86_32|aarch64|arm32|riscv64|riscv32

Options:
  --iso PATH            ISO image path
  --firmware MODE       uefi | bios | both (default: both)
  --backend NAME        virtio | hda | ac97 | none (default: virtio)
  --arch NAME           Architecture name for --mode arch
  --out-dir DIR         Log/report output directory (default: build/ci-smoke)
  --timeout SEC         Per-boot timeout in seconds (default: 180)
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --mode) MODE="${2:-}"; shift 2 ;;
        --iso) ISO_PATH="${2:-}"; shift 2 ;;
        --firmware) FIRMWARE="${2:-}"; shift 2 ;;
        --backend) BACKEND="${2:-}"; shift 2 ;;
        --arch) ARCH="${2:-}"; shift 2 ;;
        --out-dir) OUT_DIR="${2:-}"; shift 2 ;;
        --timeout) TIMEOUT_SECS="${2:-}"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
done

mkdir -p "$OUT_DIR"

accel_args=()
if [[ -r /dev/kvm && -w /dev/kvm ]]; then
    accel_args=(-enable-kvm -cpu host)
else
    accel_args=(-accel tcg)
fi

check_no_panic() {
    local log="$1"
    local label="$2"
    if grep -qE 'KERNEL PANIC|DOUBLE FAULT|TRIPLE FAULT|\[FAULT-REJECT\]|BUG:' "$log"; then
        echo "[FAIL] ${label}: fatal kernel marker found in ${log}" >&2
        tail -n 40 "$log" >&2 || true
        exit 1
    fi
}

run_iso_once() {
    local iso="$1"
    local fw="$2"
    local label="$3"
    local smp="${4:-2}"
    local serial="$OUT_DIR/${label}.serial.log"
    local tmp_dir
    tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/akaos-ci-iso.XXXXXX")"
    local tmp_storage="$tmp_dir/data.img"
    init_virtio_test_disk "$tmp_storage"

    local -a cmd=(
        timeout "${TIMEOUT_SECS}s" qemu-system-x86_64
        -machine q35 -m 512M -smp "$smp"
        "${accel_args[@]}"
        -cdrom "$iso" -boot d
        -drive "if=none,format=raw,file=$tmp_storage,id=akaos-storage"
        -device "virtio-blk-pci,drive=akaos-storage"
        -display none -serial "file:$serial" -monitor none -no-reboot
    )
    if [[ "$fw" == "uefi" ]]; then
        local ovmf_code ovmf_vars_src ovmf_vars
        ovmf_code="$(find_ovmf_code)"
        ovmf_vars_src="$(find_ovmf_vars)"
        ovmf_vars="$tmp_dir/OVMF_VARS.fd"
        cp -f "$ovmf_vars_src" "$ovmf_vars"
        cmd+=(
            -drive "if=pflash,format=raw,readonly=on,file=$ovmf_code"
            -drive "if=pflash,format=raw,file=$ovmf_vars"
        )
    fi

    echo "[SMOKE] Booting ${label} (fw=${fw}, smp=${smp}, accel=${accel_args[*]})"
    set +e
    "${cmd[@]}" &
    local qpid=$!
    local deadline=$((SECONDS + TIMEOUT_SECS))
    local booted=0
    while (( SECONDS < deadline )); do
        if ! kill -0 "$qpid" 2>/dev/null; then
            break
        fi
        if [[ -s "$serial" ]] && grep -qE 'login:|aka-audiod: ready|onyx-dm|XSCore virtual memory active' "$serial"; then
            if grep -qE 'login:|aka-audiod: ready|onyx-dm' "$serial"; then
                booted=1
                break
            fi
        fi
        sleep 2
    done
    if kill -0 "$qpid" 2>/dev/null; then
        kill "$qpid" 2>/dev/null || true
        wait "$qpid" 2>/dev/null || true
    else
        wait "$qpid" 2>/dev/null || true
    fi
    set -e
    rm -rf "$tmp_dir"

    if [[ ! -s "$serial" ]]; then
        echo "[FAIL] ${label}: empty serial log" >&2
        exit 1
    fi
    check_no_panic "$serial" "$label"
    if [[ "$booted" -ne 1 ]]; then
        echo "[FAIL] ${label}: did not reach login/desktop readiness within ${TIMEOUT_SECS}s" >&2
        tail -n 40 "$serial" >&2 || true
        exit 1
    fi
    if [[ "$fw" == "uefi" ]]; then
        grep -Fq "UEFI" "$serial" || { echo "[FAIL] ${label}: missing UEFI boot marker" >&2; exit 1; }
    else
        grep -Fq "Multiboot2" "$serial" || { echo "[FAIL] ${label}: missing BIOS Multiboot2 marker" >&2; exit 1; }
    fi
    local splash_leak_marker="Starting ""XSCore"
    if grep -Fq "$splash_leak_marker" "$serial"; then
        echo "[WARN] ${label}: saw '${splash_leak_marker}' in serial log" >&2
    fi
    echo "[PASS] ${label}"
}

run_audio_check() {
    local backend="$1"
    local iso="$ISO_PATH"
    local report="$OUT_DIR/audio-${backend}.txt"
    local serial="$OUT_DIR/audio-${backend}.serial.log"
    local tmp_dir
    tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/akaos-ci-audio.XXXXXX")"
    local wav="$tmp_dir/capture.wav"
    local storage="$tmp_dir/data.img"
    init_virtio_test_disk "$storage"

    python3 - "$iso" "$backend" "$wav" "$storage" "$serial" "$report" "$TIMEOUT_SECS" "${accel_args[@]}" <<'PY'
import math
import os
import socket
import struct
import subprocess
import sys
import tempfile
import time
import wave
from pathlib import Path

iso, backend, wav_path, storage, serial_path, report_path, timeout_s = sys.argv[1:8]
accel = sys.argv[8:]
timeout_s = int(timeout_s)

# Find OVMF firmware dynamically if present.
ovmf_code = ovmf_vars = None
for c, v in (
    ("/usr/share/OVMF/OVMF_CODE_4M.fd", "/usr/share/OVMF/OVMF_VARS_4M.fd"),
    ("/usr/share/OVMF/OVMF_CODE.fd", "/usr/share/OVMF/OVMF_VARS.fd"),
    ("/usr/share/edk2/x64/OVMF_CODE.4m.fd", "/usr/share/edk2/x64/OVMF_VARS.4m.fd"),
    ("/usr/share/edk2/ovmf/OVMF_CODE_4M.fd", "/usr/share/edk2/ovmf/OVMF_VARS_4M.fd"),
):
    if os.path.isfile(c) and os.path.isfile(v):
        ovmf_code, ovmf_vars = c, v
        break

tmp_dir = Path(wav_path).parent
cmd = [
    "qemu-system-x86_64",
    "-machine", "q35", "-m", "512M", "-smp", "2",
    *accel,
    "-cdrom", iso, "-boot", "d",
    "-drive", f"if=none,format=raw,file={storage},id=akaos-storage",
    "-device", "virtio-blk-pci,drive=akaos-storage",
    "-display", "none",
    "-serial", f"file:{serial_path}",
    "-monitor", "none",
    "-no-reboot",
]
if ovmf_code and ovmf_vars:
    vars_copy = str(tmp_dir / "OVMF_VARS.fd")
    Path(vars_copy).write_bytes(Path(ovmf_vars).read_bytes())
    cmd += [
        "-drive", f"if=pflash,format=raw,readonly=on,file={ovmf_code}",
        "-drive", f"if=pflash,format=raw,file={vars_copy}",
    ]

if backend != "none":
    audiodev = f"wav,id=snd0,path={wav_path},out.frequency=48000,out.channels=2,out.format=s16"
    cmd += ["-audiodev", audiodev]
    if backend == "virtio":
        cmd += ["-device", "virtio-sound-pci,audiodev=snd0"]
    elif backend == "hda":
        cmd += ["-device", "ich9-intel-hda,debug=1", "-device", "hda-duplex,audiodev=snd0"]
    elif backend == "ac97":
        cmd += ["-device", "AC97,audiodev=snd0"]
    else:
        raise SystemExit(f"Unsupported backend: {backend}")

# Replace serial file with PTY/pipe? Use stdio for deterministic interactive commands while logging to serial_path.
cmd[cmd.index(f"file:{serial_path}")] = "stdio"
ser_fp = open(serial_path, "wb")
proc = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=ser_fp, stderr=subprocess.STDOUT)

def read_serial():
    return Path(serial_path).read_bytes().decode("utf-8", errors="replace")

def wait_for(needle, deadline):
    while time.monotonic() < deadline:
        if proc.poll() is not None:
            return False
        if needle in read_serial():
            return True
        time.sleep(0.3)
    return False

def send_line(text):
    assert proc.stdin is not None
    proc.stdin.write((text + "\n").encode("ascii"))
    proc.stdin.flush()

try:
    start = time.monotonic()
    deadline = start + timeout_s
    if not wait_for("login:", deadline):
        raise SystemExit(f"[FAIL] audio-{backend}: timed out waiting for login prompt")
    send_line("root")
    time.sleep(0.8)
    send_line("root")
    time.sleep(1.5)
    if backend == "none":
        send_line("akavol; echo __AUDIO_DO''NE__")
        if not wait_for("__AUDIO_DONE__", deadline):
            raise SystemExit(f"[FAIL] audio-none: command timed out")
        text = read_serial()
        if "No Output Device" not in text and "device=none" not in text:
            raise SystemExit("[FAIL] audio-none: missing no-device fallback message")
        report = "backend=none\nstatus=PASS\nresult=silent-fallback-verified\n"
    else:
        send_line("akavol; akavol 100; audio-test --duration 1200 --sweep; sleep 2; echo __AUDIO_DO''NE__")
        if not wait_for("__AUDIO_DONE__", deadline):
            raise SystemExit(f"[FAIL] audio-{backend}: command timed out")
        time.sleep(3.5)
        send_line("poweroff")
        try:
            proc.wait(timeout=15)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()
        wav_exists = os.path.isfile(wav_path)
        wav_size = os.path.getsize(wav_path) if wav_exists else -1
        if not wav_exists or wav_size <= 44:
            print(read_serial()[-1500:], file=sys.stderr)
            raise SystemExit(f"[FAIL] audio-{backend}: WAV output missing or empty (exists={wav_exists}, size={wav_size})")
        with wave.open(wav_path, "rb") as wf:
            ch = wf.getnchannels()
            sw = wf.getsampwidth()
            sr = wf.getframerate()
            nf = wf.getnframes()
            raw = wf.readframes(nf)
        if ch != 2 or sw != 2 or nf == 0:
            raise SystemExit(f"[FAIL] audio-{backend}: unexpected WAV format ch={ch} sw={sw} nf={nf}")
        samples = struct.unpack(f"<{nf * ch}h", raw)
        l_vals = [samples[i] / 32768.0 for i in range(0, len(samples), 2)]
        r_vals = [samples[i] / 32768.0 for i in range(1, len(samples), 2)]
        l_rms = math.sqrt(sum(v * v for v in l_vals) / len(l_vals))
        r_rms = math.sqrt(sum(v * v for v in r_vals) / len(r_vals))
        if l_rms < 0.01 or r_rms < 0.01:
            raise SystemExit(f"[FAIL] audio-{backend}: RMS too low (L={l_rms:.5f}, R={r_rms:.5f})")
        # Estimate dominant frequency around 440 Hz on active samples via Goertzel/DFT.
        mono = [(l + r) * 0.5 for l, r in zip(l_vals, r_vals)]
        active = [x for x in mono if abs(x) > 0.005]
        win = active[: min(len(active), sr)]
        best_freq, best_mag = 0.0, 0.0
        for f in range(200, 901, 4):
            w = 2.0 * math.pi * f / sr
            c, s = math.cos(w), math.sin(w)
            re_v = im_v = 0.0
            for idx in range(0, len(win), 4):
                x = win[idx]
                ang = w * idx
                re_v += x * math.cos(ang)
                im_v -= x * math.sin(ang)
            mag = re_v * re_v + im_v * im_v
            if mag > best_mag:
                best_mag = mag
                best_freq = float(f)
        if not (400.0 <= best_freq <= 480.0):
            raise SystemExit(f"[FAIL] audio-{backend}: dominant freq {best_freq:.1f} Hz outside 400..480 Hz")
        report = (
            f"backend={backend}\n"
            f"status=PASS\n"
            f"sample_rate={sr}\n"
            f"channels={ch}\n"
            f"frames={nf}\n"
            f"duration_s={nf / sr:.3f}\n"
            f"l_rms={l_rms:.5f}\n"
            f"r_rms={r_rms:.5f}\n"
            f"dominant_freq_hz={best_freq:.1f}\n"
        )
    Path(report_path).write_text(report, encoding="utf-8")
    print(f"[PASS] audio-{backend}:\n{report.strip()}")
finally:
    if proc.poll() is None:
        proc.kill()
        proc.wait()
    ser_fp.close()
    if os.path.exists(wav_path):
        os.remove(wav_path)
PY
    rm -rf "$tmp_dir"
    check_no_panic "$serial" "audio-${backend}"
}

run_arch_boot() {
    local a="$1"
    local serial="$OUT_DIR/arch-${a}.serial.log"
    local tmp_dir
    tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/akaos-ci-arch.XXXXXX")"
    local storage="$tmp_dir/data.img"
    init_virtio_test_disk "$storage"

    local -a cmd=()
    case "$a" in
        x86_32)
            local iso="$ROOT_DIR/build/akaos32.iso"
            [[ -f "$iso" ]] || { echo "[FAIL] Missing $iso" >&2; exit 1; }
            cmd=(timeout "${TIMEOUT_SECS}s" qemu-system-i386 -M pc -m 128M "${accel_args[@]}"
                -cdrom "$iso" -boot d
                -drive "format=raw,file=$storage,if=ide,index=0,media=disk"
                -display none -serial "file:$serial" -monitor none -no-reboot)
            ;;
        aarch64)
            cmd=(timeout "${TIMEOUT_SECS}s" qemu-system-aarch64 -M virt -cpu cortex-a57 -m 128M
                -kernel "$ROOT_DIR/build/XSCORE_AARCH64.ELF"
                -drive "if=none,format=raw,file=$storage,id=akaos-storage"
                -device "virtio-blk-device,drive=akaos-storage"
                -display none -serial "file:$serial" -monitor none)
            ;;
        arm32)
            cmd=(timeout "${TIMEOUT_SECS}s" qemu-system-arm -M "virt,highmem=off" -cpu cortex-a7 -m 128M
                -kernel "$ROOT_DIR/build/XSCORE_ARM32.ELF"
                -drive "if=none,format=raw,file=$storage,id=akaos-storage"
                -device "virtio-blk-device,drive=akaos-storage"
                -display none -serial "file:$serial" -monitor none)
            ;;
        riscv64)
            cmd=(timeout "${TIMEOUT_SECS}s" qemu-system-riscv64 -M virt -m 128M
                -kernel "$ROOT_DIR/build/XSCORE_RISCV64.ELF"
                -drive "if=none,format=raw,file=$storage,id=akaos-storage"
                -device "virtio-blk-device,drive=akaos-storage"
                -display none -serial "file:$serial" -monitor none)
            ;;
        riscv32)
            cmd=(timeout "${TIMEOUT_SECS}s" qemu-system-riscv32 -M virt -m 128M
                -kernel "$ROOT_DIR/build/XSCORE_RISCV32.ELF"
                -drive "if=none,format=raw,file=$storage,id=akaos-storage"
                -device "virtio-blk-device,drive=akaos-storage"
                -display none -serial "file:$serial" -monitor none)
            ;;
        *) echo "Unsupported --arch for QEMU boot: $a" >&2; exit 2 ;;
    esac

    echo "[SMOKE] Booting ${a}"
    set +e
    "${cmd[@]}" &
    local qpid=$!
    local deadline=$((SECONDS + TIMEOUT_SECS))
    local ok=0
    while (( SECONDS < deadline )); do
        if ! kill -0 "$qpid" 2>/dev/null; then
            break
        fi
        if [[ -s "$serial" ]] && grep -qE 'login:|XSCore.*ready|Created isolated user process|\[ OK \]' "$serial"; then
            ok=1
            break
        fi
        sleep 2
    done
    if kill -0 "$qpid" 2>/dev/null; then
        kill "$qpid" 2>/dev/null || true
        wait "$qpid" 2>/dev/null || true
    else
        wait "$qpid" 2>/dev/null || true
    fi
    set -e
    rm -rf "$tmp_dir"
    [[ -s "$serial" ]] || { echo "[FAIL] arch-${a}: empty serial log" >&2; exit 1; }
    check_no_panic "$serial" "arch-${a}"
    if [[ "$ok" -ne 1 ]]; then
        echo "[FAIL] arch-${a}: did not reach expected boot marker" >&2
        tail -n 30 "$serial" >&2 || true
        exit 1
    fi
    echo "[PASS] arch-${a} boot-tested"
}

case "$MODE" in
    iso-boot)
        [[ -n "$ISO_PATH" && -f "$ISO_PATH" ]] || { echo "--iso must point to an existing ISO" >&2; exit 2; }
        case "$FIRMWARE" in
            uefi) run_iso_once "$ISO_PATH" uefi "iso-uefi" 2 ;;
            bios) run_iso_once "$ISO_PATH" bios "iso-bios" 2 ;;
            both)
                run_iso_once "$ISO_PATH" uefi "hybrid-uefi" 2
                run_iso_once "$ISO_PATH" bios "hybrid-bios" 2
                ;;
            *) echo "Invalid --firmware: $FIRMWARE" >&2; exit 2 ;;
        esac
        ;;
    console-iso)
        [[ -n "$ISO_PATH" && -f "$ISO_PATH" ]] || { echo "--iso must point to an existing ISO" >&2; exit 2; }
        run_iso_once "$ISO_PATH" uefi "console-uefi" 2
        grep -Fq "login:" "$OUT_DIR/console-uefi.serial.log" || { echo "[FAIL] console-iso missing TTY login prompt" >&2; exit 1; }
        ;;
    smp4)
        [[ -n "$ISO_PATH" && -f "$ISO_PATH" ]] || { echo "--iso must point to an existing ISO" >&2; exit 2; }
        run_iso_once "$ISO_PATH" uefi "smp4-uefi" 4
        ;;
    audio)
        [[ -n "$ISO_PATH" && -f "$ISO_PATH" ]] || { echo "--iso must point to an existing ISO" >&2; exit 2; }
        run_audio_check "$BACKEND"
        ;;
    arch)
        [[ -n "$ARCH" ]] || { echo "--arch is required for --mode arch" >&2; exit 2; }
        run_arch_boot "$ARCH"
        ;;
    *)
        echo "Unknown or missing --mode: $MODE" >&2
        usage >&2
        exit 2
        ;;
esac

#!/usr/bin/env bash
set -Eeuo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ARCHIVE="${1:-$ROOT_DIR/build/initramfs.img}"
python3 - "$ARCHIVE" <<'PY'
import struct
import sys
from pathlib import Path

path = Path(sys.argv[1])
data = path.read_bytes()
if len(data) < 24:
    raise SystemExit("initramfs archive is too short")
magic, version, count, total = struct.unpack_from("<8sIIQ", data)
if magic != b"AKAOSRAM" or version != 1 or total != len(data):
    raise SystemExit("invalid initramfs archive")
for index in range(count):
    raw = struct.unpack_from("<128sIIQQ", data, 24 + index * 152)[0]
    name = raw.split(b"\0", 1)[0].decode("utf-8").lower()
    forbidden = ("/bin/lumen", "/bin/xserver", "/bin/terminal", "/bin/hellodesktop",
                 "/bin/wayland", "/bin/display-protocols", "/usr/bin/cutefish",
                 "/usr/bin/onyx", "/lib/libwayland", "/usr/lib/libwayland",
                 "/usr/local/lib/libwayland", "/lib/libqt6", "/usr/lib/libqt6",
                 "/usr/local/lib/libqt6", "/lib/libskia", "/usr/lib/libskia",
                 "/usr/share/cutefish", "/usr/share/onyx")
    if any(name.startswith(prefix) for prefix in forbidden):
        raise SystemExit(f"console image contains forbidden desktop artifact: {name}")
print(f"console isolation passed: {count} entries, no Onyx/Skia/Wayland/Qt artifacts")
PY

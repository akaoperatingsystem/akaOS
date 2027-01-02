#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
OUT_DIR="$BUILD_DIR/release"
VARIANT="all"
SKIP_UPSTREAM=0
MANIFESTS_ONLY=0
CI_RUN_ID="${GITHUB_RUN_ID:-local}"

usage() {
    cat <<'EOF'
Usage: ./tools/build-release-isos.sh [options]

Options:
  --out-dir DIR              Output directory (default: build/release)
  --variant NAME             all | onyx-hybrid | onyx-uefi | onyx-bios |
                             console-hybrid | non-x86
  --skip-upstream-refresh    Pass AKAOS_SKIP_UPSTREAM_REFRESH=1 to build.sh
  --manifests-only           Only generate SHA256SUMS.txt and build-manifest.json
                             from artifacts already in --out-dir
  --ci-run-id ID             CI run identifier recorded in build-manifest.json
  -h, --help                 Show this help
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --out-dir)
            [[ $# -ge 2 ]] || { echo "--out-dir requires a directory" >&2; exit 2; }
            OUT_DIR="$2"
            shift 2
            ;;
        --variant)
            [[ $# -ge 2 ]] || { echo "--variant requires a name" >&2; exit 2; }
            VARIANT="$2"
            shift 2
            ;;
        --skip-upstream-refresh)
            SKIP_UPSTREAM=1
            shift
            ;;
        --manifests-only)
            MANIFESTS_ONLY=1
            shift
            ;;
        --ci-run-id)
            [[ $# -ge 2 ]] || { echo "--ci-run-id requires a value" >&2; exit 2; }
            CI_RUN_ID="$2"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

case "$VARIANT" in
    all|onyx-hybrid|onyx-uefi|onyx-bios|console-hybrid|non-x86) ;;
    *) echo "Unsupported --variant: $VARIANT" >&2; exit 2 ;;
esac

AKAOS_VER="$(sed -n 's/^#define AKAOS_VERSION_STRING "\([^"]*\)"/\1/p' "$ROOT_DIR/sdk/include/akaos/version.h")"
XSCORE_VER="$(sed -n 's/^#define XSCORE_VERSION_STRING "\([^"]*\)"/\1/p' "$ROOT_DIR/sdk/include/akaos/version.h")"
if [[ -z "$AKAOS_VER" || -z "$XSCORE_VER" ]]; then
    echo "Failed to parse version strings from sdk/include/akaos/version.h" >&2
    exit 1
fi

mkdir -p "$OUT_DIR"
FLAGS_TSV="$OUT_DIR/.artifact-flags.tsv"
if [[ "$MANIFESTS_ONLY" -eq 0 && ! -f "$FLAGS_TSV" ]]; then
    : > "$FLAGS_TSV"
fi

record_artifact() {
    local filename="$1"
    local flags="$2"
    if [[ -f "$FLAGS_TSV" ]]; then
        awk -F'\t' -v name="$filename" '$1 != name' "$FLAGS_TSV" > "$FLAGS_TSV.tmp" || true
        mv "$FLAGS_TSV.tmp" "$FLAGS_TSV"
    fi
    printf '%s\t%s\n' "$filename" "$flags" >> "$FLAGS_TSV"
}

run_build() {
    if [[ "$SKIP_UPSTREAM" -eq 1 ]]; then
        AKAOS_SKIP_UPSTREAM_REFRESH=1 bash "$ROOT_DIR/build.sh" "$@"
    else
        bash "$ROOT_DIR/build.sh" "$@"
    fi
}

build_iso_variant() {
    local name="$1"
    local desktop="$2"
    local session="$3"
    local fw="$4"
    local out_name="akaOS-${AKAOS_VER}-x86_64-${name}.iso"
    local flags="--arch x86_64 --desktop ${desktop} --session-mode ${session} --firmware ${fw} --disk-type iso --boot-mode both"
    echo "[RELEASE] Building ${out_name} (${flags})"
    run_build --arch x86_64 --desktop "$desktop" --session-mode "$session" --firmware "$fw" --disk-type iso --boot-mode both
    cp -f "$BUILD_DIR/akaos.iso" "$OUT_DIR/$out_name"
    bash "$ROOT_DIR/tools/verify-repo-hygiene.sh" --rootfs "$OUT_DIR/$out_name" --firmware "$fw" --boot-mode both --desktop "$desktop"
    if [[ "$desktop" == "none" ]]; then
        bash "$ROOT_DIR/tools/test-console-isolation.sh" "$BUILD_DIR/initramfs.img"
    fi
    record_artifact "$out_name" "$flags"
}

build_non_x86() {
    echo "[RELEASE] Building x86_32 console hybrid ISO"
    run_build --arch x86_32 --desktop none --session-mode console --firmware both --disk-type iso --boot-mode both
    local x32_iso="akaOS-${AKAOS_VER}-x86_32-console-hybrid.iso"
    cp -f "$BUILD_DIR/akaos32.iso" "$OUT_DIR/$x32_iso"
    record_artifact "$x32_iso" "--arch x86_32 --desktop none --session-mode console --firmware both --disk-type iso --boot-mode both"

    local entry arch elf out_name
    for entry in "aarch64:XSCORE_AARCH64.ELF" "arm32:XSCORE_ARM32.ELF" "riscv64:XSCORE_RISCV64.ELF" "riscv32:XSCORE_RISCV32.ELF"; do
        arch="${entry%%:*}"
        elf="${entry#*:}"
        echo "[RELEASE] Building ${arch} direct-kernel console image"
        run_build --arch "$arch" --desktop none --session-mode console
        out_name="akaOS-${AKAOS_VER}-${arch}-console.elf.xz"
        xz -9 -c "$BUILD_DIR/$elf" > "$OUT_DIR/$out_name"
        record_artifact "$out_name" "--arch ${arch} --desktop none --session-mode console (xz compressed direct-kernel ELF)"
    done
}

if [[ "$MANIFESTS_ONLY" -eq 0 ]]; then
    case "$VARIANT" in
        all)
            build_iso_variant "onyx-hybrid" "onyx" "desktop" "both"
            SKIP_UPSTREAM=1
            build_iso_variant "onyx-uefi" "onyx" "desktop" "uefi"
            build_iso_variant "onyx-bios" "onyx" "desktop" "bios"
            build_iso_variant "console-hybrid" "none" "console" "both"
            build_non_x86
            ;;
        onyx-hybrid)
            build_iso_variant "onyx-hybrid" "onyx" "desktop" "both"
            ;;
        onyx-uefi)
            build_iso_variant "onyx-uefi" "onyx" "desktop" "uefi"
            ;;
        onyx-bios)
            build_iso_variant "onyx-bios" "onyx" "desktop" "bios"
            ;;
        console-hybrid)
            build_iso_variant "console-hybrid" "none" "console" "both"
            ;;
        non-x86)
            build_non_x86
            ;;
    esac
fi

echo "[RELEASE] Writing SHA256SUMS.txt and build-manifest.json"
(
    cd "$OUT_DIR"
    shopt -s nullglob
    files=(*.iso *.xz *.img)
    if [[ ${#files[@]} -eq 0 ]]; then
        echo "No release artifacts found in $OUT_DIR" >&2
        exit 1
    fi
    mapfile -t sorted_files < <(printf '%s\n' "${files[@]}" | LC_ALL=C sort)
    sha256sum "${sorted_files[@]}" > SHA256SUMS.txt
)

python3 - "$ROOT_DIR" "$OUT_DIR" "$AKAOS_VER" "$XSCORE_VER" "$CI_RUN_ID" "$FLAGS_TSV" <<'PY'
import datetime
import hashlib
import json
import subprocess
import sys
from pathlib import Path

root = Path(sys.argv[1])
out_dir = Path(sys.argv[2])
akaos_ver = sys.argv[3]
xscore_ver = sys.argv[4]
ci_run_id = sys.argv[5]
flags_tsv = Path(sys.argv[6])


def cmd_out(args):
    res = subprocess.run(args, cwd=str(root), stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, check=False)
    if res.returncode != 0:
        return "unknown"
    return res.stdout.strip().splitlines()[0] if res.stdout.strip() else "unknown"


git_sha = cmd_out(["git", "rev-parse", "HEAD"])
lock_url = "unknown"
lock_rev = "unknown"
lock_path = root / "config/onyx-sources.lock"
if lock_path.is_file():
    for raw in lock_path.read_text(encoding="utf-8", errors="replace").splitlines():
        parts = raw.strip().split()
        if len(parts) >= 3 and parts[0] == "onyx":
            lock_rev, lock_url = parts[1], parts[2]
            break

flags_map = {}
if flags_tsv.is_file():
    for raw in flags_tsv.read_text(encoding="utf-8", errors="replace").splitlines():
        if "\t" in raw:
            k, v = raw.split("\t", 1)
            flags_map[k] = v

artifacts = []
for p in sorted(out_dir.iterdir(), key=lambda x: x.name):
    if not p.is_file() or p.suffix not in (".iso", ".xz", ".img"):
        continue
    h = hashlib.sha256()
    with p.open("rb") as fp:
        while True:
            chunk = fp.read(4 * 1024 * 1024)
            if not chunk:
                break
            h.update(chunk)
    artifacts.append({
        "filename": p.name,
        "size_bytes": p.stat().st_size,
        "sha256": h.hexdigest(),
        "build_flags": flags_map.get(p.name, "unspecified"),
    })

manifest = {
    "akaos_version": akaos_ver,
    "xscore_version": xscore_ver,
    "git_commit": git_sha,
    "onyx_source": {
        "repository": lock_url,
        "commit": lock_rev,
    },
    "toolchains": {
        "clang": cmd_out(["clang", "--version"]),
        "ld_lld": cmd_out(["ld.lld", "--version"]),
        "qemu_x86_64": cmd_out(["qemu-system-x86_64", "--version"]),
    },
    "ci_run_id": ci_run_id,
    "built_at_utc": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "artifacts": artifacts,
}
(out_dir / "build-manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
PY

echo "[DONE] Release artifacts ready in $OUT_DIR"

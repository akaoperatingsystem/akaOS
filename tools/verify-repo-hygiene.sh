#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

REPO_DIR="$ROOT_DIR"
ROOTFS_PATH=""
EXPECT_TAG=""
FIRMWARE=""
BOOT_MODE=""
DESKTOP=""
INITRAMFS_PATH=""

usage() {
    cat <<'EOF'
Usage: ./tools/verify-repo-hygiene.sh [options]

Options:
  --repo DIR            Repository root to scan (default: repo root)
  --expect-tag TAG      Require AKAOS_VERSION_STRING to match TAG (leading 'v' stripped)
  --rootfs PATH         Also scan a staged rootfs directory or bootable .iso image
  --firmware MODE       With --rootfs: verify strict firmware isolation (uefi|bios|both)
  --boot-mode MODE      With --rootfs: verify boot menu entries (splash|text|both)
  --desktop MODE        With --rootfs/--initramfs: verify desktop isolation (onyx|none)
  --initramfs PATH      Optional AKAOSRAM initramfs archive to check when --desktop none
  -h, --help            Show this help
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --repo)
            [[ $# -ge 2 ]] || { echo "--repo requires a directory" >&2; exit 2; }
            REPO_DIR="$2"
            shift 2
            ;;
        --expect-tag)
            [[ $# -ge 2 ]] || { echo "--expect-tag requires a tag" >&2; exit 2; }
            EXPECT_TAG="$2"
            shift 2
            ;;
        --rootfs)
            [[ $# -ge 2 ]] || { echo "--rootfs requires a directory or ISO path" >&2; exit 2; }
            ROOTFS_PATH="$2"
            shift 2
            ;;
        --firmware)
            [[ $# -ge 2 ]] || { echo "--firmware requires uefi, bios, or both" >&2; exit 2; }
            FIRMWARE="$2"
            shift 2
            ;;
        --boot-mode)
            [[ $# -ge 2 ]] || { echo "--boot-mode requires splash, text, or both" >&2; exit 2; }
            BOOT_MODE="$2"
            shift 2
            ;;
        --desktop)
            [[ $# -ge 2 ]] || { echo "--desktop requires onyx or none" >&2; exit 2; }
            DESKTOP="$2"
            shift 2
            ;;
        --initramfs)
            [[ $# -ge 2 ]] || { echo "--initramfs requires a path" >&2; exit 2; }
            INITRAMFS_PATH="$2"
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

case "$FIRMWARE" in ""|uefi|bios|both) ;; *) echo "Invalid --firmware: $FIRMWARE" >&2; exit 2 ;; esac
case "$BOOT_MODE" in ""|splash|text|both) ;; *) echo "Invalid --boot-mode: $BOOT_MODE" >&2; exit 2 ;; esac
case "$DESKTOP" in ""|onyx|none) ;; *) echo "Invalid --desktop: $DESKTOP" >&2; exit 2 ;; esac

PYTHON_BIN=""
for cand in python3 python; do
    if command -v "$cand" >/dev/null 2>&1 && "$cand" -c "import sys" >/dev/null 2>&1; then
        PYTHON_BIN="$cand"
        break
    fi
done
if [[ -z "$PYTHON_BIN" ]]; then
    echo "Missing working python3/python interpreter" >&2
    exit 2
fi

"$PYTHON_BIN" - "$REPO_DIR" "$EXPECT_TAG" "$ROOTFS_PATH" "$FIRMWARE" "$BOOT_MODE" "$DESKTOP" "$INITRAMFS_PATH" <<'PY'
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

repo_dir = Path(sys.argv[1]).resolve()
expect_tag = sys.argv[2]
rootfs_arg = sys.argv[3]
firmware = sys.argv[4]
boot_mode = sys.argv[5]
desktop = sys.argv[6]
initramfs_arg = sys.argv[7]

errors = []


def err(msg):
    errors.append(msg)


# Build legacy brand patterns dynamically so this file stays free of literal matches.
LEGACY_BRAND = bytes.fromhex("6375746566697368").decode("ascii")
LEGACY_COMP_USE = LEGACY_BRAND + "-computer-use"
LEGACY_HELLO_D = "hello" + "desktop"
LEGACY_HELLO_S = "hello" + "system"
STARTING_XSCORE = "Starting " + "XSCore"

BRAND_RULES = [
    ("legacy-brand", re.compile(re.escape(LEGACY_BRAND), re.IGNORECASE)),
    ("legacy-computer-use", re.compile(re.escape(LEGACY_COMP_USE), re.IGNORECASE)),
    ("legacy-hello-desktop", re.compile(re.escape(LEGACY_HELLO_D), re.IGNORECASE)),
    ("legacy-hello-system", re.compile(re.escape(LEGACY_HELLO_S), re.IGNORECASE)),
    ("boot-text-leak", re.compile(re.escape(STARTING_XSCORE), re.IGNORECASE)),
]

WIN_USERS_RE = re.compile(r"[A-Za-z]:\\Users\\", re.IGNORECASE)
SYSDRIVE_RE = re.compile(r"%SystemDrive%", re.IGNORECASE)
WSL_MOUNT_RE = re.compile(r"/mnt/c/", re.IGNORECASE)
PRIVKEY_RE = re.compile(r"BEGIN [A-Z0-9 ]*PRIVATE KEY")
TOKEN_RE = re.compile(
    r"(ghp_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,}|AKIA[0-9A-Z]{16}|sk-[A-Za-z0-9]{32,})"
)

SELF_SKIP = {
    "tools/verify-repo-hygiene.sh",
    "tools/test-onyx-sources.sh",
}
EXPECTED_ONYX_COMPONENTS = sorted([
    "onyx-toolkit", "onyx-framework", "onyx-core", "onyx-compositor",
    "filemanager", "icons", "wallpapers", "settings",
    "terminal", "text-editor", "calculator", "calendar",
    "system-monitor", "video-player", "preview", "qt-plugins",
])
BINARY_EXTS = {
    ".png", ".jpg", ".jpeg", ".gif", ".ico", ".bmp", ".webp", ".heif", ".jxl",
    ".ttf", ".otf", ".woff", ".woff2", ".pdf", ".mp4", ".mkv", ".webm",
    ".wav", ".mp3", ".ogg", ".flac", ".mo", ".qm", ".gz", ".xz", ".zst",
    ".zip", ".tar", ".so", ".a", ".o", ".elf", ".efi", ".bin",
}
FORBIDDEN_TRACKED_EXTS = (".wav", ".iso", ".img", ".vdi", ".qcow2", ".log", ".tmp", ".bak")
TEMP_NAME_RE = re.compile(r"^temp.*\.txt$", re.IGNORECASE)
DEP_TARBALL_RE = re.compile(r"(?:skia|pdfium|zig-x86_64-linux|libghostty-vt).*\.(?:tar\.(?:gz|xz|zst)|zip)$", re.IGNORECASE)


def git_run(args, cwd):
    return subprocess.run(
        ["git", *args],
        cwd=str(cwd),
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=False,
    )


def scan_text_line_rules(rel, text, is_repo=True):
    for lineno, line in enumerate(text.splitlines(), 1):
        for rule_name, rx in BRAND_RULES:
            if rx.search(line):
                if is_repo and rule_name == "legacy-brand" and rel == "THIRD_PARTY_NOTICES.md":
                    continue
                err(f"[{rule_name}] {rel}:{lineno}: forbidden string matched")
        if WIN_USERS_RE.search(line):
            err(f"[host-path] {rel}:{lineno}: leaked Windows user path")
        if SYSDRIVE_RE.search(line) and not (is_repo and rel == ".gitignore"):
            err(f"[host-path] {rel}:{lineno}: leaked %SystemDrive% reference")
        if is_repo and WSL_MOUNT_RE.search(line):
            if not (rel == "build.sh" and "Program Files/Oracle/VirtualBox/VBoxManage.exe" in line):
                err(f"[host-path] {rel}:{lineno}: leaked /mnt/c/ host path")
        if PRIVKEY_RE.search(line):
            err(f"[secret] {rel}:{lineno}: private key header detected")
        if TOKEN_RE.search(line):
            err(f"[secret] {rel}:{lineno}: token-like credential detected")


def check_repo(root):
    if not (root / ".git").exists():
        err(f"[git] {root} is not a git repository")
        return

    # 1. AI/ must never be tracked.
    res = git_run(["ls-files", "--", "AI/"], root)
    if res.returncode == 0 and res.stdout.strip():
        for p in res.stdout.splitlines():
            err(f"[privacy] tracked AI/ file: {p}")

    # 2. Submodule / nested gitlink check.
    stage = git_run(["ls-files", "--stage"], root)
    if stage.returncode != 0:
        err(f"[git] git ls-files --stage failed: {stage.stderr.strip()}")
        return
    tracked_files = []
    for line in stage.stdout.splitlines():
        if not line:
            continue
        meta, path = line.split("\t", 1)
        mode = meta.split()[0]
        if mode == "160000":
            err(f"[gitlink] forbidden 160000 submodule/gitlink tracked: {path}")
            continue
        tracked_files.append(path)

    # 3. Check for nested .git directories/files (fast: ask git for untracked nested repos, skip build/ and third_party/).
    for cur_dir, dirs, files in os.walk(root):
        rel_dir = Path(cur_dir).relative_to(root)
        if rel_dir.parts and rel_dir.parts[0] in ("build", ".git"):
            dirs[:] = []
            continue
        if "third_party" in rel_dir.parts:
            dirs[:] = []
            continue
        if rel_dir.parts and ".git" in dirs:
            err(f"[nested-git] {(rel_dir / '.git').as_posix()}")
        if rel_dir.parts and ".git" in files:
            err(f"[nested-git] {(rel_dir / '.git').as_posix()}")
        dirs[:] = [d for d in dirs if d not in (".git", "third_party", "icons") and not (not rel_dir.parts and d == "build")]

    # 4. Forbidden tracked artifact filenames.
    for rel in tracked_files:
        name = os.path.basename(rel)
        lower_rel = rel.lower()
        if lower_rel.startswith("ai/"):
            err(f"[privacy] tracked AI/ path: {rel}")
        if lower_rel.endswith(FORBIDDEN_TRACKED_EXTS):
            err(f"[artifact] forbidden tracked build/capture/temp artifact: {rel}")
        if TEMP_NAME_RE.match(name):
            err(f"[artifact] forbidden tracked temp file: {rel}")
        if DEP_TARBALL_RE.search(name):
            err(f"[artifact] forbidden tracked dependency tarball: {rel}")

    # 4b. Fast content scan across all tracked text files via two combined git grep passes.
    pathspecs = ["--", ".", ":(exclude)tools/verify-repo-hygiene.sh", ":(exclude)tools/test-onyx-sources.sh"]
    icase_rules = [
        *[(name, rx) for name, rx in BRAND_RULES],
        ("host-path-win", WIN_USERS_RE),
        ("host-path-sysdrive", SYSDRIVE_RE),
        ("host-path-wsl", WSL_MOUNT_RE),
    ]
    cs_rules = [
        ("secret-privkey", PRIVKEY_RE),
        ("secret-token", TOKEN_RE),
    ]
    for is_icase, rule_list in ((True, icase_rules), (False, cs_rules)):
        combined = "|".join(f"({rx.pattern})" for _, rx in rule_list)
        args = ["grep", "-nIE"]
        if is_icase:
            args.append("-i")
        args.append(combined)
        args.extend(pathspecs)
        res = git_run(args, root)
        if res.returncode not in (0, 1):
            err(f"[git-grep] scan failed: {res.stderr.strip()}")
            continue
        for hit in res.stdout.splitlines():
            parts = hit.split(":", 2)
            if len(parts) < 3:
                continue
            rel, lineno, content = parts[0], parts[1], parts[2]
            for rule_name, rx in rule_list:
                if not rx.search(content):
                    continue
                if rule_name == "legacy-brand" and rel == "THIRD_PARTY_NOTICES.md":
                    continue
                if rule_name == "host-path-sysdrive" and rel == ".gitignore":
                    continue
                if rule_name == "host-path-wsl" and rel == "build.sh" and "Program Files/Oracle/VirtualBox/VBoxManage.exe" in content:
                    continue
                err(f"[{rule_name}] {rel}:{lineno}: forbidden string matched")

    # 5. Dual version sync check.
    version_h = root / "sdk/include/akaos/version.h"
    if not version_h.is_file():
        err("[version] missing sdk/include/akaos/version.h")
    else:
        vh_text = version_h.read_text(encoding="utf-8", errors="replace")
        defs = dict(re.findall(r'^#define\s+(AKAOS_VERSION|AKAOS_VERSION_STRING|XSCORE_VERSION|XSCORE_VERSION_STRING)\s+"([^"]+)"', vh_text, re.MULTILINE))
        for key in ("AKAOS_VERSION", "AKAOS_VERSION_STRING", "XSCORE_VERSION", "XSCORE_VERSION_STRING"):
            if key not in defs:
                err(f"[version] missing #define {key} in sdk/include/akaos/version.h")
        if defs.get("AKAOS_VERSION") != defs.get("AKAOS_VERSION_STRING"):
            err("[version] AKAOS_VERSION != AKAOS_VERSION_STRING in version.h")
        if defs.get("XSCORE_VERSION") != defs.get("XSCORE_VERSION_STRING"):
            err("[version] XSCORE_VERSION != XSCORE_VERSION_STRING in version.h")
        av = defs.get("AKAOS_VERSION_STRING", "")
        xv = defs.get("XSCORE_VERSION_STRING", "")
        if av and xv:
            if expect_tag:
                normalized_tag = expect_tag.lstrip("v")
                if normalized_tag != av:
                    err(f"[version] tag '{expect_tag}' does not match AKAOS_VERSION_STRING '{av}'")
            for rel, patterns in (
                ("README.md", [f"akaOS-v{av}-", f"XSCore-v{xv}-"]),
                ("PROGRESS.md", [f"akaOS-v{av}-", f"XSCore-v{xv}-"]),
                ("userspace/etc/os-release", [f'VERSION_ID="{av}"', f'BUILD_ID="{av}"', f'PRETTY_NAME="akaOS {av} (XSCore {xv})"']),
            ):
                p = root / rel
                if not p.is_file():
                    err(f"[version] missing {rel}")
                    continue
                content = p.read_text(encoding="utf-8", errors="replace")
                for pat in patterns:
                    if pat not in content:
                        err(f"[version] {rel} missing expected version token: {pat}")
            for util in (
                "userspace/bin/akash/main.c",
                "userspace/bin/uname/main.c",
                "userspace/bin/akafetch/main.c",
                "userspace/bin/sysmon/main.c",
            ):
                p = root / util
                if p.is_file():
                    u_text = p.read_text(encoding="utf-8", errors="replace")
                    if "AKAOS_VERSION" not in u_text:
                        err(f"[version] {util} does not reference AKAOS_VERSION macro")

    # 6. Public Onyx source lock & fetcher check.
    lock = root / "config/onyx-sources.lock"
    fetcher = root / "tools/fetch-onyx-sources.sh"
    if not lock.is_file():
        err("[onyx-source] missing config/onyx-sources.lock")
    else:
        onyx_url = ""
        onyx_sha = ""
        comps = []
        for raw_line in lock.read_text(encoding="utf-8", errors="replace").splitlines():
            line = raw_line.strip()
            if not line or line.startswith("#"):
                continue
            parts = line.split()
            if parts[0] == "onyx" and len(parts) >= 3:
                onyx_sha, onyx_url = parts[1], parts[2]
            elif parts[0] == "component" and len(parts) >= 2:
                comps.append(parts[1])
        if not onyx_url.startswith("https://github.com/akaoperatingsystem/"):
            err(f"[onyx-source] non-public or unexpected Onyx URL in lock: {onyx_url!r}")
        if not re.fullmatch(r"[0-9a-f]{40}", onyx_sha):
            err(f"[onyx-source] invalid commit SHA in lock: {onyx_sha!r}")
        if sorted(comps) != EXPECTED_ONYX_COMPONENTS:
            err(f"[onyx-source] component mismatch in lock: got {sorted(comps)}")
        if LEGACY_BRAND in lock.read_text(encoding="utf-8", errors="replace").lower():
            err("[onyx-source] legacy upstream reference in config/onyx-sources.lock")
    if fetcher.is_file():
        f_text = fetcher.read_text(encoding="utf-8", errors="replace")
        for needle, label in (
            (LEGACY_BRAND, "legacy upstream reference"),
            ("/mnt/c/", "hardcoded WSL host path"),
            ("git@github.com:", "SSH private repo URL"),
        ):
            if needle.lower() in f_text.lower():
                err(f"[onyx-source] {label} in tools/fetch-onyx-sources.sh")


def check_initramfs_archive(archive_path, desk):
    if desk != "none":
        return
    data = archive_path.read_bytes()
    if len(data) < 24:
        err(f"[initramfs] archive too short: {archive_path}")
        return
    magic, version, count, total = struct.unpack_from("<8sIIQ", data)
    if magic != b"AKAOSRAM" or version != 1 or total != len(data):
        err(f"[initramfs] invalid AKAOSRAM archive header: {archive_path}")
        return
    forbidden = (
        "/bin/lumen", "/bin/xserver", "/bin/terminal",
        "/bin/wayland", "/bin/display-protocols",
        "/usr/bin/onyx", "/bin/onyx-dm", "/usr/bin/onyx-dm",
        "/lib/libwayland", "/usr/lib/libwayland", "/usr/local/lib/libwayland",
        "/lib/libqt6", "/usr/lib/libqt6", "/usr/local/lib/libqt6",
        "/lib/libskia", "/usr/lib/libskia",
        "/usr/share/onyx", "/usr/share/icons/onyx",
    )
    for idx in range(count):
        raw = struct.unpack_from("<128sIIQQ", data, 24 + idx * 152)[0]
        name = raw.split(b"\0", 1)[0].decode("utf-8", errors="replace").lower()
        if any(name.startswith(p) for p in forbidden):
            err(f"[console-isolation] forbidden desktop artifact in initramfs: {name}")


def scan_binary_bytes(rel, data):
    for rule_name, rx in BRAND_RULES:
        rx_b = re.compile(rx.pattern.encode("ascii"), re.IGNORECASE)
        if rx_b.search(data):
            err(f"[rootfs-{rule_name}] {rel}: forbidden string matched inside staged file")
    for label, rx_b in (
        ("host-path", re.compile(rb"[A-Za-z]:\\Users\\", re.IGNORECASE)),
        ("host-path", re.compile(rb"%SystemDrive%", re.IGNORECASE)),
        ("secret", re.compile(rb"BEGIN [A-Z0-9 ]*PRIVATE KEY")),
    ):
        if rx_b.search(data):
            err(f"[rootfs-{label}] {rel}: forbidden leak pattern matched")


def check_rootfs(target_path):
    target = Path(target_path).resolve()
    if not target.exists():
        err(f"[rootfs] missing path: {target}")
        return

    tmp_dir = None
    scan_dir = target
    try:
        if target.is_file() and target.suffix.lower() == ".iso":
            tmp_dir = Path(tempfile.mkdtemp(prefix="akaos-iso-scan-"))
            scan_dir = tmp_dir
            res = subprocess.run(
                ["xorriso", "-osirrox", "on", "-indev", str(target), "-extract", "/", str(scan_dir)],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                check=False,
            )
            if res.returncode != 0:
                err(f"[rootfs] xorriso extract failed for {target}: {res.stderr.strip()}")
                return

        rel_paths = set()
        for cur_dir, dirs, files in os.walk(scan_dir):
            for d in dirs:
                rel_d = (Path(cur_dir) / d).relative_to(scan_dir).as_posix()
                rel_paths.add(rel_d)
                if d == "AI" or d.lower() == "ai":
                    # Only flag top-level /AI directory to avoid false positives.
                    if rel_d.lower() == "ai":
                        err(f"[rootfs-privacy] forbidden AI/ directory in image: {rel_d}")
            for f in files:
                full_f = Path(cur_dir) / f
                rel_f = full_f.relative_to(scan_dir).as_posix()
                rel_paths.add(rel_f)
                lower_f = f.lower()
                if lower_f.endswith((".wav", ".log", ".tmp", ".bak")) or TEMP_NAME_RE.match(f):
                    err(f"[rootfs-artifact] forbidden artifact in staged image: {rel_f}")
                if LEGACY_BRAND in rel_f.lower() or LEGACY_HELLO_D in rel_f.lower():
                    err(f"[rootfs-brand] forbidden filename in staged image: {rel_f}")
                if full_f.is_file() and not full_f.is_symlink():
                    size = full_f.stat().st_size
                    # Avoid reading huge ISO blobs in full if >256 MiB; read in overlapping chunks.
                    if size <= 128 * 1024 * 1024:
                        scan_binary_bytes(rel_f, full_f.read_bytes())
                    else:
                        with full_f.open("rb") as fp:
                            prev = b""
                            while True:
                                chunk = fp.read(4 * 1024 * 1024)
                                if not chunk:
                                    break
                                scan_binary_bytes(rel_f, prev + chunk)
                                prev = chunk[-256:]

        # Strict firmware separation assertions.
        has_efi = any(p.lower().startswith("efi/") or p.lower() == "efi" or p.lower() == "boot/akaos-efi.img" for p in rel_paths)
        has_bios_grub = any(p.lower() == "boot/grub/grub.cfg" or p.lower().startswith("boot/grub/") for p in rel_paths)
        has_bios_kernel = any(p.lower() == "boot/xscore.elf" for p in rel_paths)
        if firmware == "uefi":
            if not has_efi:
                err("[firmware-uefi] missing UEFI payload (EFI/ or boot/akaos-efi.img)")
            if has_bios_grub or has_bios_kernel:
                err("[firmware-uefi] unexpected Legacy BIOS payload present in UEFI-only image")
        elif firmware == "bios":
            if not (has_bios_grub and has_bios_kernel):
                err("[firmware-bios] missing Legacy BIOS payload (boot/grub/grub.cfg or boot/XSCORE.ELF)")
            if has_efi:
                err("[firmware-bios] unexpected UEFI payload (EFI/ or boot/akaos-efi.img) present in BIOS-only image")
        elif firmware == "both":
            if not has_efi:
                err("[firmware-both] missing UEFI payload in hybrid image")
            if not (has_bios_grub and has_bios_kernel):
                err("[firmware-both] missing Legacy BIOS payload in hybrid image")

        # Boot-mode both check on grub.cfg.
        grub_cfg = scan_dir / "boot/grub/grub.cfg"
        if boot_mode == "both" and grub_cfg.is_file():
            cfg_text = grub_cfg.read_text(encoding="utf-8", errors="replace")
            if "splash" not in cfg_text or "verbose" not in cfg_text:
                err("[boot-mode] boot/grub/grub.cfg missing mutually exclusive splash/verbose entries")
    finally:
        if tmp_dir is not None and tmp_dir.exists():
            shutil.rmtree(tmp_dir, ignore_errors=True)


if rootfs_arg:
    check_rootfs(rootfs_arg)
else:
    check_repo(repo_dir)

if initramfs_arg:
    check_initramfs_archive(Path(initramfs_arg), desktop)

if errors:
    for line in errors:
        print(f"FAIL: {line}", file=sys.stderr)
    print(f"[FAIL] repo hygiene scan found {len(errors)} violation(s)", file=sys.stderr)
    raise SystemExit(1)

mode_label = f"rootfs={rootfs_arg}" if rootfs_arg else f"repo={repo_dir}"
print(f"[PASS] hygiene verification passed ({mode_label})")
PY

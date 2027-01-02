#!/usr/bin/env python3
"""Generate categorized GitHub Release notes strictly from Git history (never AI/)."""
import argparse
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

CATEGORIES = [
    ("Kernel", re.compile(r"\b(kernel|xscore|sched|smp|mmap|futex|syscall|vfs|acpi|pci|tlb|thread)\b", re.I)),
    ("Onyx Desktop", re.compile(r"\b(onyx|compositor|dock|menubar|settings|greeter|login|qt|wayland|skia)\b", re.I)),
    ("Audio", re.compile(r"\b(audio|sound|virtio[-_]?snd|hda|ac97|audiod|akavol|akaplay|chime)\b", re.I)),
    ("Firmware/Boot", re.compile(r"\b(uefi|bios|ovmf|grub|iso|splash|boot[-_ ]?mode|firmware|multiboot)\b", re.I)),
    ("Security", re.compile(r"\b(sec|hardening|kaslr|seccomp|relro|pie|sanitiz|audit|privacy|leak|cve|vuln)\b", re.I)),
    ("CI/Tools", re.compile(r"\b(ci|workflow|action|release|hygiene|build\.sh|run\.sh|tools|docs|readme|bump)\b", re.I)),
]


def read_versions():
    vh = (ROOT / "sdk/include/akaos/version.h").read_text(encoding="utf-8", errors="replace")
    aka = re.search(r'^#define\s+AKAOS_VERSION_STRING\s+"([^"]+)"', vh, re.M)
    xsc = re.search(r'^#define\s+XSCORE_VERSION_STRING\s+"([^"]+)"', vh, re.M)
    return (aka.group(1) if aka else "0.0.0", xsc.group(1) if xsc else "0.0.0")


def git_out(args):
    res = subprocess.run(["git", *args], cwd=str(ROOT), stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, check=False)
    return res.stdout.strip() if res.returncode == 0 else ""


def main():
    parser = argparse.ArgumentParser(description="Generate akaOS release notes from git log")
    parser.add_argument("--tag", default="")
    parser.add_argument("--prev-tag", default="")
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()

    aka_ver, xsc_ver = read_versions()
    tag = args.tag or f"v{aka_ver}"

    prev_tag = args.prev_tag
    if not prev_tag:
        prev_tag = git_out(["describe", "--tags", "--abbrev=0", f"{tag}^"]) if git_out(["rev-parse", "--verify", f"{tag}^"]) else git_out(["describe", "--tags", "--abbrev=0"])

    if prev_tag and prev_tag != tag:
        range_spec = f"{prev_tag}..HEAD"
        raw_log = git_out(["log", "--no-merges", "--pretty=format:%h %s", range_spec])
    else:
        raw_log = git_out(["log", "--no-merges", "-n", "25", "--pretty=format:%h %s"])

    buckets = {name: [] for name, _ in CATEGORIES}
    buckets["Other"] = []

    for line in raw_log.splitlines():
        line = line.strip()
        if not line:
            continue
        matched = False
        for name, rx in CATEGORIES:
            if rx.search(line):
                buckets[name].append(line)
                matched = True
                break
        if not matched:
            buckets["Other"].append(line)

    lines = [
        f"# akaOS {tag} (XSCore v{xsc_ver})",
        "",
        "## Quick Download",
        "",
        f"For most users, download **`akaOS-{aka_ver}-x86_64-onyx-hybrid.iso`** first — a single bootable image supporting both **UEFI** and **Legacy BIOS** with the Onyx Desktop.",
        "",
        f"| Image | Purpose |",
        f"| :--- | :--- |",
        f"| `akaOS-{aka_ver}-x86_64-onyx-hybrid.iso` | Primary download (Onyx Desktop, UEFI + Legacy BIOS, Splash + Text boot menu) |",
        f"| `akaOS-{aka_ver}-x86_64-onyx-uefi.iso` | UEFI-only Onyx Desktop (no Legacy BIOS GRUB artifacts) |",
        f"| `akaOS-{aka_ver}-x86_64-onyx-bios.iso` | Legacy BIOS-only Onyx Desktop (no UEFI/ESP artifacts) |",
        f"| `akaOS-{aka_ver}-x86_64-console-hybrid.iso` | Lightweight headless TTY console image (no Onyx/Qt/Wayland) |",
        f"| `SHA256SUMS.txt` | SHA-256 checksums for every image/archive |",
        f"| `build-manifest.json` | Commit SHA, versions, build flags, Onyx lock revision, toolchain versions |",
        "",
        "## Verify Checksums",
        "",
        "```sh",
        "sha256sum -c SHA256SUMS.txt",
        "```",
        "",
        "## Launch in QEMU",
        "",
        "```sh",
        "# UEFI (OVMF) with VirtIO-Sound",
        f"qemu-system-x86_64 -machine q35 -m 2G -smp 2 -device virtio-gpu-pci -device virtio-keyboard-pci \\",
        f"  -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd \\",
        f"  -cdrom akaOS-{aka_ver}-x86_64-onyx-hybrid.iso -boot d \\",
        f"  -audiodev pa,id=snd0 -device virtio-sound-pci,audiodev=snd0",
        "",
        "# Legacy BIOS with Intel HDA or AC97",
        f"qemu-system-x86_64 -machine pc -m 2G -smp 2 -vga std \\",
        f"  -cdrom akaOS-{aka_ver}-x86_64-onyx-hybrid.iso -boot d \\",
        f"  -audiodev pa,id=snd0 -device ich9-intel-hda -device hda-duplex,audiodev=snd0",
        f"# (or replace HDA with: -device AC97,audiodev=snd0)",
        "```",
        "",
        "## VirtualBox, VMware & USB Notes",
        "",
        "- **VirtualBox / VMware**: Create a 64-bit Other/Linux guest with 2 GB RAM, 2+ vCPUs, attach `akaOS-{0}-x86_64-onyx-hybrid.iso` to the optical drive, and enable ICH9/HDA or AC97 audio.".format(aka_ver),
        "- **Real Hardware (USB)**: Write the hybrid ISO directly (e.g., `dd` or Rufus in DD mode). Unsigned UEFI images generally require **Secure Boot disabled** in firmware settings.",
        "",
        "## Changes",
        "",
    ]

    for name in [c[0] for c in CATEGORIES] + ["Other"]:
        entries = buckets[name]
        if not entries:
            continue
        lines.append(f"### {name}")
        for e in entries:
            lines.append(f"- {e}")
        lines.append("")

    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text("\n".join(lines).rstrip() + "\n", encoding="utf-8")
    print(f"[DONE] Wrote release notes to {args.out}")


if __name__ == "__main__":
    raise SystemExit(main())

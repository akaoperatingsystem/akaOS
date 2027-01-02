
<p align="center">
  <h1 align="center">akaOS</h1>
  <p align="center"><strong>Independent Unix-like Operating System</strong></p>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/akaOS-v0.9.33-blue.svg" alt="akaOS Version">
  <img src="https://img.shields.io/badge/XSCore-v0.8.33-green.svg" alt="XSCore Version">
  <a href="https://github.com/akaoperatingsystem/akaOS/actions/workflows/ci.yml"><img src="https://github.com/akaoperatingsystem/akaOS/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/akaoperatingsystem/akaOS/actions/workflows/release.yml"><img src="https://github.com/akaoperatingsystem/akaOS/actions/workflows/release.yml/badge.svg" alt="Release"></a>
  <a href="https://github.com/akaoperatingsystem/akaOS/actions/workflows/nightly.yml"><img src="https://github.com/akaoperatingsystem/akaOS/actions/workflows/nightly.yml/badge.svg" alt="Nightly"></a>
  <img src="https://img.shields.io/badge/License-BSD--3--Clause-blue.svg" alt="License">
  <img src="https://img.shields.io/github/stars/akaoperatingsystem/akaOS?style=social" alt="GitHub Stars">
</p>

---

## Table of Contents
1. [Overview](#-overview)
2. [Key Subsystems](#-key-subsystems)
3. [Architecture Matrix](#-architecture-matrix)
4. [Footprint Metrics](#-footprint-metrics)
5. [Quick Start](#-quick-start)
6. [Contributing](#-contributing)

---

## Overview
**akaOS** is an independent, original Unix-like operating system engineered from the hardware up around the **XSCore** kernel.

akaOS runs entirely on its own microkernel, freestanding C runtime library (libc), dynamic ELF linker (`ld-akaos`), native display server, compositors (`onyx-compositor`, `lumen`), and userspace utilities. It is **not** Linux; it does not embed the Linux kernel, and does not depend on Linux at runtime.

---

## Key Subsystems

| Subsystem | Core Features |
| :--- | :--- |
| **XSCore Kernel** | Modular preemptive microkernel, 4-level paging, kernel threads, COW demand paging. |
| **Security** | Boot-time KASLR, Seccomp-BPF syscall filtering, fine-grained POSIX Capabilities. |
| **Storage** | Native drivers for NVMe, AHCI/SATA, ATA, FDC; persistent akaFS overlay. |
| **Graphics** | DRM/KMS engine, VirtIO-GPU acceleration, hardened Onyx Wayland desktop (Skia/Qt6) and Lumen compositor. |
| **Audio** | Kernel PCM HAL (`audio_device_t`), VirtIO-Sound / Intel HDA / AC97 DMA drivers, `aka-audiod` mixer daemon, `libaka_audio`, CLI tools (`akavol`, `akaplay`, `audio-test`), and Onyx Sound UI. |
| **Network** | VirtIO-Net driver, TCP/UDP BSD sockets, ARP/IPv4 packet routing. |
| **Self-Hosting** | Native `make`, GNU Binutils, and native C compiler drivers (`cc`, `gcc`). |

---

## Downloads (Prebuilt Release ISOs)

Download ready-to-boot images from **[GitHub Releases](https://github.com/akaoperatingsystem/akaOS/releases)**:

- **`akaOS-<ver>-x86_64-onyx-hybrid.iso`** — *recommended primary download* (Onyx Desktop, boots on both UEFI and Legacy BIOS, includes Splash/Text boot menu)
- **`akaOS-<ver>-x86_64-onyx-uefi.iso`** — UEFI-only Onyx Desktop (no Legacy BIOS GRUB artifacts)
- **`akaOS-<ver>-x86_64-onyx-bios.iso`** — Legacy BIOS-only Onyx Desktop (no UEFI/ESP artifacts)
- **`akaOS-<ver>-x86_64-console-hybrid.iso`** — lightweight TTY-only console image (zero Onyx/Qt/Wayland binaries)
- **`SHA256SUMS.txt`** & **`build-manifest.json`** — checksums (`sha256sum -c SHA256SUMS.txt`), commit SHA, versions, Onyx lock revision, and toolchain provenance

Unsigned UEFI images generally require **Secure Boot disabled** in real-hardware firmware settings.

---

## Architecture Matrix

| Architecture | Kernel Image | Firmware Hand-off | Storage Media | Desktop Support | CI Verification |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **x86-64** | `XSCORE.ELF` | UEFI / BIOS | FAT32 / ISO | `--desktop onyx` & Console | Build-checked + Boot-tested (UEFI/BIOS/Audio/SMP-4) |
| **x86-32** | `XSCORE32.ELF` | UEFI / BIOS | FAT32 / ISO | Console only | Build-checked + QEMU smoke |
| **AArch64** | `XSCORE_AARCH64.ELF` | Direct (`virt`) | VirtIO | Console only | Build-checked + QEMU smoke |
| **ARM32** | `XSCORE_ARM32.ELF` | Direct (`virt`) | VirtIO | Console only | Build-checked + QEMU smoke |
| **RISC-V64**| `XSCORE_RISCV64.ELF`| Direct (`virt`) | VirtIO | Console only | Build-checked + QEMU smoke |
| **RISC-V32**| `XSCORE_RISCV32.ELF`| Direct (`virt`) | VirtIO | Console only | Build-checked + QEMU smoke |

Non-x86 targets reject `--firmware bios` explicitly (no Legacy PC BIOS on ARM/RISC-V).

---

## Quick Start

### Boot a Prebuilt ISO in QEMU / VMs

```sh
# Verify downloaded checksums
sha256sum -c SHA256SUMS.txt

# UEFI (OVMF) with VirtIO-Sound
qemu-system-x86_64 -machine q35 -m 2G -smp 2 -device virtio-gpu-pci -device virtio-keyboard-pci \
  -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd \
  -cdrom akaOS-0.9.33-x86_64-onyx-hybrid.iso -boot d \
  -audiodev pa,id=snd0 -device virtio-sound-pci,audiodev=snd0

# Legacy BIOS with Intel HDA (or replace HDA with: -device AC97,audiodev=snd0)
qemu-system-x86_64 -machine pc -m 2G -smp 2 -vga std \
  -cdrom akaOS-0.9.33-x86_64-onyx-hybrid.iso -boot d \
  -audiodev pa,id=snd0 -device ich9-intel-hda -device hda-duplex,audiodev=snd0
```

For **VirtualBox / VMware**, create a 64-bit Other/Linux VM with 2 GB RAM, 2+ vCPUs, attach the hybrid ISO, and select ICH9/HDA or AC97 audio. For USB flashing on real PCs, write the hybrid ISO in raw/DD mode with **Secure Boot disabled**.

### Build from Source

```sh
# 1. Verify host build & QEMU dependencies
./build.sh --check-deps

# 2. Build akaOS with the Onyx Desktop (or --desktop none for headless console)
./build.sh --arch x86_64 --desktop onyx

# 3. Boot akaOS in QEMU (select audio with --audio auto|virtio|hda|ac97|none)
./run.sh --arch x86_64 --desktop onyx --audio auto

# Record QEMU audio output to a WAV file (48 kHz stereo S16LE) for automated verification
AKAOS_AUDIO_WAV=build/out.wav ./run.sh --arch x86_64 --desktop none --audio virtio --display-mode headless

# Run local hygiene & leak scan (same script executed by CI)
./tools/verify-repo-hygiene.sh

# Package reproducible release ISOs + SHA256SUMS.txt + build-manifest.json
./tools/build-release-isos.sh --variant all --out-dir build/release
```

`--audio` supports `auto` (default: `virtio` on `x86_64`), `virtio` (`virtio-sound-pci`), `hda` (`ich9-intel-hda` + `hda-duplex`), `ac97` (`AC97`), and `none` (silent no-device mode). Capture/microphone remains muted and gated by default. VirtIO-Sound, Intel HDA, AC97, and no-device mode are verified via headless QEMU WAV capture and Onyx UI checks; physical bare-metal PCs/laptops, VirtualBox, and VMware remain unverified on real hardware, and non-x86 targets currently build in no-device mode.

The public forked Onyx Desktop source tree is published at **[akaoperatingsystem/onyx](https://github.com/akaoperatingsystem/onyx)** and tracked under [`onyx/`](onyx). See **[docs/BUILDING.md](docs/BUILDING.md)** for complete firmware, boot mode, and architecture flags.

---

## Contributing
All contributors must adhere to the **[docs/rules.md](docs/rules.md)**.
- **BSD 3-Clause License** required for all contributions.
- **Verification**: Ensure `./test.sh` and `./tools/build-arch-smoke.sh --all` pass before submitting.

---

## Star History
[![Star History Chart](https://api.star-history.com/svg?repos=akaoperatingsystem/akaOS&type=Date)](https://star-history.com/#akaoperatingsystem/akaOS&Date)

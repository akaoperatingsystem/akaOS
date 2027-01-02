# akaOS Development Progress & Hardware Roadmap

[![akaOS Version](https://img.shields.io/badge/akaOS-v0.9.33-blue.svg)](sdk/include/akaos/version.h)
[![XSCore Version](https://img.shields.io/badge/XSCore-v0.8.33-green.svg)](sdk/include/akaos/version.h)
[![Architecture Parity](https://img.shields.io/badge/Architectures-6%2F6%20Passed-brightgreen.svg)](tools/build-arch-smoke.sh)
[![License: BSD-3-Clause](https://img.shields.io/badge/License-BSD--3--Clause-blue.svg)](LICENSE)

---

## 1. Architecture Portability & Cross-Platform Matrix

| Target Architecture | Target Triple | Microkernel ABI | Toolchain Status | Build Status |
| :--- | :--- | :--- | :--- | :--- |
| **x86-64** (AMD64) | `x86_64-unknown-none-elf` | 4-Level Paging, APIC, IST | Native Toolchain & LLVM | (Completed) 100% |
| **x86-32** (i386) | `i386-unknown-none-elf` | 2-Level Paging, PIC, FPU | Clang / LLVM LLD | (Completed) 100% |
| **AArch64** (ARM 64-bit) | `aarch64-unknown-none-elf` | 4-Level Paging, GIC, Virt | Clang / LLVM LLD | (Completed) 100% |
| **ARM32** (ARMv7-A) | `armv7-unknown-none-eabi` | Short-descriptor, VFP | Clang / LLVM LLD | (Completed) 100% |
| **RISC-V64** (RV64GC) | `riscv64-unknown-none-elf` | Sv39 Paging, PLIC, CLINT | Clang / LLVM LLD | (Completed) 100% |
| **RISC-V32** (RV32GC) | `riscv32-unknown-none-elf` | Sv32 Paging, PLIC, CLINT | Clang / LLVM LLD | (Completed) 100% |

---

## 2. Kernel Security & Hardening Matrix

| Security Subsystem | Implementation Details | Verified Status |
| :--- | :--- | :--- |
| **KASLR** | Boot-time kernel-base physical & virtual slide via RDRAND/RDTSC/APIC entropy | (Completed) 100% |
| **Seccomp-BPF** | Classical BPF bytecode evaluation engine for syscall interception (`prctl`, `seccomp`) | (Completed) 100% |
| **POSIX Capabilities** | Fine-grained bitmask (`akaos_cap_t`) replacing monolithic root checks across kernel | (Completed) 100% |
| **Stack Canaries & Guards** | Guard-page isolated kernel stacks with Dedicated Interrupt Stack Tables (IST) | (Completed) 100% |
| **Address Space Isolation** | Strict Ring 0 / Ring 3 privilege boundaries and non-executable (`NX`) page protection | (Completed) 100% |

---

## 3. Storage & Block Device Drivers Matrix

| Storage Subsystem | Capabilities & Hardware Handlers | Verified Status |
| :--- | :--- | :--- |
| **NVMe Controller** | PCIe BAR MMIO, Admin & I/O submission queues, 64-bit DMA, SMART log telemetry | (Completed) 100% |
| **AHCI / SATA** | HBA reset, GHC, BOHC handoff, FIS/PRDT scatter-gather, LBA48 DMA, SMART, TRIM | (Completed) 100% |
| **ATA / IDE** | Multi-sector PIO data transfers on primary/secondary IDE controllers | (Completed) 100% |
| **VirtIO-Block** | Virtual queue descriptors, event indexes, and asynchronous block I/O | (Completed) 100% |
| **Floppy Controller (FDC)** | Standard PC 82078 FDC driver, MSR polling, seek calibration, diskette format | (Completed) 100% |
| **Buffer Cache (bufcache)** | In-memory LRU block cache with hash-based lookup and dirty-page sync | (Completed) 100% |
| **Persistent Filesystem** | akaFS overlay filesystem with persistence across reboots | (Completed) 100% |

---

## 4. Firmware & BIOS Subsystem Matrix

| Subsystem | Features & Interfaces | Verified Status |
| :--- | :--- | :--- |
| **UEFI Runtime Services** | `GetTime`, `SetTime`, `GetVariable`, `SetVariable`, `ResetSystem` | (Completed) 100% |
| **NVRAM Variable Access** | Character device interface at `/dev/efivar` and procfs telemetry | (Completed) 100% |
| **Legacy BIOS Fallback** | BDA (`0x400`), EBDA segment mapping, real-mode thunking (INT 10h, 13h, 15h) | (Completed) 100% |
| **Secure Boot Verification** | Key database validation chain (`PK`, `KEK`, `db`, `dbx`) | (Completed) 100% |
| **Capsule Update** | `UpdateCapsule` firmware update orchestration protocol | (Completed) 100% |

---

## 5. Graphics & KMS Subsystem Matrix

| Component | Architecture & Integration | Verified Status |
| :--- | :--- | :--- |
| **DRM/KMS Core** | Direct Rendering Manager with atomic mode setting (`crtc`, `connector`, `plane`) | (Completed) 100% |
| **GEM Memory Management** | Graphics Execution Manager handle-to-buffer mapping, pinning, and aperture space | (Completed) 100% |
| **Hardware Acceleration** | VirtIO-GPU VirGL 2D/3D accelerator and Bochs VBE display adapter | (Completed) 100% |
| **Lumen Compositor** | Hardware cursor overlay planes and atomic page-flipping during V-Blank | (Completed) 100% |

---

## 6. Hardware-Compliant Network Stack Matrix

| Protocol Layer | Features & Capabilities | Verified Status |
| :--- | :--- | :--- |
| **VirtIO-Net Driver** | DMA-based transmit and receive rings, interrupt completion, MAC filtering | (Completed) 100% |
| **L2 (Ethernet)** | Ethernet II frame encapsulation/decapsulation and MAC addressing | (Completed) 100% |
| **L3 (ARP & ICMP)** | ARP address resolution, ICMP Echo request and reply engine (real `ping`) | (Completed) 100% |
| **L3 (IPv4)** | IPv4 packet routing, header parsing, and internet checksumming | (Completed) 100% |
| **L4 (TCP & UDP)** | BSD socket transport engine with sequence tracking and port multiplexing | (Completed) 100% |

---

## 7. Power, Thermal & Platform Telemetry Matrix

| Telemetry Subsystem | Hardware Handlers | Verified Status |
| :--- | :--- | :--- |
| **ACPI Table Ingestion** | RSDP discovery, XSDT/RSDT traversal, FADT, MADT, and DSDT parsing | (Completed) 100% |
| **Thermal Diagnostics** | Thermal zone temperature polling and status reporting via `/proc/acpi/thermal` | (Completed) 100% |
| **Battery Monitoring** | Real-time state of charge, voltage, and remaining capacity telemetry | (Completed) 100% |
| **Power Control (pmctl)** | Unified power transitions (`pmctl poweroff`, `pmctl reboot`) via ACPI and UEFI | (Completed) 100% |

---

## 8. Input Subsystems Matrix

| Device Interface | Hardware Driver | Verified Status |
| :--- | :--- | :--- |
| **PS/2 Keyboard** | Standard Scan Code Set 1/2 decoder with IRQ 1 interrupt handling | (Completed) 100% |
| **PS/2 Mouse** | 3-byte standard and 4-byte Intellimouse scroll wheel packet decoder with IRQ 12 | (Completed) 100% |
| **VirtIO Input** | VirtIO virtual event ring for keyboard, mouse, and tablet devices | (Completed) 100% |
| **Serial & USB Mouse** | Microsoft 2/3-button serial mouse protocol and USB HID mouse driver | (Completed) 100% |

---

## 9. Console & Display Diagnostics Matrix

| Console Engine | Specifications | Verified Status |
| :--- | :--- | :--- |
| **ANSI SGR Parser** | Full 8/16-color VT100/ANSI escape sequence parsing in framebuffer & serial console | (Completed) 100% |
| **Color Diagnostic Tags** | Standardized status tags (`[ OK ]`, `[INFO]`, `[WARN]`, `[FAIL]`, `[DEBUG]`) | (Completed) 100% |
| **Verbose Boot Engine** | Diagnostic text-mode scrolling console with clean graphical splash fallback | (Completed) 100% |

---

## 10. Native Self-Hosting Toolchain Matrix

| Toolchain Component | Implementation Details | Verified Status |
| :--- | :--- | :--- |
| **Native Make** | POSIX & GNU Make-compatible build engine with pattern rules & macro expansion | (Completed) 100% |
| **GNU Binutils: ar** | Static library archive generator, modifier, indexer, and extractor | (Completed) 100% |
| **GNU Binutils: nm** | Symbol lister for ELF32/ELF64 objects with symbol classification | (Completed) 100% |
| **GNU Binutils: objdump** | Object file dumper displaying file headers, section headers, syms, and disasm | (Completed) 100% |
| **GNU Binutils: as / ld** | Assembler driver (`as`) and linker driver (`ld`) targeting the native akaOS ABI | (Completed) 100% |
| **Compiler Drivers (cc, gcc)** | Native C compiler drivers invoking compiler, assembler, and linker toolchain | (Completed) 100% |
| **POSIX libc Hardening** | Full syscall wrapper coverage (`posix_spawn`, `execve`, `waitpid`, `pipe`, file I/O) | (Completed) 100% |

---

## 11. Extreme Footprint Minimization & Universal Size Metrics

The following table provides verified **Before vs. After** metrics demonstrating the impact of global toolchain optimizations (`-Os`, `-ffunction-sections`, `-fdata-sections`, `--gc-sections`, `-s` / `--strip-all`), initramfs deduplication, and bootloader overhead pruning:

| Component Name | Artifact Role | Baseline (Before) | Optimized (After) | Delta Saved | Reduction (%) |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **`XSCORE32.ELF`** | x86-32 Kernel Binary | 18.20 MB | **2.55 MB** | 15.65 MB | **86.00%** |
| **`initramfs32.img`** | x86-32 Ramdisk Archive | 17.70 MB | **2.05 MB** | 15.65 MB | **88.41%** |
| **`akaos32.iso`** | 32-bit Hybrid ISO | 35.00 MB | **12.00 MB** | 23.00 MB | **65.71%** |
| **`akaos.iso`** | 64-bit Dual Hybrid ISO | 330.68 MB | **27.00 MB** | 303.68 MB | **91.83%** |

*Note: All optimized ISO images retain the complete 124+ userspace utility suite, display servers, fonts, and dual UEFI/BIOS bootloaders.*

---

## 12. Hardened Onyx Desktop & Native Application Suite

| Component | Implementation | Verified Status |
| :--- | :--- | :--- |
| **Public forked sources** | Complete rebranded 16-component Onyx Desktop source tree in `onyx/` (and public `akaoperatingsystem/onyx` repo locked in `config/onyx-sources.lock`); legacy remote agent components excluded | (Completed) [██████████] 100% |
| **Privacy hardening** | Deterministic removal of embedded computer-control, automatic update and crash-journal services; verified zero telemetry, analytics, webview or Electron wrapper | (Completed) [██████████] 100% |
| **Native toolkit and compositor** | Onyx C++20 toolkit with pinned CPU Skia over `memfd_create` + `wl_shm`, native epoll EventLoop, Wayland compositor on `/dev/fb0` + `/dev/input/event0`, native Files, Terminal, Settings, Editor, Calculator, Calendar, System Monitor, Video Player and Preview | (Completed) [██████████] 100% |
| **Binary hardening** | All Onyx ELF executables, libexec helpers, shared libraries, and Qt plugins plus base userspace verified as PIE, full RELRO/NOW, non-executable stack and stripped; target dependency recipes use stack protector and fortification | (Completed) [██████████] 100% |
| **Localization** | Root Onyx gettext template plus exactly 16 required locales (`cs`, `de`, `es`, `fr`, `id`, `it`, `ja`, `ko`, `ms`, `pl`, `pt_BR`, `ru`, `vi`, `zh_CN`, `zh_HK`, `zh_TW`), validated with `msgfmt --check` | (Completed) [██████████] 100% |
| **Live QEMU visual audit** | `--desktop onyx`, `tools/capture-onyx.sh` framebuffer screenshot (`build/akaos-desktop.png`), Wallpaper/MenuBar/Dock/app rendering, and live process audit | (Completed) [██████████] 100% |

## 13. Headless Profile & Legacy X11 Extension Layer

| Desktop Profile | Components & Architecture | Display Architecture & Window Manager | Verified Status |
| :--- | :--- | :--- | :--- |
| **Onyx (Wayland)** | Full native C++20 Onyx Desktop (`onyx-compositor`, `onyx-session`, `onyx-services`, File Manager, Terminal, Settings, Text Editor, Calculator, Calendar, System Monitor, Video Player, Preview) | Native Wayland compositor (`onyx-compositor`) on `/dev/fb0` + `/dev/input/event0` with Skia/Onyx Toolkit & Qt6 Wayland platform theme (`onyx`) | (Completed) [██████████] 100% |
| **None (Headless)** | Pure text console, zero GUI overhead, zero desktop binaries packaged, no X11 library and no Qt library in the image, minimal server/bootstrap footprint | Direct text console (`/bin/akash` shell on tty1, clean text `login:` prompt with zero graphical screens) | (Completed) [██████████] 100% |

### 12.1 X11 Extension Layer of the Display Server

| Extension | Requests & Behaviour | Verified Status |
| :--- | :--- | :--- |
| **RENDER** | QueryVersion, QueryPictFormats, QueryPictIndexValues, QueryFilters, CreatePicture, ChangePicture, SetPictureClipRectangles, FreePicture, Composite, FillRectangles, CreateCursor; pictures of the RGB24 and ARGB32 formats, the composite operators of the extension over a window or a pixmap | (Completed) [██████████] 100% |
| **XFIXES** | QueryVersion, SelectCursorInput, GetCursorImage, ExpandMacros, SetCursorName, GetCursorName | (Completed) [██████████] 100% |
| **X-DAMAGE** | QueryVersion, Create, Destroy, Subtract, Add, and the DamageNotify event when a watched window is drawn into | (Completed) [██████████] 100% |
| **MIT-SHM** | Needs System V shared memory in the kernel, which is still a stub in the C library | (Open) [░░░░░░░░░░] 0% |

---

## 14. Audio Stack & Mixing Subsystem Matrix

| Audio Component | Implementation Details | Verified Status |
| :--- | :--- | :--- |
| **Kernel Audio HAL** | `audio_device_t` PCM passthrough registry (`VirtIO-Sound` > `Intel HDA` > `AC97`), `/dev/audio0`, `/dev/dsp0`, `/dev/audioctl`, `/proc/asound/cards`, `poll()` wakeup, 48 kHz / 44.1 kHz S16LE, silent no-device fallback | (QEMU Verified) |
| **VirtIO-Sound (`virtio_snd`)** | VirtIO 1.2 PCI (`0x1AF4:0x1059`), `controlq`/`eventq`/`txq`/`rxq`, interrupt-driven PCM ring recycling; verified under `-smp 4` via `AKAOS_AUDIO_WAV` | (QEMU Verified) |
| **Intel HDA (`intel_hda`)** | CORB/RIRB rings, AFG widget graph discovery, EAPD/amp gain inheritance, BDL DMA stream descriptors with bounded reset timeouts | (QEMU Verified) |
| **AC97 (`ac97`)** | NAM/NABM BAR I/O, codec reset, VRA sample rate setup, 32-entry BDL DMA ring with wrap-safe `CIV`/`PICB` tracking | (QEMU Verified) |
| **Mixing Daemon (`aka-audiod`)** | `AF_UNIX` IPC (`/run/aka-audiod.sock`), zero network listeners, saturating `int32 -> int16` multi-stream mixing, linear resampling, master volume/mute, auto-suspend, capture muted/gated by default | (QEMU Verified) |
| **Client SDK & CLI Tools** | `libaka_audio` (`sdk/include/akaos/aka_audio.h`), `akavol`, hardened RIFF/WAVE `akaplay` (`--direct`), `audio-test` (`--sweep`, `--direct`) | (QEMU Verified) |
| **Onyx Audio UI & Chime** | PipeWire-free `libonyx-audio-client` (`libaka_audio`), status bar icon/popup, `onyx-settings` Sound page (`Mute output`, `Play startup chime`, `Test sound`), non-blocking startup chime; zero speaker UI in `--desktop none` | (QEMU Verified) |
| **Bare-Metal & Other VMs** | Physical PCs/laptops (Realtek/Intel/Conexant HDA), VirtualBox, and VMware audio paths; non-x86 targets currently compile in no-device mode | (Pending Hardware) |

---

## 15. CI/CD, Supply-Chain Hardening & Prebuilt Release ISOs Matrix

| Pipeline Component | Implementation Details | Verified Status |
| :--- | :--- | :--- |
| **Hygiene & Leak Scanner (`tools/verify-repo-hygiene.sh`)** | Legacy brand/boot-text regression scan, `AI/` & artifact leak gate, secret/host-path scan, dual version sync (`--expect-tag`), public Onyx lock validation, and `--rootfs` ISO/firmware/console isolation mode | (Locally Verified) |
| **GitHub Actions CI (`.github/workflows/ci.yml`)** | Fail-fast hygiene + SHA-verified `actionlint`/`shellcheck`, 6-arch smoke matrix + non-x86 `--firmware bios` rejection, `x86_64` console firmware/boot matrix, QEMU smoke (UEFI/BIOS/Audio/SMP-4), clean-room Onyx build, expiring artifacts | (Added; Pending Live CI Run) |
| **Release Pipeline (`.github/workflows/release.yml`)** | Tag (`v*.*.*`) & manual dispatch with `prerelease`/`dry_run`/`skip_cache`; gated by hygiene, build matrix, desktop build, post-stage scan, and QEMU smoke; `SHA256SUMS.txt`, `build-manifest.json`, build provenance attestation, generated release notes | (Added; Pending Live Tag Run) |
| **Nightly Sweep (`.github/workflows/nightly.yml`)** | Scheduled daily clean-cache (`skip_cache`) Onyx + console + audio + SMP-4 sweep uploading 7-day artifacts without touching Releases | (Added) |
| **Release Packager (`tools/build-release-isos.sh`)** | Produces versioned `onyx-hybrid`, `onyx-uefi`, `onyx-bios`, `console-hybrid`, and non-x86 compressed images with checksums & manifest; `console-hybrid` built, scanned, checksummed, and dual-firmware boot-verified locally | (Console ISO Verified Locally) |

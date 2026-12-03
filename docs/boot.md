# UEFI & BIOS Boot Sequence

```text
OVMF UEFI
  -> EFI/BOOT/BOOTX64.EFI
  -> open and validate XSCORE.ELF
  -> allocate and copy ELF PT_LOAD segments
  -> capture GOP framebuffer information
  -> capture UEFI memory map
  -> ExitBootServices
  -> xscore_entry(akaos_boot_info)
  -> install XSCore GDT and exception IDT
  -> initialize and verify physical page allocator
  -> create XSCore page tables, switch CR3, enable NX + WP
  -> initialize and verify kernel heap
  -> apply kernel section permissions (split 2 MiB pages first)
  -> allocate boot/IST stacks, enter the boot chain on the kernel stack
  -> install TSS + IST, mask 8259 PIC, map + enable Local APIC
  -> calibrate APIC timer against PIT, start 100 Hz periodic ticks
  -> verify scheduler tick counter, complete splash progress, halt
```

The loader writes early failures and milestones to COM1 at 115200 baud. XSCore
continues using that port after firmware services are gone.

The automated test places an `AKAOS.TEST` marker in a copy of the disk image.
The loader converts that marker to a handoff flag. After all kernel checks and
rendering finish, XSCore signals QEMU's debug-exit device. Normal boot images
do not contain the marker and remain halted safely on the diagnostics screen.

## Two-phase screen transition

The UEFI loader gathers graphics metadata but does not render a graphical boot
screen or introduce an artificial delay. Serial diagnostics remain active for
the entire boot.

Stage 1 is the early kernel console. Splash mode (`splash`) is the default: the UEFI
loader and early kernel keep the framebuffer pure `#000000` with zero bootloader or
diagnostic text, writing logs only to serial. If `VERBOSE`, `TEXT`, or `CONSOLE`
(or GRUB `verbose`) is selected, XSCore renders the real `[ OK ]`, `[ .. ]`,
hardware, and memory messages through its text-only framebuffer console with no
graphical splash. Passing `BOOTBOTH` (or `--boot-mode both`) presents a selectable
Splash vs. Text Console chooser at boot.

Stage 2 in splash mode begins only after paging and the kernel heap are verified.
`splash_init()` clears the framebuffer to `#000000` before setting the
splash-active state, then renders only the centered `akaOS` wordmark and a
smooth 12-dot anti-aliased loading indicator. Logging functions never draw over
splash; later subsystem initialization steps advance the indicator while logs
continue on serial.

Text uses an anti-aliased DejaVu Sans atlas generated at build time by
`tools/generate_font.py`. `tools/capture.sh` waits for the real kernel-completion
serial milestone and saves the final splash to `build/boot-screen.png`.

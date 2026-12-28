# Onyx Desktop for akaOS

**Onyx** is the native Wayland desktop environment, compositor, Qt6/Skia toolkit, and application suite engineered for **akaOS** (XSCore kernel).

## Components (16 Modules)

| Component | Purpose |
| :--- | :--- |
| `onyx-compositor` | Native Wayland compositor (`onyx-compositor`), window manager, menubar, dock, notification UI, overview, and graphical auth/lock screen |
| `onyx-toolkit` | Core C++20 base library, epoll EventLoop, Wayland client/D-Bus IPC helpers, and CPU Skia rendering primitives |
| `onyx-framework` | QML & desktop framework components, Qt Quick integration, and PDF rendering helpers |
| `onyx-core` | Session coordinator (`onyx-session`), background services (`onyx-services`), polkit agent, and X11 session environment |
| `qt-plugins` | Qt6 native platform theme and image format plugins for Onyx |
| `calculator` | Native calculator (`onyx-calculator`) |
| `calendar` | Native calendar & reminders (`onyx-calendar`, `onyx-calendar-reminders`) |
| `filemanager` | Native file manager (`onyx-filemanager`) |
| `settings` | System preferences application (`onyx-settings`) |
| `system-monitor` | Process & resource monitor (`onyx-system-monitor`) |
| `terminal` | GPU/VT terminal emulator (`onyx-terminal`, powered by `libghostty-vt`) |
| `text-editor` | Native text editor (`onyx-text-editor`) |
| `video-player` | Hardware/software media player (`onyx-video-player`) |
| `preview` | Quick file previewer (`onyx-preview`) |
| `icons` | Onyx SVG/symbolic icon theme |
| `wallpapers` | Onyx default desktop and lock-screen wallpapers |

## Reproducible Build

External C/C++ runtime dependencies (`Skia`, `PDFium`, `Zig`/`libghostty-vt`, and target shared libraries) are excluded from this source repository and fetched/verified automatically by the akaOS build system:

```sh
./build.sh --check-deps
./build.sh --arch x86_64 --desktop onyx
./run.sh --arch x86_64 --desktop onyx
```

## License

- Core desktop framework, compositor, session services, and standard applications: **BSD 3-Clause** (see root [`LICENSE`](LICENSE) and component `LICENSE` files; `onyx-compositor` also incorporates components under [`LICENSE.apsl`](onyx-compositor/LICENSE.apsl), [`LICENSE.chromium`](onyx-compositor/LICENSE.chromium), and [`LICENSE.sommelier`](onyx-compositor/LICENSE.sommelier))
- `terminal`: **MIT License** ([`terminal/LICENSE`](terminal/LICENSE))
- `icons`: **GNU GPL v3** ([`icons/LICENSE`](icons/LICENSE))
- `wallpapers`: **Unsplash License** ([`wallpapers/LICENSE`](wallpapers/LICENSE))

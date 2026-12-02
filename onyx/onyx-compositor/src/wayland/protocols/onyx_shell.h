// Copyright 2026 Reion Wong <reionwong@gmail.com>
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef ONYX_WAYLAND_PROTOCOLS_ONYX_SHELL_H_
#define ONYX_WAYLAND_PROTOCOLS_ONYX_SHELL_H_

#include <wayland-server-core.h>

#include <cstdint>

namespace onyx::wm {
class WindowManager;
}

namespace onyx::wayland {

class PrivilegedClients;

constexpr uint32_t kOnyxShellVersion = 1;

class WaylandOnyxShell
{
public:
    WaylandOnyxShell(wm::WindowManager* windowManager, PrivilegedClients* privileged);
    WaylandOnyxShell(const WaylandOnyxShell&) = delete;
    WaylandOnyxShell& operator=(const WaylandOnyxShell&) = delete;

    wm::WindowManager* windowManager() const { return m_windowManager; }
    PrivilegedClients* privileged() const { return m_privileged; }

private:
    wm::WindowManager* m_windowManager = nullptr;
    PrivilegedClients* m_privileged = nullptr;
};

// `shell` must outlive the global; registering it with the privileged registry hides it from ordinary clients.
wl_global* createOnyxShellGlobal(wl_display* display, WaylandOnyxShell* shell);

} // namespace onyx::wayland

#endif // ONYX_WAYLAND_PROTOCOLS_ONYX_SHELL_H_

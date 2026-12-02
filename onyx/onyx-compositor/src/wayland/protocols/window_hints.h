// Copyright 2026 Reion Wong <reionwong@gmail.com>
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef ONYX_WAYLAND_WINDOW_HINTS_H
#define ONYX_WAYLAND_WINDOW_HINTS_H

#include <wayland-server-core.h>

namespace onyx::wm {
class WindowManager;
}

namespace onyx::wayland {

// With `windows`, managers hear the work areas of its outputs.
wl_global *createWindowHintsGlobal(wl_display *display, wm::WindowManager *windows = nullptr);

void sendInteractiveResize(wl_resource *surface, bool active);

} // namespace onyx::wayland

#endif

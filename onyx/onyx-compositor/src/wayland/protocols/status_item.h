// Copyright 2026 Reion Wong <reionwong@gmail.com>
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef ONYX_WAYLAND_STATUS_ITEM_H
#define ONYX_WAYLAND_STATUS_ITEM_H

#include <wayland-server-core.h>

namespace onyx::wm {
class StatusItems;
}

namespace onyx::wayland {

wl_global *createStatusItemGlobal(wl_display *display, wm::StatusItems *items);

} // namespace onyx::wayland

#endif

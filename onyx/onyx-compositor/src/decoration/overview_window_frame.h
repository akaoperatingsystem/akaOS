// Copyright 2026 Reion Wong <reionwong@gmail.com>
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef ONYX_DECORATION_OVERVIEW_WINDOW_FRAME_H_
#define ONYX_DECORATION_OVERVIEW_WINDOW_FRAME_H_

#include "scene/overview_node.h"

namespace onyx::decoration {

class Theme;

scene::OverviewWindowFrame overviewWindowFrame(const Theme *theme);

} // namespace onyx::decoration

#endif // ONYX_DECORATION_OVERVIEW_WINDOW_FRAME_H_

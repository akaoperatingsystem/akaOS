// Copyright 2026 Reion Wong <reionwong@gmail.com>
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "core/logging.h"

namespace onyx::core {

void setLoggingRules(std::string_view rules)
{
    base::logging::setRules(rules);
}

} // namespace onyx::core

const onyx::core::LogCategory cfWayland("onyx.wayland");
const onyx::core::LogCategory cfSession("onyx.session");
const onyx::core::LogCategory cfDrm("onyx.drm");
const onyx::core::LogCategory cfRender("onyx.render");
const onyx::core::LogCategory cfScene("onyx.scene");
const onyx::core::LogCategory cfCompositor("onyx.compositor");
const onyx::core::LogCategory cfInput("onyx.input");
const onyx::core::LogCategory cfInputTransitions("onyx.input.transitions");
const onyx::core::LogCategory cfCursorTransitions("onyx.cursor.transitions");

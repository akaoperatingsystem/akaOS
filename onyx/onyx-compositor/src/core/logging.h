// Copyright 2026 Reion Wong <reionwong@gmail.com>
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef ONYX_CORE_LOGGING_H_
#define ONYX_CORE_LOGGING_H_

#include <string_view>

#include "base/logging.h"

namespace onyx::core {

using LogCategory = base::LogCategory;

// Applies `rules` (base::logging::setRules syntax) to every category.
void setLoggingRules(std::string_view rules);

} // namespace onyx::core

extern const onyx::core::LogCategory cfWayland;
extern const onyx::core::LogCategory cfSession;
extern const onyx::core::LogCategory cfDrm;
extern const onyx::core::LogCategory cfRender;
extern const onyx::core::LogCategory cfScene;
extern const onyx::core::LogCategory cfCompositor;
extern const onyx::core::LogCategory cfInput;
extern const onyx::core::LogCategory cfInputTransitions;
extern const onyx::core::LogCategory cfCursorTransitions;

#endif // ONYX_CORE_LOGGING_H_

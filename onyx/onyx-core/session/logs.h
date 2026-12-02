// SPDX-FileCopyrightText: 2026 Reion Wong <reionwong@gmail.com>
// SPDX-License-Identifier: BSD-3-Clause

#pragma once

#include "base/logging.h"

inline const onyx::base::LogCategory& sessionLog()
{
    static const onyx::base::LogCategory category("onyx.session");
    return category;
}

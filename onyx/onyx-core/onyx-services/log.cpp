// SPDX-FileCopyrightText: 2026 Reion Wong <reionwong@gmail.com>
// SPDX-License-Identifier: BSD-3-Clause

#include "log.h"

namespace services {

const onyx::base::LogCategory &log()
{
    static const onyx::base::LogCategory category("onyx.services");
    return category;
}

} // namespace services

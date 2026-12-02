// SPDX-FileCopyrightText: 2026 Reion Wong <reionwong@gmail.com>
// SPDX-License-Identifier: BSD-3-Clause

#pragma once

#include <string>
#include <string_view>

namespace onyx::files::internal {

// RFC 1321 MD5 in lower-case hex, which names thumbnail cache entries.
std::string md5Hex(std::string_view data);

} // namespace onyx::files::internal

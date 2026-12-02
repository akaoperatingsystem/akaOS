// Copyright 2026 Reion Wong <reionwong@gmail.com>
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef ONYX_SHELL_MENUBAR_CLOCK_FORMAT_H_
#define ONYX_SHELL_MENUBAR_CLOCK_FORMAT_H_

#include <string>

namespace onyx::shell::clock_format {

std::string pattern(const std::string &localeName, bool twentyFourHour);

// Empty when the pattern has a field that format cannot show.
std::string toLocaleFormat(const std::string &icuPattern);

bool showsSeconds(const std::string &format);

} // namespace onyx::shell::clock_format

#endif // ONYX_SHELL_MENUBAR_CLOCK_FORMAT_H_

// SPDX-FileCopyrightText: 2026 Reion Wong <reionwong@gmail.com>
// SPDX-License-Identifier: BSD-3-Clause

#include "icons.h"

#include "ui/application.h"
#include "ui/icon.h"

#include <gtest/gtest.h>

int main(int argc, char** argv)
{
    testing::InitGoogleTest(&argc, argv);
    onyx::ui::Application application(argc, argv, onyx::ui::Application::Platform::Headless);
    for (const auto& [name, svg] : embeddedIcons())
        onyx::ui::Icon::registerGlyph(std::string(name), std::string(svg));
    return RUN_ALL_TESTS();
}

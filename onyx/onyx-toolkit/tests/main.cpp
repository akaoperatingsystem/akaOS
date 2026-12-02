// SPDX-FileCopyrightText: 2026 Reion Wong <reionwong@gmail.com>
// SPDX-License-Identifier: BSD-3-Clause

#include <cstdio>
#include <cstring>

#include <gtest/gtest.h>

#include "ui/application.h"
#include "ui/test_input.h"
#include "ui/text_configuration.h"

int main(int argc, char** argv)
{
    testing::InitGoogleTest(&argc, argv);
    onyx::ui::setTextConfigurationFile(ONYX_TOOLKIT_TEST_FONTS_CONF);
    // --verify-layout: every pass is checked against a full one.
    bool verifiesLayout = false;
    for (int i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--verify-layout") == 0)
            verifiesLayout = true;
    }
    onyx::ui::Application application(argc, argv,
                                          onyx::ui::Application::Platform::Headless);
    onyx::ui::TestInput::setVerifiesLayout(verifiesLayout);
    const int result = RUN_ALL_TESTS();
    if (verifiesLayout)
        printf("%d views laid out differently in full\n", onyx::ui::TestInput::layoutMismatches());
    return result;
}

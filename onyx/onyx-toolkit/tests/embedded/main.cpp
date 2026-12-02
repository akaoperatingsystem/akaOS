// SPDX-FileCopyrightText: 2026 Reion Wong <reionwong@gmail.com>
// SPDX-License-Identifier: BSD-3-Clause

#include <gtest/gtest.h>

#include "base/event_loop.h"
#include "ui/application.h"
#include "ui/text_configuration.h"

onyx::base::EventLoop* g_hostLoop = nullptr;

int main(int argc, char** argv)
{
    testing::InitGoogleTest(&argc, argv);
    onyx::ui::setTextConfigurationFile(ONYX_TOOLKIT_TEST_FONTS_CONF);
    // As the compositor does: the host's loop exists first and is shared.
    onyx::base::EventLoop hostLoop;
    g_hostLoop = &hostLoop;
    onyx::ui::Application application(argc, argv,
                                          onyx::ui::Application::Platform::Embedded);
    return RUN_ALL_TESTS();
}

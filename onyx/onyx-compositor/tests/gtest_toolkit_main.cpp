// Copyright 2026 Reion Wong <reionwong@gmail.com>
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <clocale>

#include <gtest/gtest.h>

#include "core/main_loop.h"
#include "core/preferences.h"
#include "temporary_directory.h"

int main(int argc, char** argv)
{
    setlocale(LC_ALL, "");
    testing::InitGoogleTest(&argc, argv);
    const onyx::test::TemporaryDirectory configHome;
    onyx::setConfigHomeForTesting(configHome.path());
    const onyx::core::MainLoop loop;
    const int result = RUN_ALL_TESTS();
    onyx::setConfigHomeForTesting({});
    return result;
}

// SPDX-FileCopyrightText: 2026 Reion Wong <reionwong@gmail.com>
// SPDX-License-Identifier: BSD-3-Clause

#include "application.h"

int main(int argc, char* argv[])
{
    onyx::base::EventLoop loop;
    Application a(argc, argv, loop);

    return a.exec();
}

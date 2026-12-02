// SPDX-FileCopyrightText: 2026 Reion Wong <reionwong@gmail.com>
// SPDX-License-Identifier: BSD-3-Clause

#include "applicationsfolderservice.h"

#include "base/dbus.h"
#include "base/event_loop.h"
#include "base/logging.h"

int main(int argc, char *argv[])
{
    (void)argc;
    (void)argv;

    onyx::base::EventLoop loop;
    static const onyx::base::LogCategory log("onyx.applicationsfolder");

    ApplicationsFolderService service;

    onyx::base::dbus::Connection *bus = onyx::base::dbus::Connection::system(&loop);
    if (!bus || !service.exportTo(bus) || !bus->requestName("org.onyx.ApplicationsFolder")) {
        CF_WARNING(log) << "onyx-applications-folder: cannot register on the system bus";
        return 1;
    }

    service.onIdle = [&loop] {
        loop.quit();
    };

    return loop.run();
}

// SPDX-FileCopyrightText: 2026 Reion Wong <reionwong@gmail.com>
// SPDX-License-Identifier: BSD-3-Clause

#include "calendarstore.h"
#include "reminderservice.h"

#include <base/dbus.h>
#include <base/event_loop.h>
#include <base/i18n.h>
#include <base/locale.h>
#include <base/session_language.h>


int main()
{
    onyx::base::Locale::setProcessLocale();
    onyx::i18n::setDomain("onyx-calendar");
    onyx::base::EventLoop loop;
    onyx::base::dbus::Connection* bus = onyx::base::dbus::Connection::session(&loop);
    if (!bus || !bus->requestName("org.onyx.CalendarReminders"))
        return 0;

    onyx::base::SessionLanguage language(bus);
    CalendarStore store;
    ReminderService service(&store, bus);

    // A wake from suspend checks at once rather than when the timer, which
    // stood still meanwhile, runs out.
    onyx::base::dbus::Match sleep;
    if (onyx::base::dbus::Connection* system = onyx::base::dbus::Connection::system(&loop)) {
        onyx::base::dbus::Proxy login(system, "org.freedesktop.login1", "/org/freedesktop/login1",
                                          "org.freedesktop.login1.Manager");
        sleep = login.onSignal("PrepareForSleep", [&service](const onyx::base::dbus::Message& message) {
            bool sleeping = true;
            if (message.read(sleeping) && !sleeping)
                service.check();
        });
    }
    store.loadAsync();
    return loop.run();
}

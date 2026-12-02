// SPDX-FileCopyrightText: 2026 Reion Wong <reionwong@gmail.com>
// SPDX-License-Identifier: BSD-3-Clause

#ifndef SOFTWAREUPDATE_H
#define SOFTWAREUPDATE_H

#include <functional>
#include <memory>
#include <optional>
#include <string>
#include <tuple>
#include <vector>

#include "base/dbus.h"
#include "base/settings.h"
#include "base/signal.h"
#include "onyx/packagekit/updates.h"
#include "notification.h"

// System updates through PackageKit, checked and installed only when the
// user asks through Settings and org.onyx.Services.SoftwareUpdate.
// After an install it suggests a restart until the next boot. Without
// PackageKit it does nothing.
class SoftwareUpdate
{
public:
    // PackageKit on `system`; the object, the notification and the restart
    // on `session`. `settings` keeps the boot that installed updates.
    SoftwareUpdate(onyx::base::dbus::Connection *system, onyx::base::dbus::Connection *session,
                   onyx::base::Settings &settings);
    ~SoftwareUpdate();

    SoftwareUpdate(const SoftwareUpdate &) = delete;
    SoftwareUpdate &operator=(const SoftwareUpdate &) = delete;

    bool publish();

    // Opens Settings on the page, for a click on a notification.
    std::function<void()> openSettings;
    // This boot's id; a test sets its own.
    std::function<std::string()> bootId;

private:
    void findPackageKit();
    void start();
    void updatesChanged();
    void installed();
    void setupNotification(Notification &notification);
    bool restartSuggested() const;
    std::vector<std::tuple<std::string, std::string, std::string>> updateList() const;
    std::string stateName() const;

    onyx::base::dbus::Connection *m_system;
    onyx::base::dbus::Connection *m_session;
    onyx::base::Settings &m_settings;
    std::unique_ptr<onyx::packagekit::Availability> m_availability;
    std::unique_ptr<onyx::packagekit::Updates> m_updates;
    std::unique_ptr<onyx::base::dbus::Object> m_object;
    Notification m_installedNotification;
    std::vector<onyx::base::Subscription> m_subscriptions;
    // The list goes out with a change of state only, not with every step
    // of an update.
    std::string m_announcedState;
};

#endif // SOFTWAREUPDATE_H

// SPDX-FileCopyrightText: 2026 Reion Wong <reionwong@gmail.com>
// SPDX-License-Identifier: BSD-3-Clause

#pragma once

#include <memory>
#include <string>

#include "base/dbus.h"
#include "base/signal.h"
#include "onyx/bluez/manager.h"

namespace settings {

// The name the computer shows to people, as org.freedesktop.hostname1 keeps
// it, which Bluetooth adapters take as theirs too.
class DeviceName
{
public:
    explicit DeviceName(onyx::base::dbus::Connection* bus = onyx::base::dbus::Connection::system());

    DeviceName(const DeviceName&) = delete;
    DeviceName& operator=(const DeviceName&) = delete;

    std::string name() const;
    // The service may ask polkit first; the name changes once it says so.
    void setName(const std::string& name);

    // The pretty name, else the static hostname, else the kernel's.
    static std::string chooseName(const std::string& pretty, const std::string& staticName,
                                  const std::string& hostname);

    onyx::base::Signal<> changed;

private:
    std::string value(const char* name) const;

    onyx::base::dbus::Proxy m_service;
    onyx::base::dbus::Match m_propertiesMatch;
    onyx::base::dbus::PendingCall m_call;
    onyx::base::dbus::VariantMap m_values;
    // Kept so the adapters are known by the time the name changes.
    std::shared_ptr<onyx::bluez::Manager> m_bluetooth;
};

} // namespace settings

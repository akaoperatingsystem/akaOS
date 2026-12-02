// SPDX-FileCopyrightText: 2026 Reion Wong <reionwong@gmail.com>
// SPDX-License-Identifier: BSD-3-Clause

#pragma once

#include <functional>
#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "onyx/networkmanager/handler.h"

namespace onyx::ui {
class DialogButton;
class TextField;
}

namespace settings {
class Card;
class Footnote;
class FormDialog;
class ListRow;
class RowComboBox;
class SettingsWindow;
class TextFieldRow;
}

namespace settings::network {

// Joins a network that doesn't broadcast its name, or signs in to an
// enterprise network in range with a user name and password.
class NewNetworkDialog
{
public:
    // A hidden network, by its name.
    explicit NewNetworkDialog(SettingsWindow& window);
    ~NewNetworkDialog();

    // An enterprise network in range; shows nothing once the access point is gone.
    void openNetwork(const std::string& accessPoint,
                     const std::optional<onyx::networkmanager::WirelessNetwork>& network);
    void show();
    void close();
    bool isOpen() const;

    std::string title() const;
    // "none", "wep", "wpa", "wpa2-wpa3", "wpa3", "wpa-eap", "wpa2-eap" or "wpa3-eap".
    std::string security() const;
    bool needsCertificate() const { return m_needsCertificate; }
    bool canJoin() const;
    void join();

    onyx::ui::TextField* nameField() const { return m_name; }
    RowComboBox* securityBox() const { return m_security; }
    onyx::ui::TextField* userNameField() const { return m_userName; }
    onyx::ui::TextField* passwordField() const { return m_password; }
    FormDialog* dialog() const { return m_dialog.get(); }

    // Joining a hidden network: its name, the user name of an enterprise
    // one, the password (empty for an open one) and the security.
    std::function<void(const std::string& ssid, const std::string& userName, const std::string& password,
                       const std::string& type)>
        onConnect;
    // Signing in to a network in range.
    std::function<void(const std::string& device, const std::string& accessPoint, const std::string& userName,
                       const std::string& password)>
        onJoinNetwork;

private:
    void build();
    bool passwordValid(const std::string& password) const;
    void update();

    SettingsWindow& m_window;
    std::unique_ptr<FormDialog> m_dialog;
    std::string m_accessPoint;
    std::string m_device;
    std::string m_networkName;
    // 192-bit networks sign in with EAP-TLS, which needs certificates no field asks for.
    bool m_needsCertificate = false;

    Card* m_form = nullptr;
    TextFieldRow* m_nameRow = nullptr;
    onyx::ui::TextField* m_name = nullptr;
    ListRow* m_securityRow = nullptr;
    RowComboBox* m_security = nullptr;
    TextFieldRow* m_userNameRow = nullptr;
    onyx::ui::TextField* m_userName = nullptr;
    TextFieldRow* m_passwordRow = nullptr;
    onyx::ui::TextField* m_password = nullptr;
    Footnote* m_certificateNote = nullptr;
    onyx::ui::DialogButton* m_joinButton = nullptr;
};

} // namespace settings::network

// SPDX-FileCopyrightText: 2026 Reion Wong <reionwong@gmail.com>
// SPDX-License-Identifier: BSD-3-Clause

#pragma once

#include "processespage.h"

#include "base/signal.h"
#include "ui/menu.h"
#include "ui/toast.h"
#include "ui/window.h"

#include <memory>
#include <string>

class Monitor;
class ProcessDetails;
class ResourcePage;

namespace onyx::ui {
class AboutDialog;
class ConfirmDialog;
}

// The system monitor's window: the resources in a sidebar, the process list
// or a resource's page beside it.
class MainWindow
{
public:
    explicit MainWindow(Monitor& monitor);
    ~MainWindow();

    onyx::ui::Window& window() { return m_window; }
    int currentPage() const { return m_page; }
    void setCurrentPage(int page);
    // Shows, raises and activates the window.
    void activate();
    void openDetails();
    void confirmEnd(bool force);
    // The selected process or application, while it runs.
    const ProcessRecord* selectedProcess() const;
    ProcessesPage* processesPage() const { return m_processes; }
    ResourcePage* resourcePage() const { return m_resource; }
    ProcessDetails* details() const { return m_details.get(); }
    onyx::ui::Menu& contextMenu() { return m_contextMenu; }
    onyx::ui::ConfirmDialog* confirmDialog() const { return m_confirm.get(); }

private:
    class Root;

    // The views and menus, all of which show text.
    void buildContent();
    // The menus the menu bar shows while the window is active.
    void buildMainMenu();
    // The View menu's pages and intervals, as they are now.
    void fillViewMenu(onyx::ui::Menu* view);
    // The processes, the four resources, then one page per GPU (at least one).
    int pageCount() const;
    std::string pageTitle(int page) const;
    // One sidebar card per GPU.
    void updateGpuCards();
    void openAbout();
    void retranslate();
    void update();
    void updateContextMenu();

    Monitor& m_monitor;
    onyx::ui::Window m_window;
    // Errors from ending processes, as FishUI's passive notification.
    onyx::ui::Toast m_toast;
    Root* m_root;
    Selection m_selection;
    int m_page = 0;
    ProcessesPage* m_processes;
    ResourcePage* m_resource = nullptr;
    std::unique_ptr<onyx::ui::Menu> m_mainMenu;
    onyx::ui::Menu m_contextMenu;
    std::unique_ptr<onyx::ui::AboutDialog> m_about;
    std::unique_ptr<onyx::ui::ConfirmDialog> m_confirm;
    std::unique_ptr<ProcessDetails> m_details;
    onyx::base::Subscription m_updated;
    onyx::base::Subscription m_intervalChanged;
    onyx::base::Subscription m_languageChanged;
};

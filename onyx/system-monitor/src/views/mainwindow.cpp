// SPDX-FileCopyrightText: 2026 Reion Wong <reionwong@gmail.com>
// SPDX-License-Identifier: BSD-3-Clause

#include "mainwindow.h"

#include "components.h"
#include "monitor.h"
#include "processdetails.h"
#include "resourcepage.h"
#include "summarycard.h"
#include "textmetrics.h"

#include "base/i18n.h"
#include "ui/about_dialog.h"
#include "ui/application.h"
#include "ui/clipboard.h"
#include "ui/dialog_window.h"
#include "ui/keys.h"
#include "ui/label.h"
#include "ui/layout.h"
#include "ui/scroll_view.h"
#include "ui/theme.h"
#include "ui/toast.h"
#include "ui/window_header.h"

#include <algorithm>
#include <optional>

using namespace onyx::ui;
using onyx::i18n::format;
using onyx::i18n::tr;
using onyx::i18n::trn;
using onyx::i18n::trNoop;

static constexpr double kSidebarWidth = 240;
static constexpr double kHeaderHeight = 48;
// The title and window buttons end on this line; content spacing is measured from it.
static constexpr double kHeaderBaseline = 28;
static const char* const kPageTitles[] = {trNoop("Processes"), trNoop("CPU"), trNoop("Memory"),
                                          trNoop("Network"), trNoop("Disk")};

// Several GPUs are told apart by number, in the order they are listed.
static std::string gpuTitle(size_t index, size_t count)
{
    if (count <= 1)
        return tr("GPU");
    // TRANSLATORS: one of several GPUs in the sidebar, such as "GPU 2".
    return format(tr("GPU {number}"), {{"number", std::to_string(index + 1)}});
}

static std::vector<double> sumSeries(const std::vector<double>& first, const std::vector<double>& second)
{
    std::vector<double> sum = first;
    for (size_t i = 0; i < sum.size(); ++i)
        sum[i] += i < second.size() ? second[i] : 0;
    return sum;
}

// The header's page title.
class HeaderContent : public View
{
public:
    explicit HeaderContent(WindowHeader* header)
        : m_header(header)
        , m_pageTitle(addLabel(this, tr(kPageTitles[0]), 11))
    {
        m_pageTitle->setName("pageTitle");
    }

    Label* pageTitle() const { return m_pageTitle; }

protected:
    void layout() override
    {
        const Theme& theme = Theme::current();
        const Window* window = this->window();
        const Color color = !window || window->isActive() ? theme.text : theme.disabledText;
        const TextMetrics metrics = textMetrics(m_pageTitle);
        const double top = snapToDevice(this, kHeaderBaseline - metrics.ascent);
        // The window buttons centre on the title's capitals.
        const double capCenter = snapToDevice(this, snapToDevice(this, kHeaderBaseline) - metrics.capHeight / 2);
        const double buttonTop = capCenter - 16;
        m_header->setButtonMargin(buttonTop);

        // The end margin matches the window buttons' start margin.
        const double right = geometry().width - buttonTop;
        const double pageX = kSidebarWidth + 12;
        m_pageTitle->setColor(color);
        m_pageTitle->setGeometry({pageX, top, std::max(0.0, right - pageX), metrics.lineHeight});
    }

private:
    WindowHeader* m_header;
    Label* m_pageTitle;
};

class MainWindow::Root : public View
{
public:
    explicit Root(MainWindow* window)
        : m_owner(window)
    {
        header = addChild<WindowHeader>(kHeaderHeight);
        content = header->setContent<HeaderContent>(header);
        header->setContentUnderButtons(true);

        sidebar = addChild<ScrollView>();
        column = sidebar->setContent<Column>();
        column->setMargins({12, 4, 12, 16});
        column->setSpacing(12);
        processesButton = column->addChild<ProcessesButton>();
        processesButton->setLayoutHints({.fillWidth = true});
        cpu = column->addChild<SummaryCard>(tr("CPU"), "cpu", accent::blue);
        memory = column->addChild<SummaryCard>(tr("Memory"), "memory", accent::purple);
        network = column->addChild<SummaryCard>(tr("Network"), "network", accent::green);
        disk = column->addChild<SummaryCard>(tr("Disk"), "disk", accent::orange);
        for (SummaryCard* card : {cpu, memory, network, disk})
            card->setLayoutHints({.fillWidth = true});
        sidebar->setName("resourceSidebar");
        processesButton->setName("processesNavigation");
        cpu->setName("cpuSummary");
        memory->setName("memorySummary");
        network->setName("networkSummary");
        disk->setName("diskSummary");
        network->setMaximum(0);
        network->setScaleFloor(1024 * 1024);
        disk->setMaximum(0);
        disk->setScaleFloor(1024 * 1024);

        pages = addChild<View>();
        pages->setClipsChildren(true);
        error = addLabel(this, {});
        error->setVisible(false);
    }

    bool acceptsPointer() const override { return false; }

    WindowHeader* header;
    HeaderContent* content;
    ScrollView* sidebar;
    Column* column;
    ProcessesButton* processesButton;
    SummaryCard* cpu;
    SummaryCard* memory;
    SummaryCard* network;
    SummaryCard* disk;
    // One per GPU, in the order of Metrics::gpus, after the others.
    std::vector<SummaryCard*> gpus;
    // The resource page's viewport, under the header.
    View* pages;
    ProcessesPage* processes = nullptr;
    Label* error;

protected:
    void layout() override
    {
        const double width = geometry().width;
        const double height = geometry().height;
        header->setGeometry({0, 0, width, kHeaderHeight});
        sidebar->setGeometry({0, kHeaderHeight, kSidebarWidth, std::max(0.0, height - kHeaderHeight)});
        if (processes)
            processes->setGeometry({kSidebarWidth, kHeaderBaseline, std::max(0.0, width - kSidebarWidth),
                                    std::max(0.0, height - kHeaderBaseline)});
        pages->setGeometry({kSidebarWidth, kHeaderHeight, std::max(0.0, width - kSidebarWidth),
                            std::max(0.0, height - kHeaderHeight)});
        for (const auto& page : pages->children())
            page->setGeometry(pages->localRect());
        const SizeF errorSize = error->sizeHint();
        error->setColor(accent::red);
        error->setGeometry({rounding::centeredStart(width, errorSize.width), height - 12 - errorSize.height, errorSize.width,
                            errorSize.height});
    }

private:
    MainWindow* m_owner;
};

MainWindow::MainWindow(Monitor& monitor)
    : m_monitor(monitor)
    , m_toast(&m_window)
{
    m_window.resize({907, 600});
    m_window.setMinimumSize({840, 600});
    m_window.setRestoresSize("Main");
    buildContent();

    m_window.addShortcut(ControlModifier, 'f', [this] {
        setCurrentPage(0);
        m_processes->focusSearch();
    });
    m_window.addShortcut(ControlModifier, key::letter('q'), [] { Application::instance()->quit(); });
    m_window.addShortcut(NoModifier, key::Escape, [this] {
        if (m_page == 0 && !m_processes->isEditingSearch())
            return;
        setCurrentPage(0);
        m_processes->clearSearch();
    });
    m_window.onActiveChanged = [this] { m_root->content->requestLayout(); };

    m_updated = m_monitor.updated.connect([this] { update(); });
    m_languageChanged = Application::instance()->languageChanged.connect([this] { retranslate(); });
    update();
    setCurrentPage(0);
    buildMainMenu();
}

void MainWindow::buildContent()
{
    m_window.setTitle(tr("System Monitor"));
    auto root = std::make_unique<Root>(this);
    m_root = root.get();
    m_processes = m_root->addChild<ProcessesPage>(m_monitor, m_selection);
    m_root->processes = m_processes;
    // Over the page, whose top reaches into the header.
    m_root->raiseChild(m_root->header);
    m_window.setContentView(std::move(root));

    m_root->processesButton->onClicked = [this] { setCurrentPage(0); };
    int page = 1;
    for (SummaryCard* card : {m_root->cpu, m_root->memory, m_root->network, m_root->disk}) {
        card->onClicked = [this, page] { setCurrentPage(page); };
        ++page;
    }

    m_contextMenu.clear();
    m_contextMenu.addItem(tr("Details"), [this] { openDetails(); });
    m_contextMenu.addItem(tr("Copy Process ID"), [this] { Clipboard::setText(std::to_string(m_selection.pid)); });
    m_contextMenu.addSeparator();
    m_contextMenu.addItem(tr("Quit"), [this] { confirmEnd(false); });
    m_contextMenu.addItem(tr("Force Quit"), [this] { confirmEnd(true); });

    m_processes->onOpenDetails = [this] { openDetails(); };
    m_processes->onConfirmEnd = [this](bool force) { confirmEnd(force); };
    m_processes->onContextMenu = [this](PointF position) {
        updateContextMenu();
        m_contextMenu.popup(&m_window, position);
    };
}

void MainWindow::buildMainMenu()
{
    m_window.setMainMenu(nullptr);
    m_mainMenu = std::make_unique<Menu>();

    Menu* application = m_mainMenu->addSubmenu(tr("System Monitor"));
    application->setRole(MenuRole::Application);
    application->addItem(tr("About System Monitor"), [this] { openAbout(); });
    application->addSeparator();
    application->addItem(tr("Hide System Monitor"), [this] { m_window.hideApplication(); });
    application->addSeparator();
    const size_t quit = application->addItem(tr("Quit System Monitor"), [] { Application::instance()->quit(); });
    application->setItemKeyEquivalent(quit, "q", ControlModifier);

    Menu* edit = m_mainMenu->addSubmenu(tr("Edit"));
    const size_t find = edit->addItem(tr("Find"), [this] {
        setCurrentPage(0);
        m_processes->focusSearch();
    });
    edit->setItemKeyEquivalent(find, "f", ControlModifier);

    Menu* view = m_mainMenu->addSubmenu(tr("View"));
    fillViewMenu(view);
    // The GPUs may have changed since.
    view->onAboutToShow = [this, view] { fillViewMenu(view); };

    Menu* windowMenu = m_mainMenu->addSubmenu(tr("Window"));
    windowMenu->setRole(MenuRole::Windows);
    windowMenu->addItem(tr("Minimize"), [this] { m_window.minimize(); });
    windowMenu->addItem(tr("Zoom"), [this] { m_window.setMaximized(!m_window.states().maximized); });

    m_window.setMainMenu(m_mainMenu.get());
}

void MainWindow::fillViewMenu(Menu* view)
{
    view->clear();
    for (int page = 0; page < pageCount(); ++page) {
        const size_t item = view->addItem(pageTitle(page), [this, page] { setCurrentPage(page); });
        view->setItemChecked(item, page == m_page);
    }
    view->setItemEnabled(5, !m_monitor.metrics().gpus.empty());
    view->addSeparator();
    static constexpr int kIntervals[] = {1000, 2000, 5000};
    const size_t firstInterval = view->addItem(tr("Update Every Second"), [this] { m_monitor.setInterval(kIntervals[0]); });
    view->addItem(tr("Update Every 2 Seconds"), [this] { m_monitor.setInterval(kIntervals[1]); });
    view->addItem(tr("Update Every 5 Seconds"), [this] { m_monitor.setInterval(kIntervals[2]); });
    for (size_t i = 0; i < 3; ++i)
        view->setItemChecked(firstInterval + i, m_monitor.interval() == kIntervals[i]);
}

int MainWindow::pageCount() const
{
    return 5 + int(std::max<size_t>(1, m_monitor.metrics().gpus.size()));
}

std::string MainWindow::pageTitle(int page) const
{
    if (page < 5)
        return tr(kPageTitles[page]);
    return gpuTitle(size_t(page - 5), m_monitor.metrics().gpus.size());
}

void MainWindow::updateGpuCards()
{
    const size_t count = m_monitor.metrics().gpus.size();
    if (m_root->gpus.size() == count)
        return;
    for (SummaryCard* card : m_root->gpus)
        m_root->column->takeChild(card);
    m_root->gpus.clear();
    for (size_t index = 0; index < count; ++index) {
        auto* card = m_root->column->addChild<SummaryCard>(gpuTitle(index, count), "gpu", accent::pink);
        card->setLayoutHints({.fillWidth = true});
        card->setName(index == 0 ? std::string("gpuSummary") : "gpuSummary" + std::to_string(index + 1));
        const int page = 5 + int(index);
        card->onClicked = [this, page] { setCurrentPage(page); };
        m_root->gpus.push_back(card);
    }
    // The header's title and the range of pages follow the count.
    setCurrentPage(m_page);
}

void MainWindow::openAbout()
{
    if (!m_about) {
        m_about = std::make_unique<AboutDialog>(&m_window);
        m_about->setName(tr("System Monitor"));
        m_about->setDescription(tr("Shows what your computer is doing."));
        m_about->setIconSource("utilities-system-monitor");
    }
    m_about->show();
}

// The views are made again; the page, the scope, the search, the selection
// and an open details window stay.
void MainWindow::retranslate()
{
    const int page = m_page;
    std::optional<Selection> details;
    if (m_details)
        details = m_details->target();
    m_details.reset();
    m_confirm.reset();
    m_resource = nullptr;
    const bool about = m_about && m_about->isShown();
    m_about.reset();
    buildContent();
    buildMainMenu();
    update();
    setCurrentPage(page);
    if (about)
        openAbout();
    m_processes->selectionChanged();
    if (details) {
        m_details = std::make_unique<ProcessDetails>(&m_window, m_monitor, *details);
        m_details->onClosed = [this] { m_details.reset(); };
        m_details->show();
    }
}

MainWindow::~MainWindow() = default;

void MainWindow::setCurrentPage(int page)
{
    page = std::clamp(page, 0, pageCount() - 1);
    m_page = page;
    m_root->content->pageTitle()->setText(pageTitle(page));
    m_root->processesButton->setSelected(page == 0);
    int index = 1;
    for (SummaryCard* card : {m_root->cpu, m_root->memory, m_root->network, m_root->disk})
        card->setSelected(page == index++);
    for (SummaryCard* card : m_root->gpus)
        card->setSelected(page == index++);
    m_processes->setVisible(page == 0);
    // As the Qt version's Loader: made when a resource page opens, gone on the process list.
    if (page == 0 && m_resource) {
        m_root->pages->takeChild(m_resource);
        m_resource = nullptr;
    } else if (page > 0) {
        if (!m_resource)
            m_resource = m_root->pages->addChild<ResourcePage>(m_monitor, page);
        else
            m_resource->setPage(page);
    }
    m_root->requestLayout();
}

void MainWindow::activate()
{
    m_window.show();
    m_window.activate();
}

const ProcessRecord* MainWindow::selectedProcess() const
{
    return m_selection.application ? m_monitor.application(m_selection.pid, m_selection.startTicks)
                                   : m_monitor.process(m_selection.pid, m_selection.startTicks);
}

void MainWindow::openDetails()
{
    if (!selectedProcess())
        return;
    m_details = std::make_unique<ProcessDetails>(&m_window, m_monitor, m_selection);
    m_details->onClosed = [this] { m_details.reset(); };
    m_details->show();
}

void MainWindow::confirmEnd(bool force)
{
    const ProcessRecord* process = selectedProcess();
    if (!process || !Monitor::canManage(*process))
        return;
    const bool application = m_selection.application;
    const std::string name = process->displayName;
    const std::string title = format(force ? tr("Force quit {name}?") : tr("Quit {name}?"), {{"name", name}});
    const char* text = application ? (force ? tr("All of its processes will stop immediately. Unsaved work may be lost.")
                                            : tr("The application will be asked to quit. Unsaved work may be lost."))
                                   : (force ? tr("The process will stop immediately. Unsaved work may be lost.")
                                            : tr("The process will be asked to quit. Unsaved work may be lost."));
    m_confirm = std::make_unique<ConfirmDialog>(&m_window, title, text);
    m_confirm->setConfirmText(force ? tr("Force Quit") : tr("Quit"));
    m_confirm->setDestructive(true);
    m_confirm->onAccepted = [this, target = m_selection, force] {
        const std::string error = target.application ? m_monitor.endApplication(target.pid, target.startTicks, force)
                                                     : m_monitor.endProcess(target.pid, target.startTicks, force);
        if (!error.empty())
            m_toast.show(error);
    };
    m_confirm->show();
}

void MainWindow::updateContextMenu()
{
    const ProcessRecord* process = selectedProcess();
    const bool manage = process && Monitor::canManage(*process);
    m_contextMenu.setItemEnabled(0, process != nullptr);
    m_contextMenu.setItemEnabled(3, manage);
    m_contextMenu.setItemEnabled(4, manage);
}

void MainWindow::update()
{
    const Metrics& metrics = m_monitor.metrics();
    const History& history = m_monitor.history();
    const bool ready = m_monitor.ready();
    const int64_t duration = int64_t(m_monitor.historyDuration()) * 1000;
    m_root->processesButton->setCount(ready ? std::to_string(metrics.processCount) : std::string());

    const auto set = [&](SummaryCard* card, std::string value, std::string subtitle, std::vector<double> values) {
        card->setValue(ready ? std::move(value) : "—");
        card->setSubtitle(ready ? std::move(subtitle) : tr("Collecting data…"));
        card->setHistory(std::move(values), history.timestamps, duration);
    };
    set(m_root->cpu, Monitor::formatPercent(metrics.cpuPercent),
        trn("{n} logical processor", "{n} logical processors", metrics.cores.size()), history.cpuPercent);
    set(m_root->memory, Monitor::formatPercent(metrics.memory.percent),
        Monitor::formatBytes(double(metrics.memory.used)) + " / " + Monitor::formatBytes(double(metrics.memory.total)),
        history.memoryPercent);
    set(m_root->network, "↓ " + Monitor::formatRate(metrics.download), "↑ " + Monitor::formatRate(metrics.upload),
        sumSeries(history.download, history.upload));
    set(m_root->disk, Monitor::formatRate(metrics.diskRead), format(tr("Write {rate}"), {{"rate", Monitor::formatRate(metrics.diskWrite)}}),
        sumSeries(history.diskRead, history.diskWrite));
    updateGpuCards();
    for (size_t index = 0; index < m_root->gpus.size(); ++index) {
        const Gpu& gpu = metrics.gpus[index];
        const std::string temperature = Monitor::formatTemperature(std::max(0.0, gpu.temperature));
        std::string subtitle = gpu.hasBusy && gpu.hasTemperature ? temperature : gpu.name;
        if (!gpu.active)
            subtitle = tr("Powered off");
        std::vector<double> values;
        // The history lists the GPUs in the same order.
        if (index < history.gpus.size())
            values = gpu.hasBusy ? history.gpus[index].percent : history.gpus[index].temperature;
        set(m_root->gpus[index], gpu.hasBusy ? Monitor::formatPercent(gpu.busy) : gpu.active ? temperature : "—",
            std::move(subtitle), std::move(values));
    }

    m_root->error->setText(m_monitor.error());
    m_root->error->setVisible(!m_monitor.error().empty());
    m_root->requestLayout();
}

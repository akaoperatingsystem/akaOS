// SPDX-FileCopyrightText: 2026 Reion Wong <reionwong@gmail.com>
// SPDX-License-Identifier: BSD-3-Clause

#include "views/historygraph.h"
#include "icons.h"
#include "mainwindow.h"
#include "monitor.h"
#include "processdetails.h"
#include "processlist.h"
#include "procreader.h"
#include "resourcepage.h"

#include "base/event_loop.h"
#include "base/timer.h"
#include "ui/application.h"
#include "ui/icon.h"
#include "ui/clipboard.h"
#include "ui/dialog_window.h"
#include "ui/header_button.h"
#include "ui/keys.h"
#include "ui/label.h"
#include "ui/list_view.h"
#include "ui/segmented_control.h"
#include "ui/test_input.h"
#include "ui/text_area.h"
#include "ui/text_field.h"
#include "ui/theme.h"
#include "ui/window.h"

#include <gtest/gtest.h>

#include <algorithm>
#include <cmath>
#include <ctime>
#include <typeinfo>
#include <filesystem>
#include <fstream>
#include <unistd.h>
#include <cstdio>
#include <sys/wait.h>
#include <signal.h>

using namespace onyx;
using namespace onyx::ui;
using namespace std::chrono_literals;

namespace {

bool runUntil(const std::function<bool()>& condition, std::chrono::milliseconds timeout = 5000ms)
{
    if (condition())
        return true;
    base::EventLoop& loop = Application::instance()->loop();
    base::Timer poll;
    poll.onTimeout = [&] {
        if (condition())
            loop.quit();
    };
    poll.start(5ms);
    base::Timer deadline;
    deadline.setSingleShot(true);
    deadline.onTimeout = [&] { loop.quit(); };
    deadline.start(timeout);
    loop.run();
    return condition();
}

View* find(View* view, const std::string& name)
{
    if (!view)
        return nullptr;
    if (view->name() == name)
        return view;
    for (const auto& child : view->children()) {
        if (View* found = find(child.get(), name))
            return found;
    }
    return nullptr;
}

RectF windowRect(const View* view)
{
    const PointF topLeft = view->mapToWindow({});
    return {topLeft.x, topLeft.y, view->geometry().width, view->geometry().height};
}

PointF center(const View* view)
{
    const RectF rect = windowRect(view);
    return {rect.x + rect.width / 2, rect.y + rect.height / 2};
}

// A window with its first sample in, at the given size.
struct Fixture
{
    explicit Fixture(SizeF size = {1040, 700}, ApplicationLookup lookup = {}, std::shared_ptr<ProcReader> reader = {})
        : monitor(std::move(lookup), {}, std::move(reader))
        , window(monitor)
    {
        window.window().setScale(1.5);
        window.window().resize(size);
        EXPECT_TRUE(runUntil([this] { return monitor.ready(); }));
        layout();
    }

    void layout() { window.window().grab(); }
    View* root() { return window.window().contentView(); }
    View* view(const std::string& name) { return find(root(), name); }

    Monitor monitor;
    MainWindow window;
};

// The texts of the visible labels under the view.
void visibleTexts(const View* view, std::vector<std::string>* texts)
{
    if (!view->isVisible())
        return;
    if (const auto* label = dynamic_cast<const Label*>(view))
        texts->push_back(label->text());
    for (const auto& child : view->children())
        visibleTexts(child.get(), texts);
}

bool showsText(const View* view, const std::string& text)
{
    std::vector<std::string> texts;
    if (view)
        visibleTexts(view, &texts);
    return std::find(texts.begin(), texts.end(), text) != texts.end();
}

// A /sys holding only graphics cards, each a file tree of name, activity and power.
class GpuSysFixture
{
public:
    GpuSysFixture()
    {
        std::string pattern = (std::filesystem::temp_directory_path() / "monitor-ui-test-XXXXXX").string();
        m_path = mkdtemp(pattern.data());
    }
    ~GpuSysFixture() { std::filesystem::remove_all(m_path); }

    void addCard(const std::string& card, const std::string& name, int busy, bool primary)
    {
        const std::string device = m_path + "/class/drm/" + card + "/device";
        write(device + "/product_name", name + "\n");
        write(device + "/gpu_busy_percent", std::to_string(busy) + "\n");
        write(device + "/boot_vga", primary ? "1\n" : "0\n");
        write(device + "/hwmon/hwmon0/power1_input", "9000000\n");
    }
    std::shared_ptr<ProcReader> reader() const { return std::make_shared<ProcReader>("/proc", m_path); }

private:
    static void write(const std::string& path, const std::string& contents)
    {
        std::filesystem::create_directories(std::filesystem::path(path).parent_path());
        std::ofstream(path) << contents;
    }

    std::string m_path;
};

std::string ownProgram()
{
    return std::filesystem::canonical("/proc/self/exe").string();
}

} // namespace

TEST(UiTest, ResourcePages)
{
    for (const bool dark : {false, true}) {
        Theme::setCurrent(dark ? Theme::dark() : Theme::light());
        Fixture fixture;
        for (const SizeF size : {SizeF{1040, 700}, SizeF{840, 600}}) {
            fixture.window.window().resize(size);
            for (int page = 0; page <= 5; ++page) {
                fixture.window.setCurrentPage(page);
                fixture.layout();
                if (page == 0)
                    continue;
                View* chart = fixture.view("resourceChart");
                ASSERT_NE(chart, nullptr);
                EXPECT_GT(chart->geometry().width, 400);
                EXPECT_EQ(std::lround(windowRect(chart).x), 252);
                auto* graph = static_cast<HistoryGraph*>(fixture.view("historyGraph"));
                View* scale = fixture.view("chartScaleLabel");
                ASSERT_TRUE(graph && scale);
                EXPECT_GE(windowRect(graph).y - windowRect(scale).bottom(), 9.5);
                if (page == 1) {
                    graph->setValues({100, 100, 100});
                    graph->setTimestamps({0, 30000, 60000});
                    EXPECT_EQ(graph->effectiveMaximum(), 100.0);
                    EXPECT_EQ(size.width - windowRect(chart).right(), 12);
                }
            }
        }
    }
    Theme::setCurrent(Theme::light());
}

TEST(UiTest, KeyboardAndSelection)
{
    Fixture fixture;
    MainWindow& window = fixture.window;
    TestInput::setKeyboardFocus(window.window(), true);
    ProcessesPage* page = window.processesPage();
    auto* scope = static_cast<SegmentedControl*>(fixture.view("processScope"));
    auto* search = static_cast<TextField*>(fixture.view("processSearch"));
    ASSERT_TRUE(scope && search);
    const auto segment = [scope](int index) {
        return windowRect(scope).topLeft() + PointF{scope->geometry().width * (index + 0.5) / 3, 18};
    };
    TestInput::click(window.window(), segment(2));
    EXPECT_EQ(fixture.monitor.scope(), 2);
    TestInput::click(window.window(), segment(1));
    EXPECT_EQ(fixture.monitor.scope(), 1);

    window.setCurrentPage(2);
    TestInput::typeKey(window.window(), 'f', ControlModifier);
    EXPECT_EQ(window.currentPage(), 0);
    EXPECT_TRUE(search->hasFocus());
    TestInput::typeText(window.window(), std::to_string(getpid()));
    ASSERT_TRUE(runUntil([&] { return fixture.monitor.processes().count() > 0; }));
    fixture.layout();
    TestInput::click(window.window(), windowRect(page->listView()).topLeft() + PointF{80, 18});
    ASSERT_NE(window.selectedProcess(), nullptr);
    EXPECT_EQ(window.selectedProcess()->pid, getpid());
    fixture.monitor.sortBy("memory");
    EXPECT_EQ(window.selectedProcess()->pid, getpid());

    // Escape while searching clears the search and returns to the list.
    search->setFocus();
    TestInput::typeKey(window.window(), key::Escape);
    EXPECT_TRUE(search->text().empty());
    EXPECT_TRUE(page->listView()->hasFocus());

    search->setText(std::to_string(getpid()));
    fixture.layout();
    // The clear button sits 12 from the field's end.
    const RectF field = windowRect(search);
    TestInput::click(window.window(), {field.right() - 12 - 7, field.y + field.height / 2});
    EXPECT_TRUE(search->text().empty());

    // Up and Down move the selection; Return opens the details.
    fixture.layout();
    TestInput::click(window.window(), windowRect(page->listView()).topLeft() + PointF{80, 18});
    const int first = window.selectedProcess() ? window.selectedProcess()->pid : 0;
    TestInput::typeKey(window.window(), key::Down);
    ASSERT_NE(window.selectedProcess(), nullptr);
    EXPECT_NE(window.selectedProcess()->pid, first);
    TestInput::typeKey(window.window(), key::Up);
    EXPECT_EQ(window.selectedProcess()->pid, first);
    TestInput::typeKey(window.window(), key::Return);
    ASSERT_NE(window.details(), nullptr);
    ASSERT_NE(window.details()->window(), nullptr);
}

TEST(UiTest, ContextMenu)
{
    Fixture fixture;
    MainWindow& window = fixture.window;
    auto* search = static_cast<TextField*>(fixture.view("processSearch"));
    search->setText(std::to_string(getpid()));
    search->onTextChanged();
    ASSERT_TRUE(runUntil([&] { return window.processesPage()->list().count() > 0; }));
    fixture.layout();
    TestInput::click(window.window(), windowRect(window.processesPage()->listView()).topLeft() + PointF{80, 20},
                     MouseButton::Right);
    EXPECT_TRUE(window.contextMenu().isOpen());
    ASSERT_NE(window.selectedProcess(), nullptr);
    EXPECT_EQ(window.selectedProcess()->pid, getpid());
    // The monitor's own process is never offered for quitting.
    EXPECT_FALSE(Monitor::canManage(*window.selectedProcess()));
    EXPECT_FALSE(fixture.view("endProcessButton")->isEnabled());
    window.contextMenu().close();
    Clipboard::setText({});
    TestInput::click(window.window(), windowRect(window.processesPage()->listView()).topLeft() + PointF{80, 20},
                     MouseButton::Right);
    ASSERT_TRUE(window.contextMenu().isOpen());
    Window* menu = window.contextMenu().window();
    // Down to the second row, Copy Process ID.
    TestInput::typeKey(window.window(), key::Down);
    TestInput::typeKey(window.window(), key::Down);
    TestInput::typeKey(window.window(), key::Return);
    (void)menu;
    std::string copied;
    Clipboard::requestText([&copied](std::string text) { copied = std::move(text); });
    EXPECT_EQ(copied, std::to_string(getpid()));
    EXPECT_FALSE(window.contextMenu().isOpen());
}

TEST(UiTest, ApplicationView)
{
    const std::string program = ownProgram();
    ApplicationLookup lookup;
    lookup.resolve = [program](const std::string& name, const std::string& path) -> std::optional<DesktopApplication> {
        if (path == program || name == std::filesystem::path(program).filename().string())
            return DesktopApplication{std::filesystem::path(program).filename().string(), "Fixture Application", {}};
        return std::nullopt;
    };
    lookup.byId = [program](const std::string& id) -> std::optional<DesktopApplication> {
        if (id == std::filesystem::path(program).filename().string())
            return DesktopApplication{id, "Fixture Application", {}};
        return std::nullopt;
    };
    Fixture fixture({1040, 700}, lookup);
    MainWindow& window = fixture.window;
    auto* scope = static_cast<SegmentedControl*>(fixture.view("processScope"));
    TestInput::click(window.window(), windowRect(scope).topLeft() + PointF{scope->geometry().width / 6, 18});
    EXPECT_EQ(fixture.monitor.scope(), 0);
    auto* search = static_cast<TextField*>(fixture.view("processSearch"));
    search->setText("Fixture Application");
    search->onTextChanged();
    ASSERT_TRUE(runUntil([&] { return fixture.monitor.applications().count() == 1; }));
    fixture.layout();
    TestInput::click(window.window(), windowRect(window.processesPage()->listView()).topLeft() + PointF{80, 20},
                     MouseButton::Right);
    ASSERT_TRUE(window.contextMenu().isOpen());
    ASSERT_NE(window.selectedProcess(), nullptr);
    EXPECT_EQ(window.selectedProcess()->pid, getpid());
    window.contextMenu().close();
    EXPECT_FALSE(fixture.view("endProcessButton")->isEnabled());
    window.openDetails();
    ASSERT_NE(window.details(), nullptr);
    EXPECT_EQ(window.selectedProcess()->members.size(), 1u);

    // The application's processes in a card sized to them, its last card.
    Window* dialog = window.details()->window();
    ASSERT_NE(dialog, nullptr);
    dialog->setScale(1.5);
    dialog->grab();
    View* root = dialog->contentView();
    auto* members = static_cast<ListView*>(find(root, "detailsMembers"));
    ASSERT_NE(members, nullptr);
    EXPECT_EQ(members->rowCount(), 1u);
    // The column titles over one row of 36.
    EXPECT_EQ(windowRect(members->parent()).height, 28 + 36);
    EXPECT_EQ(find(root, "detailsProcess"), nullptr);
    EXPECT_EQ(windowRect(members->parent()).x, 16);
    EXPECT_EQ(windowRect(members->parent()).right(), 480 - 16);
    EXPECT_NEAR(dialog->size().height - windowRect(members->parent()).bottom(), 16, 1);
    // Seven rows of processes at most.
    EXPECT_LE(dialog->size().height, 626);
}

TEST(UiTest, LanguageChangeKeepsWhereTheUserWas)
{
    Fixture fixture;
    MainWindow& window = fixture.window;
    auto* search = static_cast<TextField*>(fixture.view("processSearch"));
    search->setText("onyx");
    search->onTextChanged();
    window.setCurrentPage(3);
    fixture.layout();
    const View* before = fixture.view("processSearch");

    Application::instance()->languageChanged.emit();
    fixture.layout();
    EXPECT_NE(fixture.view("processSearch"), before);
    EXPECT_EQ(window.currentPage(), 3);
    ASSERT_NE(fixture.view("resourceChart"), nullptr);
    EXPECT_EQ(static_cast<TextField*>(fixture.view("processSearch"))->text(), "onyx");
    EXPECT_EQ(fixture.monitor.processes().search(), "onyx");
}

TEST(UiTest, TimestampedGraph)
{
    Window window;
    window.resize({202, 104});
    auto graph = std::make_unique<HistoryGraph>();
    HistoryGraph* view = graph.get();
    window.setContentView(std::move(graph));
    window.setBackgroundColor(Color::rgb(0xFFFFFF));
    view->setColor(Color::rgb(0xFF0000));
    view->setDuration(10000);
    view->setValues({0, 0, 100, 0});
    view->setTimestamps({0, 1000, 3000, 10000});
    const Image image = window.grab();
    int left = image.width();
    int right = -1;
    for (int y = 0; y < 6; ++y) {
        for (int x = 0; x < image.width(); ++x) {
            const Color pixel = image.pixel(x, y);
            if (pixel.r > 200 && pixel.g < 120) {
                left = std::min(left, x);
                right = std::max(right, x);
            }
        }
    }
    ASSERT_GE(right, left);
    // The peak occurred seven seconds ago in a ten-second window.
    EXPECT_LT(std::abs((left + right) / 2.0 - 61.0), 5);
}

TEST(UiTest, MeasuredAlignment)
{
    Fixture fixture;
    View* pageTitle = fixture.view("pageTitle");
    ASSERT_TRUE(pageTitle);
    EXPECT_EQ(std::lround(windowRect(pageTitle).x), 252);

    View* search = fixture.view("processSearch");
    const double searchCenter = center(search).y;

    View* endButton = fixture.view("endProcessButton");
    View* table = fixture.view("processTable");
    View* list = fixture.view("processList");
    ASSERT_TRUE(endButton && table && list);
    const RectF action = windowRect(endButton);
    EXPECT_EQ(action.height, search->geometry().height);
    EXPECT_NEAR(action.y + action.height / 2, searchCenter, 0.01);
    EXPECT_EQ(action.right(), windowRect(table).right());
    EXPECT_EQ(action.width, action.height);
    View* actionIcon = fixture.view("endProcessIcon");
    ASSERT_NE(actionIcon, nullptr);
    EXPECT_EQ(actionIcon->geometry().size(), (SizeF{16, 16}));
    EXPECT_NEAR(center(actionIcon).x, action.x + action.width / 2, 0.01);
    EXPECT_NEAR(center(actionIcon).y, searchCenter, 0.01);
    // The list's scroll bar is at the window's edge, beside the table.
    EXPECT_EQ(windowRect(list).right(), fixture.window.window().size().width);
    for (const char* name : {"cpuSummary", "memorySummary", "networkSummary", "diskSummary"}) {
        View* summary = fixture.view(name);
        ASSERT_NE(summary, nullptr);
        EXPECT_EQ(std::lround(windowRect(summary).x), 12);
        EXPECT_EQ(summary->geometry().width, 216);
        EXPECT_EQ(summary->geometry().height, 96);
    }
}

TEST(UiTest, PagesFromTheKeyboard)
{
    Fixture fixture;
    MainWindow& window = fixture.window;
    TestInput::setKeyboardFocus(window.window(), true);
    // Space on a focused card opens its page; Escape returns to the processes.
    fixture.view("memorySummary")->setFocus(FocusReason::Keyboard);
    TestInput::typeKey(window.window(), key::Space);
    EXPECT_EQ(window.currentPage(), 2);
    EXPECT_NE(window.resourcePage(), nullptr);
    TestInput::typeKey(window.window(), key::Escape);
    EXPECT_EQ(window.currentPage(), 0);
    EXPECT_EQ(window.resourcePage(), nullptr);
    // Escape on the process list with nothing searched does nothing.
    window.processesPage()->listView()->setFocus();
    TestInput::typeKey(window.window(), key::Escape);
    EXPECT_EQ(window.currentPage(), 0);
    // Ctrl+F from a resource page shows the processes and their search.
    window.setCurrentPage(4);
    TestInput::typeKey(window.window(), 'f', ControlModifier);
    EXPECT_EQ(window.currentPage(), 0);
    EXPECT_TRUE(fixture.view("processSearch")->hasFocus());
}

TEST(UiTest, ColumnHeadersSort)
{
    Fixture fixture;
    MainWindow& window = fixture.window;
    ProcessList& processes = fixture.monitor.processes();
    View* table = fixture.view("processTable");
    ASSERT_NE(table, nullptr);
    // PID is the last column; a click sorts it up, another down.
    const RectF rect = windowRect(table);
    TestInput::click(window.window(), {rect.right() - 20, rect.y + 15});
    EXPECT_EQ(processes.sortColumn(), "pid");
    EXPECT_TRUE(processes.ascending());
    TestInput::click(window.window(), {rect.right() - 20, rect.y + 15});
    EXPECT_FALSE(processes.ascending());
    // Name sorts up first.
    TestInput::click(window.window(), {rect.x + 30, rect.y + 15});
    EXPECT_EQ(processes.sortColumn(), "name");
    EXPECT_TRUE(processes.ascending());
    EXPECT_EQ(fixture.monitor.applications().sortColumn(), "name");
}

TEST(UiTest, WindowShowsItsMenusInTheMenuBar)
{
    Fixture fixture;
    MainWindow& window = fixture.window;
    Menu* menu = window.window().mainMenu();
    ASSERT_TRUE(menu);
    const std::vector<MenuRole> roles{MenuRole::Application, MenuRole::None, MenuRole::None, MenuRole::Windows};
    for (size_t i = 0; i < roles.size(); ++i) {
        ASSERT_TRUE(menu->submenu(i)) << i;
        EXPECT_EQ(menu->submenu(i)->role(), roles[i]) << i;
    }
    EXPECT_FALSE(menu->submenu(roles.size()));

    Application::instance()->languageChanged.emit();
    ASSERT_TRUE(window.window().mainMenu());
    EXPECT_EQ(window.window().mainMenu()->submenu(0)->role(), MenuRole::Application);
}

TEST(UiTest, ViewMenuChoosesPageAndInterval)
{
    Fixture fixture;
    MainWindow& window = fixture.window;
    Menu* view = window.window().mainMenu()->submenu(2);
    ASSERT_TRUE(view);
    view->popup(&window.window(), {300, 100});
    ASSERT_TRUE(view->isOpen());
    TestInput::typeKey(*view->window(), key::Down);
    TestInput::typeKey(*view->window(), key::Down);
    TestInput::typeKey(*view->window(), key::Down);
    TestInput::typeKey(*view->window(), key::Return);
    EXPECT_EQ(window.currentPage(), 2);
    view->close();

    view->popup(&window.window(), {300, 100});
    ASSERT_TRUE(view->isOpen());
    TestInput::typeKey(*view->window(), key::End);
    TestInput::typeKey(*view->window(), key::Return);
    EXPECT_EQ(fixture.monitor.interval(), 5000);
    view->close();
}

TEST(UiTest, DetailsSize)
{
    Fixture fixture;
    MainWindow& window = fixture.window;
    auto* search = static_cast<TextField*>(fixture.view("processSearch"));
    search->setText(std::to_string(getpid()));
    search->onTextChanged();
    ASSERT_TRUE(runUntil([&] { return window.processesPage()->list().count() > 0; }));
    fixture.layout();
    TestInput::click(window.window(), windowRect(window.processesPage()->listView()).topLeft() + PointF{80, 18},
                     MouseButton::Left);
    window.openDetails();
    ASSERT_NE(window.details(), nullptr);
    Window* dialog = window.details()->window();
    ASSERT_NE(dialog, nullptr);
    dialog->setScale(1.5);
    dialog->grab();
    // As tall as its content: 644 at most, with three lines of command.
    EXPECT_EQ(dialog->size().width, 480);
    EXPECT_LE(dialog->size().height, 644);
    View* root = dialog->contentView();
    View* activity = find(root, "detailsActivity");
    View* process = find(root, "detailsProcess");
    ASSERT_TRUE(activity && process);
    EXPECT_EQ(find(root, "detailsMembers"), nullptr);
    // Every card keeps the dialog's 16 to its sides, 12 below the 40 header
    // row and between them, and the last one ends 16 above the bottom.
    for (const View* card : {activity, process}) {
        EXPECT_EQ(windowRect(card).x, 16);
        EXPECT_EQ(windowRect(card).right(), 480 - 16);
    }
    // CPU, memory and five more rows of 36.
    EXPECT_EQ(windowRect(activity).height, 7 * 36);
    EXPECT_NEAR(windowRect(activity).y, 42 + 8 + 40 + 12, 0.5);
    EXPECT_NEAR(windowRect(process).y - windowRect(activity).bottom(), 12, 0.5);
    EXPECT_NEAR(dialog->size().height - windowRect(process).bottom(), 16, 1);

    auto* command = static_cast<TextArea*>(find(root, "detailsCommand"));
    ASSERT_NE(command, nullptr);
    EXPECT_NE(command->text().find(std::filesystem::path(ownProgram()).filename().string()), std::string::npos);
    EXPECT_GT(windowRect(command).height, 0);
    auto* subtitle = static_cast<Label*>(find(root, "detailsSubtitle"));
    ASSERT_NE(subtitle, nullptr);
    EXPECT_EQ(subtitle->text().rfind("PID " + std::to_string(getpid()), 0), 0u);
}

// Whether the strip holds anything but one colour, as a shown scroll bar does.
static bool stripInked(const Image& image, int x0, int y0, int x1, int y1)
{
    const Color first = image.pixel(x0, y0);
    for (int y = y0; y < y1; ++y) {
        for (int x = x0; x < x1; ++x) {
            if (!(image.pixel(x, y) == first))
                return true;
        }
    }
    return false;
}

TEST(UiTest, ResourcePageScrollBarHidden)
{
    Fixture fixture({840, 500});
    MainWindow& window = fixture.window;
    const double scale = window.window().scale();
    const int right = int(std::lround(840 * scale));
    // Opening a page lays it out without scrolling it, so its bar stays hidden.
    for (int page = 1; page <= 5; ++page) {
        window.setCurrentPage(page);
        const Image image = window.window().grab();
        EXPECT_FALSE(stripInked(image, right - int(8 * scale), int(60 * scale), right, int(480 * scale))) << page;
    }
    window.setCurrentPage(1);
    fixture.layout();
    ScrollEvent step;
    step.deltaY = 40;
    step.value120Y = 120;
    TestInput::scroll(window.window(), {500, 300}, step);
    // Once the bar has faded in.
    timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    const uint64_t later = uint64_t(now.tv_sec) * 1000000000 + uint64_t(now.tv_nsec) + 400000000;
    window.window().grab();
    const Image scrolled = window.window().grab(later);
    EXPECT_TRUE(stripInked(scrolled, right - int(8 * scale), int(60 * scale), right, int(480 * scale)));
}

TEST(UiTest, QuitErrorShowsToast)
{
    // A process of the user's own, found by its unique command line.
    pid_t child = fork();
    if (child == 0) {
        execl("/usr/bin/sleep", "sleep", "31337", nullptr);
        _exit(127);
    }
    Fixture fixture;
    MainWindow& window = fixture.window;
    auto* search = static_cast<TextField*>(fixture.view("processSearch"));
    search->setText("sleep 31337");
    ASSERT_TRUE(runUntil([&] { return window.processesPage()->list().count() > 0; }));
    fixture.layout();
    TestInput::click(window.window(), windowRect(window.processesPage()->listView()).topLeft() + PointF{80, 18});
    ASSERT_NE(window.selectedProcess(), nullptr);
    window.confirmEnd(false);
    ASSERT_NE(window.confirmDialog(), nullptr);
    kill(child, SIGKILL);
    waitpid(child, nullptr, 0);
    const Image before = window.window().grab();
    window.confirmDialog()->onAccepted();
    // The process is gone: the error goes to a toast over the bottom centre.
    ASSERT_FALSE(window.window().overlay()->children().empty());
    timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    const uint64_t later = uint64_t(now.tv_sec) * 1000000000 + uint64_t(now.tv_nsec) + 600000000;
    window.window().grab();
    const Image after = window.window().grab(later);
    const int x0 = after.width() / 2 - 60;
    const int y0 = after.height() - int(60 * window.window().scale());
    int changed = 0;
    for (int y = y0; y < after.height(); ++y) {
        for (int x = x0; x < x0 + 120; ++x)
            changed += !(after.pixel(x, y) == before.pixel(x, y));
    }
    EXPECT_GT(changed, 500);
}

// The view itself when named, else the nearest named ancestor and the class of the view.
static std::string focusName(const View* view)
{
    if (!view)
        return "(none)";
    if (!view->name().empty())
        return view->name();
    for (const View* parent = view->parent(); parent; parent = parent->parent()) {
        if (!parent->name().empty())
            return parent->name() + "/" + typeid(*view).name();
    }
    return typeid(*view).name();
}

TEST(UiTest, TabOrder)
{
    Fixture fixture;
    MainWindow& window = fixture.window;
    TestInput::setKeyboardFocus(window.window(), true);
    // As Qt's chain: the cards, the scope's three buttons, the search field,
    // then the six column titles.
    std::vector<std::string> stops;
    for (int i = 0; i < 15; ++i) {
        TestInput::typeKey(window.window(), key::Tab);
        stops.push_back(focusName(window.window().focusView()));
    }
    const std::vector<std::string> cards{"cpuSummary", "memorySummary", "networkSummary", "diskSummary", "gpuSummary"};
    const size_t first = fixture.monitor.metrics().gpuAvailable ? 5 : 4;
    for (size_t i = 0; i < first; ++i)
        EXPECT_EQ(stops[i], cards[i]) << i;
    for (size_t i = first; i < first + 3; ++i)
        EXPECT_EQ(stops[i].substr(0, 13), "processScope/") << i;
    EXPECT_EQ(stops[first + 3], "processSearch");
    for (size_t i = first + 4; i < first + 10 && i < stops.size(); ++i)
        EXPECT_EQ(stops[i].substr(0, 13), "processTable/") << i;
}

TEST(UiTest, OneCardPerGpu)
{
    GpuSysFixture single;
    single.addCard("card0", "Only Graphics", 25, true);
    {
        Fixture fixture({1040, 700}, {}, single.reader());
        ASSERT_EQ(fixture.monitor.metrics().gpus.size(), 1u);
        EXPECT_TRUE(showsText(fixture.view("gpuSummary"), "GPU"));
        EXPECT_EQ(fixture.view("gpuSummary2"), nullptr);
        fixture.window.setCurrentPage(5);
        fixture.layout();
        EXPECT_TRUE(showsText(fixture.view("pageTitle"), "GPU"));
        // The rows a card has no source for stay hidden.
        EXPECT_TRUE(showsText(fixture.view("resourcePage"), "Power"));
        EXPECT_TRUE(showsText(fixture.view("resourcePage"), "9.0 W"));
        EXPECT_FALSE(showsText(fixture.view("resourcePage"), "Video encoder"));
        EXPECT_FALSE(showsText(fixture.view("resourcePage"), "Memory clock"));
    }

    // Several GPUs are numbered in their order, the boot display's first, and each has a page of its own.
    GpuSysFixture several;
    several.addCard("card0", "Discrete Graphics", 70, false);
    several.addCard("card1", "Integrated Graphics", 40, true);
    Fixture fixture({1040, 700}, {}, several.reader());
    MainWindow& window = fixture.window;
    ASSERT_EQ(fixture.monitor.metrics().gpus.size(), 2u);
    ASSERT_EQ(fixture.monitor.history().gpus.size(), 2u);
    EXPECT_EQ(fixture.monitor.history().gpus[1].id, "card0");
    View* first = fixture.view("gpuSummary");
    View* second = fixture.view("gpuSummary2");
    ASSERT_TRUE(first && second);
    EXPECT_TRUE(showsText(first, "GPU 1"));
    EXPECT_TRUE(showsText(first, "40.0%"));
    EXPECT_TRUE(showsText(second, "GPU 2"));
    EXPECT_TRUE(showsText(second, "70.0%"));

    TestInput::setKeyboardFocus(window.window(), true);
    second->setFocus(FocusReason::Keyboard);
    TestInput::typeKey(window.window(), key::Space);
    fixture.layout();
    EXPECT_EQ(window.currentPage(), 6);
    EXPECT_TRUE(showsText(fixture.view("pageTitle"), "GPU 2"));
    View* page = fixture.view("resourcePage");
    EXPECT_TRUE(showsText(page, "Discrete Graphics"));
    EXPECT_TRUE(showsText(page, "70.0%"));
    EXPECT_FALSE(showsText(page, "Integrated Graphics"));

    TestInput::typeKey(window.window(), key::Escape);
    Menu* view = window.window().mainMenu()->submenu(2);
    ASSERT_TRUE(view);
    view->popup(&window.window(), {300, 100});
    ASSERT_TRUE(view->isOpen());
    // Processes, CPU, Memory, Network, Disk, GPU 1, then GPU 2.
    for (int row = 0; row < 7; ++row)
        TestInput::typeKey(*view->window(), key::Down);
    TestInput::typeKey(*view->window(), key::Return);
    EXPECT_EQ(window.currentPage(), 6);
    view->close();
    fixture.layout();
    EXPECT_TRUE(showsText(fixture.view("pageTitle"), "GPU 2"));
    EXPECT_TRUE(showsText(fixture.view("resourcePage"), "Discrete Graphics"));
}

int main(int argc, char** argv)
{
    testing::InitGoogleTest(&argc, argv);
    Application application(argc, argv, Application::Platform::Headless);
    for (const auto& [name, svg] : embeddedIcons())
        Icon::registerGlyph(std::string(name), std::string(svg));
    return RUN_ALL_TESTS();
}

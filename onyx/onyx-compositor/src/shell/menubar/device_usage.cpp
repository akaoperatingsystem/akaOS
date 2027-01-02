// Copyright 2026 Reion Wong <reionwong@gmail.com>
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "shell/menubar/device_usage.h"

#include <algorithm>
#include <cerrno>
#include <climits>
#include <cstring>
#include <fstream>
#include <optional>
#include <tuple>

#include <dirent.h>
#include <sys/epoll.h>
#include <sys/inotify.h>
#include <unistd.h>

#include "base/event_loop.h"
#include "core/main_loop.h"
#include "shell/common/task_manager.h"

namespace onyx::shell {

static uint32_t toId(const std::string &text)
{
    if (text.empty() || text.size() > 10)
        return 0;
    uint64_t value = 0;
    for (char c : text) {
        if (c < '0' || c > '9')
            return 0;
        value = value * 10 + uint64_t(c - '0');
    }
    return value <= UINT32_MAX ? uint32_t(value) : 0;
}

/* akaOS gates microphone capture off by default and omits PipeWire/WirePlumber.
 * Keep the capture-monitor interface intact with zero active audio captures. */
struct PipeWireCapture::Proxy {};
struct PipeWireCapture::Hooks {};

PipeWireCapture::PipeWireCapture()
    : m_hooks(std::make_unique<Hooks>())
    , m_retry(core::mainLoop())
{
}

PipeWireCapture::~PipeWireCapture()
{
    *m_alive = false;
    m_retry.stop();
}

void PipeWireCapture::failSoon() {}
void PipeWireCapture::connectToDaemon() {}
void PipeWireCapture::disconnectFromDaemon() {}
void PipeWireCapture::iterate() {}
void PipeWireCapture::fail() {}
void PipeWireCapture::addGlobal(uint32_t, const char *, uint32_t, const void *) {}
void PipeWireCapture::removeGlobal(uint32_t) {}
void PipeWireCapture::scheduleUpdate() {}
void PipeWireCapture::update() {}
DeviceUse PipeWireCapture::useOf(const Proxy *, DeviceUse::Kind kind) const
{
    DeviceUse use;
    use.kind = kind;
    return use;
}

static bool isVideoDevice(const char *name)
{
    if (std::strncmp(name, "video", 5) != 0 || !name[5])
        return false;
    for (const char *c = name + 5; *c; ++c) {
        if (*c < '0' || *c > '9')
            return false;
    }
    return true;
}

VideoDeviceWatch::VideoDeviceWatch(std::string deviceDirectory, std::string processDirectory)
    : m_processDirectory(std::move(processDirectory))
    , m_settle(core::mainLoop())
{
    char resolved[PATH_MAX];
    m_deviceDirectory = realpath(deviceDirectory.c_str(), resolved) ? std::string(resolved) : deviceDirectory;
    m_settle.setSingleShot(true);
    m_settle.onTimeout = [this] { scan(); };
    m_fd = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
    if (m_fd < 0)
        return;
    m_directoryWatch =
            inotify_add_watch(m_fd, m_deviceDirectory.c_str(), IN_CREATE | IN_DELETE | IN_MOVED_TO | IN_MOVED_FROM);
    m_watch = core::mainLoop()->watch(m_fd, EPOLLIN, [this](uint32_t) { readEvents(); });
    watchDevices();
    scan();
}

VideoDeviceWatch::~VideoDeviceWatch()
{
    if (m_watch)
        core::mainLoop()->unwatch(m_watch);
    if (m_fd >= 0)
        close(m_fd);
}

void VideoDeviceWatch::readEvents()
{
    alignas(inotify_event) char buffer[4096];
    bool devicesChanged = false;
    bool accessed = false;
    for (;;) {
        const ssize_t length = read(m_fd, buffer, sizeof(buffer));
        if (length <= 0)
            break;
        for (ssize_t offset = 0; offset < length;) {
            const auto *event = reinterpret_cast<const inotify_event *>(buffer + offset);
            offset += ssize_t(sizeof(inotify_event) + event->len);
            if (event->wd == m_directoryWatch) {
                if (event->len > 0 && isVideoDevice(event->name))
                    devicesChanged = true;
            } else if (event->mask & IN_IGNORED) {
                m_devices.erase(event->wd);
                devicesChanged = true;
            } else {
                accessed = true;
            }
        }
    }
    if (devicesChanged)
        watchDevices();
    if ((devicesChanged || accessed) && !m_settle.isActive())
        m_settle.start(kSettleDelay);
}

void VideoDeviceWatch::watchDevices()
{
    DIR *directory = opendir(m_deviceDirectory.c_str());
    if (!directory)
        return;
    while (const dirent *entry = readdir(directory)) {
        if (!isVideoDevice(entry->d_name))
            continue;
        const std::string path = m_deviceDirectory + '/' + entry->d_name;
        // A device already watched keeps its descriptor: inotify returns it again.
        const int watch = inotify_add_watch(m_fd, path.c_str(), IN_OPEN | IN_CLOSE_WRITE | IN_CLOSE_NOWRITE);
        if (watch >= 0)
            m_devices[watch] = path;
    }
    closedir(directory);
}

void VideoDeviceWatch::scan()
{
    std::vector<std::string> devices;
    for (const auto &[watch, path] : m_devices)
        devices.push_back(path);
    DeviceUses uses;
    DIR *processes = devices.empty() ? nullptr : opendir(m_processDirectory.c_str());
    while (processes) {
        const dirent *process = readdir(processes);
        if (!process)
            break;
        const uint32_t pid = toId(process->d_name);
        if (!pid)
            continue;
        const std::string descriptors = m_processDirectory + '/' + process->d_name + "/fd";
        DIR *directory = opendir(descriptors.c_str());
        if (!directory)
            continue;
        bool holds = false;
        while (const dirent *entry = readdir(directory)) {
            if (entry->d_name[0] == '.')
                continue;
            char target[PATH_MAX];
            const std::string path = descriptors + '/' + entry->d_name;
            const ssize_t length = readlink(path.c_str(), target, sizeof(target));
            if (length > 0
                && std::find(devices.begin(), devices.end(), std::string(target, size_t(length))) != devices.end()) {
                holds = true;
                break;
            }
        }
        closedir(directory);
        if (!holds)
            continue;
        std::string name;
        std::ifstream comm(m_processDirectory + '/' + process->d_name + "/comm");
        std::getline(comm, name);
        if (name == "pipewire" || name == "wireplumber")
            continue;
        uses.push_back({DeviceUse::Camera, pid, {}, name});
    }
    if (processes)
        closedir(processes);
    std::sort(uses.begin(), uses.end(),
              [](const DeviceUse &a, const DeviceUse &b) { return std::tie(a.pid, a.name) < std::tie(b.pid, b.name); });
    if (uses != m_uses) {
        m_uses = std::move(uses);
        usesChanged();
    }
}

DeviceUsage::DeviceUsage(std::unique_ptr<PipeWireCapture> capture, std::unique_ptr<VideoDeviceWatch> videoDevices,
                         TaskManager *tasks)
    : m_capture(std::move(capture))
    , m_videoDevices(std::move(videoDevices))
    , m_tasks(tasks)
{
    if (m_capture)
        m_subscriptions.push_back(m_capture->usesChanged.connect([this] { update(); }));
    if (m_videoDevices)
        m_subscriptions.push_back(m_videoDevices->usesChanged.connect([this] { update(); }));
    if (m_tasks)
        m_subscriptions.push_back(m_tasks->windowEntryChanged.connect([this](uint64_t) { updateApplications(); }));
    update();
}

DeviceUsage::~DeviceUsage() = default;

std::unique_ptr<DeviceUsage> DeviceUsage::create(TaskManager *tasks)
{
    return std::make_unique<DeviceUsage>(std::make_unique<PipeWireCapture>(), std::make_unique<VideoDeviceWatch>(),
                                         tasks);
}

bool DeviceUsage::isUsed(DeviceUse::Kind kind) const
{
    return std::any_of(m_uses.begin(), m_uses.end(), [kind](const DeviceUse &use) { return use.kind == kind; });
}

void DeviceUsage::update()
{
    DeviceUses uses = m_capture ? m_capture->uses() : DeviceUses();
    if (m_videoDevices) {
        for (const DeviceUse &use : m_videoDevices->uses()) {
            if (std::find(uses.begin(), uses.end(), use) == uses.end())
                uses.push_back(use);
        }
    }
    setUses(std::move(uses));
}

void DeviceUsage::setUsesForTesting(DeviceUses uses)
{
    setUses(std::move(uses));
}

void DeviceUsage::setUses(DeviceUses uses)
{
    std::stable_sort(uses.begin(), uses.end(), [](const DeviceUse &a, const DeviceUse &b) { return a.kind < b.kind; });
    if (uses == m_uses)
        return;
    m_uses = std::move(uses);
    usesChanged();
    updateApplications();
}

void DeviceUsage::updateApplications()
{
    std::vector<Application> applications;
    std::vector<std::string> keys;
    for (const DeviceUse &use : m_uses) {
        const DesktopEntryPtr entry = m_tasks ? m_tasks->entryForProcess(use.pid, use.appId) : nullptr;
        const std::string name = entry ? entry->name : use.name;
        const std::string key = entry ? entry->id : name;
        auto it = std::find(keys.begin(), keys.end(), key);
        size_t index = size_t(it - keys.begin());
        if (it == keys.end()) {
            keys.push_back(key);
            applications.push_back({name, entry ? entry->icon : std::string(), false, false, false});
        }
        Application &application = applications[index];
        switch (use.kind) {
        case DeviceUse::Camera:
            application.camera = true;
            break;
        case DeviceUse::Microphone:
            application.microphone = true;
            break;
        case DeviceUse::SystemAudio:
            application.systemAudio = true;
            break;
        }
    }
    if (applications == m_applications)
        return;
    m_applications = std::move(applications);
    applicationsChanged();
}

} // namespace onyx::shell

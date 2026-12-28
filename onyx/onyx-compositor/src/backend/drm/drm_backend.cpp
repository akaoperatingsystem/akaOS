// Copyright 2026 Reion Wong <reionwong@gmail.com>
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "backend/drm/drm_backend.h"

#include <akaos/display.h>
#include <akaos/syscall.h>
#include <GLES3/gl3.h>
#include <algorithm>
#include <cerrno>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <drm_fourcc.h>
#include <fcntl.h>
#include <filesystem>
#include <gbm.h>
#include <map>
#include <set>
#include <sys/epoll.h>
#include <unistd.h>
#include <utility>
#include <vector>
#include <xf86drm.h>
#include <xf86drmMode.h>

#include "base/event_loop.h"
#include "base/file.h"
#include "base/strings.h"
#include "base/timer.h"
#include "render/egl_render_target.h"

#include "backend/drm/amdgpu_boost.h"
#include "backend/drm/drm_configuration_planner.h"
#include "backend/drm/drm_device.h"
#include "backend/drm/drm_framebuffer.h"
#include "backend/drm/drm_hotplug_monitor.h"
#include "backend/drm/drm_output.h"
#include "backend/drm/drm_plane.h"
#include "backend/drm/drm_properties.h"
#include "backend/drm/drm_selection.h"
#include "backend/session/session.h"
#include "core/logging.h"
#include "core/main_loop.h"
#include "render/egl_renderer.h"

namespace onyx::backend {

namespace {

constexpr uint32_t kScanoutFormat = DRM_FORMAT_XRGB8888;

std::string readDriverName(int fd)
{
    drmVersion *version = drmGetVersion(fd);
    if (!version)
        return {};
    std::string name = base::strings::sanitizedUtf8(
            std::string_view(version->name, size_t(std::max(version->name_len, 0))));
    drmFreeVersion(version);
    return name;
}

std::string fileName(const std::string &path)
{
    return std::filesystem::path(path).filename().string();
}

bool isBootVga(const std::string &path)
{
    const auto contents = base::file::read("/sys/class/drm/" + fileName(path) + "/device/boot_vga");
    return contents && base::strings::trimmed(*contents) == "1";
}

bool drivesDisplays(int fd)
{
    drmModeRes *resources = drmModeGetResources(fd);
    const bool crtcs = resources && resources->count_crtcs > 0;
    drmModeFreeResources(resources);
    return crtcs;
}

} // namespace

struct DrmBackend::AkaosFbState {
    struct Device final : public DrmDeviceApi {
        explicit Device(AkaosFbState *owner)
            : state(owner)
        {
        }

        int fd() const override { return -1; }
        gbm_device *gbmDevice() const override { return nullptr; }
        bool addFramebuffer(const FramebufferParams &, uint32_t *framebufferId) override
        {
            if (framebufferId)
                *framebufferId = ++nextId;
            return true;
        }
        bool removeFramebuffer(uint32_t) override { return true; }
        bool exportCrtcFramebuffer(uint32_t, render::DmaBufAttributes *) override { return false; }
        bool primeFdToHandle(int, uint32_t *) override { return false; }
        bool closeHandle(uint32_t) override { return true; }
        bool createPropertyBlob(const void *, size_t, uint32_t *id) override
        {
            if (id)
                *id = ++nextId;
            return true;
        }
        void destroyPropertyBlob(uint32_t) override { }
        bool atomicCommit(const AtomicRequest &, uint32_t flags, void *userData) override
        {
            if (flags & DRM_MODE_ATOMIC_TEST_ONLY)
                return true;
            if (state->pendingValid && state->fbFd >= 0 && !state->fbBuffer.empty()) {
                const size_t rowBytes = size_t(state->info.stride_pixels) * 4U;
                const uint32_t y0 = std::min(state->dirtyY0, state->info.height);
                const uint32_t y1 = std::min(state->dirtyY1, state->info.height);
                if (y1 > y0) {
                    const size_t start = size_t(y0) * rowBytes;
                    const size_t total = size_t(y1 - y0) * rowBytes;
                    if (::lseek(state->fbFd, off_t(start), SEEK_SET) >= 0) {
                        size_t written = 0;
                        while (written < total) {
                            const size_t chunk = std::min<size_t>(total - written, AKAOS_SYSCALL_MAX_IO);
                            const ssize_t n = ::write(state->fbFd, state->fbBuffer.data() + start + written, chunk);
                            if (n <= 0)
                                break;
                            written += size_t(n);
                        }
                    }
                }
                state->dirtyY0 = state->info.height;
                state->dirtyY1 = 0;
                state->pendingValid = false;
            }
            if (userData) {
                state->pendingFlips.push_back(*static_cast<DrmOutput::FlipEvent *>(userData));
                if (!state->flipTimer.isActive())
                    state->flipTimer.start();
            }
            return true;
        }
        bool setCursor(uint32_t, uint32_t, const base::Size &, const base::Point &) override
        {
            return false;
        }
        bool moveCursor(uint32_t, const base::Point &) override { return false; }
        bool cursorWaitsForFlips() const override { return false; }
        bool flipTimesMarkRefresh() const override { return false; }
        base::Size maxCursorSize() const override { return base::Size(64, 64); }
        bool createDumbBuffer(const base::Size &, DumbBufferInfo *) override { return false; }
        bool destroyDumbBuffer(uint32_t) override { return true; }
        void *mapDumbBuffer(uint32_t, uint64_t) override { return nullptr; }
        void unmapDumbBuffer(void *, uint64_t) override { }

        AkaosFbState *state = nullptr;
        uint32_t nextId = 1;
    };

    int fbFd = -1;
    struct akaos_display_info info = {};
    std::unique_ptr<Device> device;
    std::vector<uint8_t> rgbaBuffer;
    std::vector<uint8_t> fbBuffer;
    bool pendingValid = false;
    bool hasFullFrame = false;
    uint32_t dirtyY0 = 0;
    uint32_t dirtyY1 = 0;
    uint32_t lastCopyW = 0;
    uint32_t lastCopyH = 0;
    uint32_t sequence = 0;
    base::Timer flipTimer;
    std::vector<DrmOutput::FlipEvent> pendingFlips;

    ~AkaosFbState()
    {
        flipTimer.stop();
        if (fbFd >= 0)
            ::close(fbFd);
    }
};

DrmBackend::DrmBackend(Session *session)
    : m_session(session)
    , m_format(kScanoutFormat)
{
    m_sessionActive = m_session->activeChanged.connect(
            [this](bool active) { onSessionActiveChanged(active); });
}

void DrmBackend::invalidateOutputs()
{
    ++m_topologyEpoch;
    outputsInvalidated();
}

void DrmBackend::invalidateOutputsLater()
{
    core::mainLoop()->post([this, alive = std::weak_ptr<bool>(m_alive)] {
        if (!alive.expired())
            invalidateOutputs();
    });
}

void DrmBackend::stopWatching()
{
    if (m_watch)
        core::mainLoop()->unwatch(std::exchange(m_watch, 0));
}

DrmBackend::~DrmBackend()
{
    m_devices.clear();
    m_retiredDevices.clear();
    stopWatching();
    for (const auto &output : m_outputs)
        output->retireForReprobe(true);
    for (const auto &output : m_retiringOutputs)
        output->retireForReprobe(false);
    // Outputs go before the device closes: framebuffers the kernel frees on
    // close would have their planes turned off.
    m_outputs.clear();
    m_retiringOutputs.clear();
    m_renderer.reset();
    closeDevice();
}

void DrmBackend::closeDevice()
{
    m_boost.reset();
    stopWatching();

    if (m_gbm) {
        gbm_device_destroy(m_gbm);
        m_gbm = nullptr;
    }
    if (m_deviceId >= 0) {
        m_session->closeDevice(m_deviceId);
        m_deviceId = -1;
    }
    m_akaos.reset();
    m_fd = -1;
}

bool DrmBackend::openAkaosFramebuffer()
{
    const int infoFd = ::open(AKAOS_FRAMEBUFFER_PATH, O_RDONLY | O_CLOEXEC);
    if (infoFd < 0)
        return false;
    struct akaos_display_info info = {};
    const ssize_t bytes = ::read(infoFd, &info, sizeof(info));
    ::close(infoFd);
    if (bytes != ssize_t(sizeof(info)) || info.abi_version != AKAOS_DISPLAY_ABI_VERSION
        || info.width == 0 || info.height == 0 || info.stride_pixels < info.width)
        return false;

    const int fbFd = ::open(AKAOS_FRAMEBUFFER_PATH, O_WRONLY | O_CLOEXEC);
    if (fbFd < 0)
        return false;

    auto state = std::make_unique<AkaosFbState>();
    state->fbFd = fbFd;
    state->info = info;
    state->device = std::make_unique<AkaosFbState::Device>(state.get());
    state->rgbaBuffer.resize(size_t(info.width) * info.height * 4U);
    state->fbBuffer.resize(size_t(info.stride_pixels) * info.height * 4U);
    state->dirtyY0 = info.height;
    state->dirtyY1 = 0;
    state->flipTimer.setSingleShot(true);
    state->flipTimer.setInterval(std::chrono::milliseconds(16));
    AkaosFbState *rawState = state.get();
    state->flipTimer.onTimeout = [rawState] {
        std::vector<DrmOutput::FlipEvent> flips;
        flips.swap(rawState->pendingFlips);
        struct timespec ts = {};
        clock_gettime(CLOCK_MONOTONIC, &ts);
        const uint32_t sec = uint32_t(ts.tv_sec);
        const uint32_t usec = uint32_t(ts.tv_nsec / 1000L);
        for (DrmOutput::FlipEvent &event : flips) {
            if (event.output)
                DrmOutput::dispatchPageFlip(event, sec, usec, ++rawState->sequence);
            else
                event.delivered = true;
        }
    };
    m_akaos = std::move(state);
    m_devicePath = AKAOS_FRAMEBUFFER_PATH;
    m_driverName = "akaos-fb";
    m_monotonicPresentationClock = true;
    CF_INFO(cfDrm) << "Using akaOS /dev/fb0 + Mesa surfaceless EGL:"
                   << info.width << "x" << info.height;
    return true;
}

std::unique_ptr<DrmOutput::CompositedBuffer> DrmBackend::acquireAkaosFrame(DrmOutput *output)
{
    if (!m_akaos || !output)
        return nullptr;
    const base::Size size = output->size();
    const uint32_t width = std::min<uint32_t>(uint32_t(std::max(0, size.width())), m_akaos->info.width);
    const uint32_t height = std::min<uint32_t>(uint32_t(std::max(0, size.height())), m_akaos->info.height);
    if (width == 0 || height == 0)
        return nullptr;

    const bool rgbx = m_akaos->info.pixel_format == AKAOS_DISPLAY_PIXEL_RGBX8888;
    const uint32_t stride = m_akaos->info.stride_pixels;
    auto *dstWords = reinterpret_cast<uint32_t *>(m_akaos->fbBuffer.data());
    if (m_renderer && m_renderer->isSoftware()) {
        const ui::Bitmap *cpu = m_renderer->lastSoftwareBitmap();
        if (!cpu || cpu->isNull())
            return nullptr;
        const uint32_t copyW = std::min<uint32_t>(width, uint32_t(cpu->width()));
        const uint32_t copyH = std::min<uint32_t>(height, uint32_t(cpu->height()));
        if (!m_akaos->hasFullFrame || m_akaos->lastCopyW != copyW || m_akaos->lastCopyH != copyH) {
            m_akaos->hasFullFrame = false;
            m_akaos->lastCopyW = copyW;
            m_akaos->lastCopyH = copyH;
        }
        uint32_t x0 = 0;
        uint32_t y0 = 0;
        uint32_t x1 = copyW;
        uint32_t y1 = copyH;
        if (m_akaos->hasFullFrame) {
            if (const std::optional<base::Rect> damage = m_renderer->lastSoftwareDamage()) {
                const base::Rect clipped = damage->intersected(base::Rect(0, 0, int(copyW), int(copyH)));
                if (clipped.isEmpty()) {
                    auto buffer = std::make_unique<DrmOutput::CompositedBuffer>();
                    buffer->primary = {1, 1, DRM_FORMAT_XRGB8888, 0,
                                       base::Rect(size), base::Rect(size)};
                    return buffer;
                }
                x0 = uint32_t(clipped.x());
                y0 = uint32_t(clipped.y());
                x1 = uint32_t(clipped.right());
                y1 = uint32_t(clipped.bottom());
            }
        }
        for (uint32_t y = y0; y < y1; ++y) {
            const uint8_t *srcRow = cpu->constScanLine(int(y));
            uint32_t *dstRow = dstWords + size_t(y) * stride;
            if (!rgbx) {
                const auto *srcWords = reinterpret_cast<const uint32_t *>(srcRow);
                for (uint32_t x = x0; x < x1; ++x)
                    dstRow[x] = srcWords[x] | 0xff000000U;
            } else {
                for (uint32_t x = x0; x < x1; ++x) {
                    const uint8_t b = srcRow[x * 4U + 0U];
                    const uint8_t g = srcRow[x * 4U + 1U];
                    const uint8_t r = srcRow[x * 4U + 2U];
                    dstRow[x] = 0xff000000U | (uint32_t(b) << 16U) | (uint32_t(g) << 8U) | uint32_t(r);
                }
            }
        }
        m_akaos->hasFullFrame = true;
        m_akaos->dirtyY0 = std::min(m_akaos->dirtyY0, y0);
        m_akaos->dirtyY1 = std::max(m_akaos->dirtyY1, y1);
    } else {
        glFinish();
        glReadPixels(0, 0, GLsizei(width), GLsizei(height), GL_RGBA, GL_UNSIGNED_BYTE,
                     m_akaos->rgbaBuffer.data());
        const uint8_t *srcBytes = m_akaos->rgbaBuffer.data();
        for (uint32_t y = 0; y < height; ++y) {
            const uint8_t *srcRow = srcBytes + size_t(height - 1U - y) * width * 4U;
            uint32_t *dstRow = dstWords + size_t(y) * stride;
            for (uint32_t x = 0; x < width; ++x) {
                const uint8_t r = srcRow[x * 4U + 0U];
                const uint8_t g = srcRow[x * 4U + 1U];
                const uint8_t b = srcRow[x * 4U + 2U];
                dstRow[x] = rgbx
                        ? (0xff000000U | (uint32_t(b) << 16U) | (uint32_t(g) << 8U) | uint32_t(r))
                        : (0xff000000U | (uint32_t(r) << 16U) | (uint32_t(g) << 8U) | uint32_t(b));
            }
        }
        m_akaos->hasFullFrame = false;
        m_akaos->dirtyY0 = 0;
        m_akaos->dirtyY1 = height;
    }
    m_akaos->pendingValid = true;

    auto buffer = std::make_unique<DrmOutput::CompositedBuffer>();
    buffer->primary = {1, 1, DRM_FORMAT_XRGB8888, 0,
                       base::Rect(size), base::Rect(size)};
    return buffer;
}

bool DrmBackend::open(const std::string &devicePath)
{
    m_autoDevices = devicePath.empty();
    std::vector<std::string> candidates;
    if (!devicePath.empty()) {
        candidates.push_back(devicePath);
    } else {
        drmDevicePtr devices[16] = {};
        const int count = drmGetDevices2(0, devices, 16);
        if (count < 0) {
            if (openAkaosFramebuffer())
                return true;
            CF_CRITICAL(cfDrm) << "drmGetDevices2 failed";
            return false;
        }
        for (int i = 0; i < count; ++i) {
            if (devices[i]->available_nodes & (1 << DRM_NODE_PRIMARY))
                candidates.push_back(devices[i]->nodes[DRM_NODE_PRIMARY]);
        }
        drmFreeDevices(devices, count);
    }

    if (candidates.empty()) {
        if ((devicePath.empty() || devicePath == AKAOS_FRAMEBUFFER_PATH) && openAkaosFramebuffer())
            return true;
        CF_CRITICAL(cfDrm) << "No DRM devices found";
        return false;
    }

    struct Opened {
        int fd;
        int deviceId;
        bool drivesDisplays;
    };
    std::map<std::string, Opened> opened;
    std::vector<DrmDeviceCandidate> displays, others;
    for (const std::string &path : candidates) {
        int deviceId = -1;
        const int fd = m_session->openDevice(path, &deviceId);
        if (fd < 0)
            continue;
        if (drmSetClientCap(fd, DRM_CLIENT_CAP_UNIVERSAL_PLANES, 1) != 0
            || drmSetClientCap(fd, DRM_CLIENT_CAP_ATOMIC, 1) != 0) {
            m_session->closeDevice(deviceId);
            continue;
        }
        const Opened device {fd, deviceId, drivesDisplays(fd)};
        opened.insert_or_assign(path, device);
        (device.drivesDisplays ? displays : others)
                .push_back({path, readDriverName(fd), isBootVga(path)});
    }
    const std::vector<std::string> preferred =
            orderDisplayDevices(displays.empty() ? others : displays);
    for (const auto &[path, device] : opened) {
        if (preferred.empty() || path != preferred.front())
            m_session->closeDevice(device.deviceId);
    }
    if (!preferred.empty()) {
        const Opened &device = opened.at(preferred.front());
        uint64_t monotonic = 0;
        m_monotonicPresentationClock =
                drmGetCap(device.fd, DRM_CAP_TIMESTAMP_MONOTONIC, &monotonic) == 0
                && monotonic == 1;
        m_fd = device.fd;
        m_deviceId = device.deviceId;
        m_devicePath = preferred.front();
    }

    if (m_fd < 0) {
        if ((devicePath.empty() || devicePath == AKAOS_FRAMEBUFFER_PATH) && openAkaosFramebuffer())
            return true;
        CF_CRITICAL(cfDrm) << "Failed to open a usable DRM device";
        return false;
    }

    m_driverName = readDriverName(m_fd);
    CF_INFO(cfDrm) << "DRM device:" << m_devicePath;
    CF_INFO(cfDrm) << "DRM driver:" << m_driverName;

    if (drmSetClientCap(m_fd, DRM_CLIENT_CAP_UNIVERSAL_PLANES, 1) != 0) {
        CF_CRITICAL(cfDrm) << "The driver does not support universal planes";
        closeDevice();
        return false;
    }
    if (drmSetClientCap(m_fd, DRM_CLIENT_CAP_ATOMIC, 1) != 0) {
        CF_CRITICAL(cfDrm) << "The driver does not support atomic modesetting";
        closeDevice();
        return false;
    }
    CF_INFO(cfDrm) << "Atomic modesetting: yes";

    if (!m_renderBackend) {
        m_gbm = gbm_create_device(m_fd);
        if (!m_gbm) {
            CF_CRITICAL(cfDrm) << "Failed to create a GBM device";
            closeDevice();
            return false;
        }
    }

    m_device = std::make_unique<DrmDevice>(m_fd, m_gbm);
    if (!m_renderBackend && m_driverName == "amdgpu")
        m_boost = AmdgpuBoost::create(m_fd);

    m_watch = core::mainLoop()->watch(m_fd, EPOLLIN, [this](uint32_t) { onDrmEvent(); });

    m_hotplugMonitor = std::make_unique<DrmHotplugMonitor>();
    m_hotplugMonitor->isContentProtectionProperty = [this](const std::string &devnode, uint32_t id) {
        // A fresh primary-node open can become DRM master during a VT switch,
        // so only the session's fd is queried.
        const DrmBackend *backend = m_renderBackend ? m_renderBackend : this;
        int propertyFd = devnode == backend->devicePath() ? backend->fd() : -1;
        for (const auto &device : backend->m_devices) {
            if (devnode == device->devicePath()) {
                propertyFd = device->fd();
                break;
            }
        }
        if (propertyFd < 0)
            return false;
        drmModePropertyPtr property = drmModeGetProperty(propertyFd, id);
        const bool contentProtection = property && std::strcmp(property->name, "Content Protection") == 0;
        if (property)
            drmModeFreeProperty(property);
        return contentProtection;
    };
    if (m_hotplugMonitor->start()) {
        m_hotplugSubscriptions.push_back(
                m_hotplugMonitor->snapshotsInvalidated.connect([this] { invalidateOutputs(); }));
        m_hotplugSubscriptions.push_back(
                m_hotplugMonitor->reprobeRequested.connect([this] { invalidateOutputs(); }));
    }

    return true;
}

std::string DrmBackend::deviceKey() const
{
    std::error_code error;
    const auto key = std::filesystem::canonical(
            "/sys/class/drm/" + fileName(m_devicePath) + "/device", error);
    return error || key.empty() ? m_devicePath : key.string();
}

DrmDeviceApi *DrmBackend::device() const
{
    if (m_akaos)
        return m_akaos->device.get();
    return m_device.get();
}

namespace {

// IN_FORMATS is the only place a plane publishes its modifiers; without it
// every modifier is implicit.
void readPlaneFormats(int fd, drmModePlane *plane, const DrmPropertyMap &properties,
                      DrmPlane *target)
{
    for (uint32_t i = 0; i < plane->count_formats; ++i)
        target->formats.emplace(plane->formats[i], std::vector<uint64_t> {});

    const auto inFormats = properties.find("IN_FORMATS");
    if (!inFormats || !inFormats->value)
        return;

    drmModePropertyBlobRes *blob = drmModeGetPropertyBlob(fd, inFormats->value);
    if (!blob)
        return;

    const auto *header = static_cast<const drm_format_modifier_blob *>(blob->data);
    if (blob->length >= sizeof(drm_format_modifier_blob)) {
        const auto *base = static_cast<const uint8_t *>(blob->data);
        const auto *formats = reinterpret_cast<const uint32_t *>(base + header->formats_offset);
        const auto *modifiers =
                reinterpret_cast<const drm_format_modifier *>(base + header->modifiers_offset);

        for (uint32_t m = 0; m < header->count_modifiers; ++m) {
            for (uint32_t bit = 0; bit < 64; ++bit) {
                if (!(modifiers[m].formats & (uint64_t {1} << bit)))
                    continue;
                const uint32_t index = modifiers[m].offset + bit;
                if (index >= header->count_formats)
                    continue;
                target->formats[formats[index]].push_back(modifiers[m].modifier);
            }
        }
    }
    drmModeFreePropertyBlob(blob);
}

// Every usable plane on the device, in ascending id: the plane assignment pass
// relies on that order to keep the requested z order.
std::vector<DrmPlane> enumeratePlanes(int fd)
{
    std::vector<DrmPlane> planes;
    drmModePlaneRes *resources = drmModeGetPlaneResources(fd);
    if (!resources)
        return planes;

    for (uint32_t i = 0; i < resources->count_planes; ++i) {
        drmModePlane *plane = drmModeGetPlane(fd, resources->planes[i]);
        if (!plane)
            continue;

        DrmPropertyMap properties =
                DrmPropertyMap::fromObject(fd, plane->plane_id, DRM_MODE_OBJECT_PLANE);
        if (properties.missing(DrmPlane::requiredProperties()).empty()) {
            DrmPlane entry;
            entry.id = plane->plane_id;
            entry.type = static_cast<uint32_t>(properties.value("type"));
            entry.possibleCrtcs = plane->possible_crtcs;
            entry.properties = properties;
            readPlaneFormats(fd, plane, properties, &entry);
            planes.push_back(std::move(entry));
        }
        drmModeFreePlane(plane);
    }
    drmModeFreePlaneResources(resources);

    std::sort(planes.begin(), planes.end(), [](const DrmPlane &a, const DrmPlane &b) {
        return a.id < b.id;
    });
    return planes;
}

} // namespace

bool DrmBackend::createOutputs()
{
    if (m_akaos) {
        DrmOutput::Config config;
        config.connectorId = 1;
        config.crtcId = 1;
        config.crtcIndex = 0;
        config.planeId = 1;
        config.name = "Onyx-1";
        config.mode.hdisplay = uint16_t(m_akaos->info.width);
        config.mode.vdisplay = uint16_t(m_akaos->info.height);
        config.mode.vrefresh = 60;
        config.mode.clock = uint32_t(config.mode.hdisplay) * config.mode.vdisplay * 60U / 1000U;
        config.mode.htotal = config.mode.hdisplay;
        config.mode.vtotal = config.mode.vdisplay;
        config.mode.type = DRM_MODE_TYPE_PREFERRED;
        std::snprintf(config.mode.name, sizeof(config.mode.name), "%ux%u",
                      config.mode.hdisplay, config.mode.vdisplay);
        config.modes = {config.mode};
        config.physicalSizeMm = base::Size(int(m_akaos->info.width) * 264 / 1000,
                                           int(m_akaos->info.height) * 264 / 1000);
        config.connectorProperties.insert("CRTC_ID", 1, config.crtcId);
        config.crtcProperties.insert("MODE_ID", 2, 1);
        config.crtcProperties.insert("ACTIVE", 3, 1);
        DrmPlane primary;
        primary.id = 1;
        primary.type = DRM_PLANE_TYPE_PRIMARY;
        primary.possibleCrtcs = 1;
        primary.properties.insert("type", 4, DRM_PLANE_TYPE_PRIMARY);
        primary.properties.insert("FB_ID", 5, 0);
        primary.properties.insert("CRTC_ID", 6, config.crtcId);
        primary.properties.insert("SRC_X", 7, 0);
        primary.properties.insert("SRC_Y", 8, 0);
        primary.properties.insert("SRC_W", 9, uint64_t(config.mode.hdisplay) << 16);
        primary.properties.insert("SRC_H", 10, uint64_t(config.mode.vdisplay) << 16);
        primary.properties.insert("CRTC_X", 11, 0);
        primary.properties.insert("CRTC_Y", 12, 0);
        primary.properties.insert("CRTC_W", 13, config.mode.hdisplay);
        primary.properties.insert("CRTC_H", 14, config.mode.vdisplay);
        primary.properties.insert("rotation", 15, DRM_MODE_ROTATE_0);
        primary.formats.emplace(DRM_FORMAT_XRGB8888, std::vector<uint64_t> {});
        config.planeProperties = primary.properties;
        config.planes.push_back(std::move(primary));
        m_outputs.push_back(std::make_unique<DrmOutput>(this, std::move(config)));
        return true;
    }

    drmModeRes *resources = drmModeGetResources(m_fd);
    if (!resources) {
        CF_CRITICAL(cfDrm) << "Failed to read DRM resources";
        return false;
    }

    std::vector<drmModeConnector *> connectors;
    for (int i = 0; i < resources->count_connectors; ++i) {
        drmModeConnector *connector = drmModeGetConnector(m_fd, resources->connectors[i]);
        if (!connector)
            continue;
        connectors.push_back(connector);
    }

    struct ConnectedConnector {
        drmModeConnector *connector = nullptr;
        std::string name;
        drmModeModeInfo mode = {};
        std::vector<drmModeModeInfo> modes;
        uint32_t possibleCrtcs = 0;
        uint32_t currentCrtc = 0;
    };

    std::vector<ConnectedConnector> connected;
    for (drmModeConnector *connector : connectors) {
        ConnectorInfo info {connector->connector_id, connector->connector_type,
                            connector->connector_type_id, connector->connection,
                            connector->count_modes};
        if (info.connection == DRM_MODE_CONNECTED)
            info.nonDesktop = DrmPropertyMap::fromObject(m_fd, connector->connector_id,
                                                         DRM_MODE_OBJECT_CONNECTOR)
                                      .value("non-desktop");
        if (!isDesktopOutput(info))
            continue;
        auto modes = distinctModes(connector->modes, connector->count_modes);
        const auto mode = selectMode(modes.data(), int(modes.size()));
        if (!mode)
            continue;
        ConnectedConnector entry;
        entry.connector = connector;
        entry.name = connectorName(connector->connector_type, connector->connector_type_id);
        entry.mode = *mode;
        entry.modes = std::move(modes);
        for (int i = 0; i < connector->count_encoders; ++i) {
            drmModeEncoder *encoder = drmModeGetEncoder(m_fd, connector->encoders[i]);
            if (!encoder)
                continue;
            entry.possibleCrtcs |= encoder->possible_crtcs;
            if (encoder->encoder_id == connector->encoder_id)
                entry.currentCrtc = encoder->crtc_id;
            drmModeFreeEncoder(encoder);
        }
        connected.push_back(entry);
    }

    bool ok = false;
    if (connected.empty()) {
        ok = true;
    } else {
        std::vector<DrmPlane> planes = enumeratePlanes(m_fd);
        std::vector<DrmCrtcCandidate> crtcCandidates;
        for (int i = 0; i < resources->count_crtcs; ++i)
            crtcCandidates.push_back({resources->crtcs[i], i, {}});
        for (const DrmPlane &plane : planes) {
            if (plane.type != DRM_PLANE_TYPE_PRIMARY)
                continue;
            for (DrmCrtcCandidate &crtc : crtcCandidates) {
                if (plane.canUseForCrtc(crtc.index))
                    crtc.primaryPlanes.push_back(plane.id);
            }
        }
        std::vector<DrmRouteCandidate> routeCandidates;
        for (const ConnectedConnector &connector : connected)
            routeCandidates.push_back({connector.connector->connector_id, connector.possibleCrtcs,
                                    connector.currentCrtc});
        const auto assignments = DrmConfigurationPlanner::assign(routeCandidates, crtcCandidates,
                                                                 m_routeAlternative);
        if (!assignments) {
            CF_CRITICAL(cfDrm) << "No device-wide CRTC and primary-plane assignment";
        } else {
            m_outputs.clear();
            std::set<uint32_t> claimedPlanes;
            for (size_t index = 0; index < connected.size(); ++index) {
                const ConnectedConnector &connector = connected[index];
                const DrmRouteAssignment &assignment = assignments->at(index);
                DrmOutput::Config config;
                config.connectorId = connector.connector->connector_id;
                config.crtcId = assignment.crtcId;
                config.planeId = assignment.primaryPlaneId;
                config.mode = connector.mode;
                config.modes = connector.modes;
                config.name = connector.name;
                config.physicalSizeMm = base::Size(int(connector.connector->mmWidth),
                                                   int(connector.connector->mmHeight));
                config.subpixel = connector.connector->subpixel;
                config.connectorProperties = DrmPropertyMap::fromObject(
                        m_fd, connector.connector->connector_id, DRM_MODE_OBJECT_CONNECTOR);
                const auto edidBlob = config.connectorProperties.value("EDID");
                if (edidBlob) {
                    if (auto *blob = drmModeGetPropertyBlob(m_fd, edidBlob)) {
                        config.edid =
                                std::string(static_cast<const char *>(blob->data), blob->length);
                        drmModeFreePropertyBlob(blob);
                    }
                }
                config.portPath = connector.name;
                if (const auto pathBlob = config.connectorProperties.value("PATH")) {
                    if (auto *blob = drmModeGetPropertyBlob(m_fd, pathBlob)) {
                        std::string path(static_cast<const char *>(blob->data), blob->length);
                        path = base::strings::latin1ToUtf8(path.substr(0, path.find('\0')));
                        drmModeFreePropertyBlob(blob);
                        const size_t separator = path.find('-', 4);
                        if (path.starts_with("mst:") && separator != std::string::npos
                            && separator > 4) {
                            const uint32_t baseId =
                                    base::strings::toNumber<uint32_t>(path.substr(4, separator - 4))
                                            .value_or(0);
                            for (const auto *base : connectors) {
                                if (base->connector_id == baseId)
                                    config.portPath = connectorName(base->connector_type,
                                                                    base->connector_type_id)
                                            + path.substr(separator);
                            }
                        }
                    }
                }
                config.crtcProperties =
                        DrmPropertyMap::fromObject(m_fd, assignment.crtcId, DRM_MODE_OBJECT_CRTC);
                config.crtcIndex = assignment.crtcIndex;
                for (const DrmPlane &plane : planes) {
                    if (plane.id == assignment.primaryPlaneId) {
                        config.planeProperties = plane.properties;
                        config.planes.push_back(plane);
                        claimedPlanes.insert(plane.id);
                    }
                }
                for (const DrmPlane &plane : planes) {
                    if (plane.type == DRM_PLANE_TYPE_PRIMARY || claimedPlanes.contains(plane.id)
                        || !plane.canUseForCrtc(assignment.crtcIndex)) {
                        continue;
                    }
                    config.planes.push_back(plane);
                    claimedPlanes.insert(plane.id);
                }

                std::vector<std::string> missing;
                for (const auto &names :
                     {config.connectorProperties.missing(DrmOutput::requiredConnectorProperties()),
                      config.crtcProperties.missing(DrmOutput::requiredCrtcProperties()),
                      config.planeProperties.missing(DrmOutput::requiredPlaneProperties())}) {
                    missing.insert(missing.end(), names.begin(), names.end());
                }

                if (refreshRate(connector.mode) <= 0.0) {
                    CF_CRITICAL(cfDrm) << "Selected mode has invalid refresh timing";
                } else if (!missing.empty()) {
                    CF_CRITICAL(cfDrm) << "Missing atomic properties:"
                                       << base::strings::join(missing, ", ");
                } else {
                    CF_INFO(cfDrm) << "Connector:" << connector.name;
                    CF_INFO(cfDrm).printf("Mode: %dx%d@%.0f", connector.mode.hdisplay,
                                          connector.mode.vdisplay, refreshRate(connector.mode));
                    auto output = std::make_unique<DrmOutput>(this, std::move(config));
                    const DrmBackend *rendering = m_renderBackend ? m_renderBackend : this;
                    if (AmdgpuBoost *boost = rendering->m_boost.get())
                        output->compositorFrameDrawn = [boost] { boost->compositorFrame(); };
                    m_outputs.push_back(std::move(output));
                }
            }
            ok = m_outputs.size() == connected.size();
            if (!ok)
                m_outputs.clear();
        }
    }

    for (drmModeConnector *connector : connectors)
        drmModeFreeConnector(connector);
    drmModeFreeResources(resources);
    return ok;
}

void DrmBackend::retainFlipEvent(std::unique_ptr<DrmOutput::FlipEvent> event)
{
    m_retiredEvents.push_back(std::move(event));
}

bool DrmBackend::reprobe()
{
    if (!m_session->isActive())
        return false;
    if (m_akaos)
        return true;
    m_routeAlternative = 0;
    m_linearAttempt = false;
    if (!m_renderBackend && !refreshDevices())
        return false;
    for (const auto &device : m_devices)
        if (!device->reprobe())
            return false;
    if (!m_session->isActive())
        return false;
    auto *resources = drmModeGetResources(m_fd);
    if (!resources)
        return false;
    std::set<uint32_t> connectors;
    for (int i = 0; i < resources->count_connectors; ++i)
        connectors.insert(resources->connectors[i]);
    drmModeFreeResources(resources);
    for (auto &output : m_outputs)
        m_retiringOutputs.push_back(std::move(output));
    m_outputs.clear();
    // Routes are planned while the old ones are still lit, so a route that
    // survives is never turned off.
    const bool planned = createOutputs();
    for (const auto &output : m_retiringOutputs) {
        const bool keepRoute =
                planned && std::any_of(m_outputs.begin(), m_outputs.end(), [&](const auto &next) {
                    return next->connectorId() == output->connectorId()
                            && next->crtcId() == output->crtcId();
                });
        if (!output->retireForReprobe(connectors.contains(output->connectorId()), keepRoute)) {
            m_outputs.clear();
            return false;
        }
    }
    m_retiringOutputs.clear();
    if (!planned)
        return false;
    for (const auto &output : m_outputs) {
        if (!output->init(renderer()))
            return false;
    }
    return true;
}

bool DrmBackend::initRenderer()
{
    if (!m_renderBackend)
        m_renderer = render::EglRenderer::create(m_akaos ? nullptr : m_gbm, m_format);
    if (!renderer()) {
        CF_WARNING(cfDrm) << "DrmBackend::initRenderer EglRenderer::create failed";
        return false;
    }
    for (const auto &output : m_outputs) {
        if (m_akaos) {
            DrmOutput *rawOutput = output.get();
            auto target = renderer()->createTarget(nullptr, output->size());
            if (!output->init(renderer(), std::move(target),
                              [this, rawOutput] { return acquireAkaosFrame(rawOutput); },
                              [this](const base::Size &size) {
                                  return renderer()->createTarget(nullptr, size);
                              }))
                return false;
        } else if (!output->init(renderer())) {
            return false;
        }
    }
    return true;
}

bool DrmBackend::tryNextConfigurationResources()
{
    const auto outputs = allOutputs();
    if (outputs.empty() || std::any_of(outputs.begin(), outputs.end(), [](auto *output) {
            return output->isEnabled();
        }))
        return false;
    if (!m_linearAttempt) {
        m_linearAttempt = true;
        for (auto *output : outputs)
            output->setLinearBuffers(true);
        return true;
    }
    std::vector<DrmBackend *> devices {this};
    for (const auto &device : m_devices)
        devices.push_back(device.get());
    for (auto *device : devices) {
        if (device->m_routeAlternative >= 7)
            continue;
        std::vector<std::string> previous;
        std::vector<DrmOutput *> previousObjects;
        for (const auto &output : device->m_outputs) {
            previous.push_back(output->publicName());
            previousObjects.push_back(output.get());
        }
        ++device->m_routeAlternative;
        if (!device->createOutputs()) {
            --device->m_routeAlternative;
            std::vector<DrmOutput *> remaining;
            for (const auto &output : device->m_outputs)
                remaining.push_back(output.get());
            if (remaining != previousObjects) {
                invalidateOutputs();
                return false;
            }
            continue;
        }
        std::vector<std::string> current;
        for (const auto &output : device->m_outputs) {
            current.push_back(output->publicName());
            if (!output->init(renderer())) {
                invalidateOutputs();
                return false;
            }
        }
        if (current != previous) {
            invalidateOutputs();
            return false;
        }
        m_linearAttempt = false;
        for (auto *output : allOutputs())
            output->setLinearBuffers(false);
        return true;
    }
    return false;
}

std::vector<DrmOutput *> DrmBackend::allOutputs(bool retiring) const
{
    std::vector<DrmOutput *> result;
    for (const auto &output : retiring ? m_retiringOutputs : m_outputs)
        result.push_back(output.get());
    for (const auto &device : m_devices) {
        const auto outputs = device->allOutputs(retiring);
        result.insert(result.end(), outputs.begin(), outputs.end());
    }
    return result;
}

void DrmBackend::retireDevice()
{
    stopWatching();
    m_hotplugSubscriptions.clear();
    m_hotplugMonitor.reset();
    m_sessionActive.reset();
    m_forwardInvalidation.reset();
    if (m_deviceId >= 0) {
        m_session->closeDevice(m_deviceId);
        m_deviceId = -1;
    }
    m_fd = -1;
    if (m_device)
        m_device->invalidate();
    m_outputs.clear();
    m_retiringOutputs.clear();
    m_retiredEvents.clear();
}

bool DrmBackend::refreshDevices()
{
    if (m_akaos || !m_autoDevices || m_renderBackend)
        return true;
    drmDevicePtr enumerated[16] = {};
    const int count = drmGetDevices2(0, enumerated, 16);
    if (count < 0)
        return false;
    std::vector<std::string> paths;
    for (int i = 0; i < count; ++i)
        if (enumerated[i]->available_nodes & (1 << DRM_NODE_PRIMARY))
            paths.push_back(enumerated[i]->nodes[DRM_NODE_PRIMARY]);
    drmFreeDevices(enumerated, count);
    std::sort(paths.begin(), paths.end());
    for (auto it = m_devices.begin(); it != m_devices.end();) {
        if (std::find(paths.begin(), paths.end(), (*it)->devicePath()) != paths.end()) {
            ++it;
            continue;
        }
        (*it)->retireDevice();
        m_retiredDevices.push_back(std::move(*it));
        it = m_devices.erase(it);
    }
    for (const auto &path : paths) {
        if (path == m_devicePath)
            continue;
        const bool known = std::any_of(m_devices.begin(), m_devices.end(), [&](const auto &device) {
            return device->devicePath() == path;
        });
        if (known)
            continue;
        auto device = std::make_unique<DrmBackend>(m_session);
        device->m_renderBackend = this;
        if (!device->open(path) || !device->createOutputs() || !device->initRenderer()) {
            CF_WARNING(cfDrm) << "Could not initialize secondary DRM device" << path;
            continue;
        }
        device->m_forwardInvalidation =
                device->outputsInvalidated.connect([this] { invalidateOutputs(); });
        m_devices.push_back(std::move(device));
    }
    return true;
}

void DrmBackend::pageFlipHandler(int, unsigned int sequence, unsigned int tvSec,
                                 unsigned int tvUsec, unsigned int, void *userData)
{
    if (auto *event = static_cast<DrmOutput::FlipEvent *>(userData)) {
        if (event->output)
            DrmOutput::dispatchPageFlip(*event, tvSec, tvUsec, sequence);
        else
            event->delivered = true;
    }
}

void DrmBackend::onDrmEvent()
{
    drmEventContext context = {};
    context.version = 3;
    context.page_flip_handler2 = &DrmBackend::pageFlipHandler;

    errno = 0;
    if (drmHandleEvent(m_fd, &context) != 0 && errno != EINTR && errno != EAGAIN) {
        CF_WARNING(cfDrm).printf("Cannot read DRM events from %s: %s", m_devicePath.c_str(),
                                 strerror(errno));
        stopWatching();
    }
    std::erase_if(m_retiredEvents, [](const auto &event) {
        return event->delivered;
    });
}

void DrmBackend::expectAnimation()
{
    if (m_boost)
        m_boost->expectAnimation();
}

void DrmBackend::onSessionActiveChanged(bool active)
{
    if (m_boost)
        m_boost->setActive(active);
    if (!active) {
        // The seat is about to go away; stop touching KMS before acknowledging.
        for (const auto &output : m_outputs)
            output->disable();
        return;
    }

    invalidateOutputs();
}

} // namespace onyx::backend

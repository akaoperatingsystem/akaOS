// SPDX-License-Identifier: BSD-3-Clause

#include "onyx/audio/backend.h"

#include <algorithm>
#include <chrono>
#include <sys/epoll.h>

#include <akaos/aka_audio.h>

#include "base/event_loop.h"

using namespace std::chrono_literals;

namespace onyx::audio {

std::shared_ptr<Backend> Backend::shared()
{
    static std::weak_ptr<Backend> instance;
    std::shared_ptr<Backend> backend = instance.lock();
    if (!backend) {
        backend = std::make_shared<Backend>();
        instance = backend;
    }
    return backend;
}

Backend::Backend()
    : m_eventLoop(base::EventLoop::current())
{
    m_retry.setSingleShot(false);
    m_retry.setInterval(2s);
    m_retry.onTimeout = [this] {
        if (!m_connected)
            connectToDaemon();
    };
    connectToDaemon();
    if (!m_connected)
        m_retry.start(2s);
}

Backend::~Backend()
{
    m_retry.stop();
    disconnectFromDaemon();
}

void Backend::onDaemonEvent(const aka_audio_ipc_state* state, void* userdata)
{
    if (!state || !userdata)
        return;
    static_cast<Backend*>(userdata)->applyState(*state);
}

void Backend::connectToDaemon()
{
    if (m_client)
        return;
    m_client = aka_audio_connect(AKA_AUDIOD_SOCKET_PATH);
    if (!m_client)
        return;
    m_connected = true;
    m_retry.stop();

    if (m_eventLoop) {
        const int fd = aka_audio_fd(m_client);
        if (fd >= 0) {
            m_watch = m_eventLoop->watch(fd, EPOLLIN, [this](uint32_t events) {
                if ((events & (EPOLLHUP | EPOLLERR)) || aka_audio_dispatch(m_client) != 0) {
                    disconnectFromDaemon();
                    m_retry.start(2s);
                }
            });
        }
    }

    aka_audio_subscribe(m_client, &Backend::onDaemonEvent, this);
    aka_audio_ipc_state st{};
    if (aka_audio_get_state(m_client, &st) == 0)
        applyState(st);
    syncDevices();
    connectedChanged.emit();
}

void Backend::disconnectFromDaemon()
{
    if (!m_client && !m_connected)
        return;
    disconnecting.emit();
    if (m_watch && m_eventLoop) {
        m_eventLoop->unwatch(m_watch);
        m_watch = 0;
    }
    if (m_client) {
        aka_audio_disconnect(m_client);
        m_client = nullptr;
    }
    const bool wasConnected = m_connected;
    m_connected = false;
    m_hasDevice = false;
    m_activeId = AudioObject::InvalidId;
    m_peakLevel = 0.0;

    std::vector<std::shared_ptr<AudioObject>> removed;
    for (auto& [id, obj] : m_objects)
        removed.push_back(obj);
    m_objects.clear();
    for (const auto& obj : removed)
        objectRemoved.emit(obj);
    defaultsChanged.emit();
    if (wasConnected)
        connectedChanged.emit();
}

void Backend::applyState(const aka_audio_ipc_state& st)
{
    const bool devChanged = (m_hasDevice != (st.has_device != 0)) ||
                            (m_activeId != st.active_id) ||
                            (st.device_count != uint32_t(m_objects.size()));
    m_hasDevice = st.has_device != 0;
    m_chimeEnabled = st.chime_enabled != 0;
    m_activeId = m_hasDevice ? st.active_id : AudioObject::InvalidId;

    const double peak = std::clamp(double(st.peak_level) / 1000.0, 0.0, 1.0);
    if (peak != m_peakLevel) {
        m_peakLevel = peak;
        peakChanged.emit();
    }

    if (devChanged) {
        syncDevices();
        return;
    }

    if (m_hasDevice) {
        if (const auto it = m_objects.find(m_activeId); it != m_objects.end()) {
            auto& obj = it->second;
            const float vol = float(std::clamp(st.volume, 0u, 100u)) / 100.0f;
            obj->m_volumes.assign(2, vol);
            obj->m_muted = st.muted != 0;
            obj->m_state = st.active_streams > 0 ? AudioObject::RunningState : AudioObject::IdleState;
            obj->changed.emit();
        }
    }
    defaultsChanged.emit();
}

void Backend::syncDevices()
{
    if (!m_client)
        return;
    akaos_audio_device_list list{};
    if (aka_audio_list_devices(m_client, &list) != 0)
        return;

    std::map<uint32_t, bool> seen;
    for (uint32_t i = 0; i < list.count && i < AKAOS_AUDIO_DEVICE_MAX; ++i) {
        const akaos_audio_device_info& info = list.devices[i];
        seen[info.id] = true;
        auto it = m_objects.find(info.id);
        const bool isNew = (it == m_objects.end());
        std::shared_ptr<AudioObject> obj = isNew
            ? std::make_shared<AudioObject>(this, info.id, AudioObject::Sink)
            : it->second;
        obj->m_properties["node.name"] = info.driver;
        obj->m_properties["node.description"] = info.name;
        obj->m_properties["device.bus"] = "pci";
        obj->m_channels = {"FL", "FR"};
        const float vol = float(std::clamp(info.volume, 0u, 100u)) / 100.0f;
        obj->m_volumes.assign(2, vol);
        obj->m_muted = info.muted != 0;
        obj->m_writable = true;
        obj->m_state = AudioObject::IdleState;
        if (isNew) {
            m_objects[info.id] = obj;
            objectAdded.emit(obj);
        } else {
            obj->changed.emit();
        }
    }

    for (auto it = m_objects.begin(); it != m_objects.end();) {
        if (!seen.contains(it->first)) {
            auto obj = it->second;
            it = m_objects.erase(it);
            objectRemoved.emit(obj);
        } else {
            ++it;
        }
    }

    m_hasDevice = list.count > 0;
    m_activeId = m_hasDevice ? list.active_id : AudioObject::InvalidId;
    defaultsChanged.emit();
}

std::vector<std::shared_ptr<AudioObject>> Backend::objects() const
{
    std::vector<std::shared_ptr<AudioObject>> out;
    out.reserve(m_objects.size());
    for (const auto& [id, obj] : m_objects)
        out.push_back(obj);
    return out;
}

std::shared_ptr<AudioObject> Backend::object(uint32_t id) const
{
    const auto it = m_objects.find(id);
    return it == m_objects.end() ? nullptr : it->second;
}

std::shared_ptr<AudioObject> Backend::defaultNode(AudioObject::Kind kind) const
{
    if (kind != AudioObject::Sink || !m_hasDevice)
        return nullptr;
    return object(m_activeId);
}

void Backend::setVolume(AudioObject* object, const std::vector<float>& volumes)
{
    if (!m_client || !object || volumes.empty())
        return;
    float peak = 0.0f;
    for (float v : volumes)
        peak = std::max(peak, v);
    const uint32_t pct = uint32_t(std::clamp(peak * 100.0f + 0.5f, 0.0f, 100.0f));
    if (aka_audio_set_volume(m_client, pct) != 0)
        operationFailed.emit("Failed to set volume");
}

void Backend::setMute(AudioObject* object, bool mute)
{
    if (!m_client || !object)
        return;
    if (aka_audio_set_mute(m_client, mute ? 1 : 0) != 0)
        operationFailed.emit("Failed to set mute state");
}

void Backend::setDefault(AudioObject* object, bool enable)
{
    if (!m_client || !object || !enable)
        return;
    if (aka_audio_set_active_device(m_client, object->index()) != 0) {
        operationFailed.emit("Failed to switch output device");
        return;
    }
    m_activeId = object->index();
    defaultsChanged.emit();
}

void Backend::setProfile(AudioObject*, int) {}
void Backend::setRoute(AudioObject*, int) {}
void Backend::moveStream(AudioObject*, uint32_t) {}

void Backend::setChimeEnabled(bool enabled)
{
    if (!m_client)
        return;
    if (aka_audio_set_chime_enabled(m_client, enabled ? 1 : 0) == 0)
        m_chimeEnabled = enabled;
}

void Backend::playTestSound()
{
    if (!m_client)
        return;
    if (aka_audio_play_test_sound(m_client) != 0)
        operationFailed.emit("No audio output device available");
}

} // namespace onyx::audio

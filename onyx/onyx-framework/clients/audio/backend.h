// SPDX-License-Identifier: BSD-3-Clause

#pragma once

#include <cstdint>
#include <map>
#include <memory>
#include <string>
#include <vector>

#include "base/signal.h"
#include "base/timer.h"
#include "onyx/audio/audio_object.h"

struct aka_audio_client;
struct aka_audio_ipc_state;

namespace onyx::base {
class EventLoop;
}

namespace onyx::audio {

// Lightweight akaOS audio backend speaking directly to aka-audiod over AF_UNIX.
class Backend
{
public:
    static std::shared_ptr<Backend> shared();

    Backend();
    ~Backend();

    Backend(const Backend&) = delete;
    Backend& operator=(const Backend&) = delete;

    bool isConnected() const { return m_connected; }
    bool hasDevice() const { return m_hasDevice; }
    bool chimeEnabled() const { return m_chimeEnabled; }
    double peakLevel() const { return m_peakLevel; }

    std::vector<std::shared_ptr<AudioObject>> objects() const;
    std::shared_ptr<AudioObject> object(uint32_t id) const;
    std::shared_ptr<AudioObject> defaultNode(AudioObject::Kind kind) const;

    void setVolume(AudioObject* object, const std::vector<float>& volumes);
    void setMute(AudioObject* object, bool mute);
    void setDefault(AudioObject* object, bool enable);
    void setProfile(AudioObject* object, int profile);
    void setRoute(AudioObject* object, int route);
    void moveStream(AudioObject* object, uint32_t target);
    void setChimeEnabled(bool enabled);
    void playTestSound();

    base::Signal<std::shared_ptr<AudioObject>> objectAdded;
    base::Signal<std::shared_ptr<AudioObject>> objectRemoved;
    base::Signal<> defaultsChanged;
    base::Signal<> connectedChanged;
    base::Signal<> disconnecting;
    base::Signal<> peakChanged;
    base::Signal<std::string> operationFailed;

private:
    static void onDaemonEvent(const aka_audio_ipc_state* state, void* userdata);
    void connectToDaemon();
    void disconnectFromDaemon();
    void syncDevices();
    void applyState(const aka_audio_ipc_state& state);

    base::EventLoop* m_eventLoop = nullptr;
    aka_audio_client* m_client = nullptr;
    int m_watch = 0;
    base::Timer m_retry;
    std::map<uint32_t, std::shared_ptr<AudioObject>> m_objects;
    uint32_t m_activeId = AudioObject::InvalidId;
    bool m_connected = false;
    bool m_hasDevice = false;
    bool m_chimeEnabled = true;
    double m_peakLevel = 0.0;
};

} // namespace onyx::audio

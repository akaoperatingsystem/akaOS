// SPDX-License-Identifier: BSD-3-Clause

#pragma once

#include <cstdint>
#include <map>
#include <string>
#include <vector>

#include "base/signal.h"

namespace onyx::audio {

class Backend;

class AudioObject
{
public:
    enum Kind {
        Sink,
        Source,
        Playback,
        Capture,
        Card,
    };
    enum State {
        UnknownState,
        RunningState,
        IdleState,
        SuspendedState,
    };
    enum Availability {
        Unknown,
        Available,
        Unavailable,
    };

    struct Choice
    {
        int index = -1;
        std::string name;
        std::string description;
        int priority = 0;
        int availability = Unknown;
        uint32_t direction = 0;
        std::vector<int> devices;
        std::vector<int> profiles;
    };

    static constexpr uint32_t InvalidId = 0xffffffff;
    static constexpr double MinimalVolume = 0.0;
    static constexpr double NormalVolume = 1.0;
    static constexpr double MaximalVolume = 1.5;

    AudioObject(Backend* backend, uint32_t id, Kind kind);

    uint32_t index() const { return m_id; }
    Kind kind() const { return m_kind; }
    std::string name() const;
    std::string description() const;
    std::string displayName() const;
    std::string iconName() const;
    const std::map<std::string, std::string>& properties() const { return m_properties; }
    std::string property(const std::string& key) const;
    double volume() const;
    bool muted() const { return m_muted; }
    bool hasVolume() const { return !m_volumes.empty(); }
    bool volumeWritable() const { return m_writable && hasVolume(); }
    std::vector<double> channelVolumes() const;
    std::vector<std::string> channels() const;
    bool isDefault() const;
    int state() const { return m_state; }
    bool isVirtualDevice() const;
    uint32_t cardIndex() const;
    std::string bus() const;
    std::vector<Choice> ports() const;
    int activePortIndex() const;
    const std::vector<Choice>& profiles() const { return m_profiles; }
    int activeProfileIndex() const;
    uint32_t deviceIndex() const { return m_deviceId; }
    bool isCorked() const { return m_state != RunningState; }

    void setVolume(double volume);
    void setMuted(bool muted);
    void setChannelVolumes(const std::vector<double>& volumes);
    void setChannelVolume(int channel, double volume);
    void setDefault(bool enable);
    void setActivePortIndex(int index);
    void setActiveProfileIndex(int index);
    void setDeviceIndex(uint32_t id);
    void switchStreams();

    static double fromLinear(float volume);
    static float toLinear(double volume);

    base::Signal<> changed;

    int profileDevice() const { return -1; }
    const std::vector<Choice>& routes() const { return m_routes; }
    const std::map<int, int>& activeRoutes() const { return m_activeRoutes; }

private:
    friend class Backend;

    Backend* m_backend;
    uint32_t m_id;
    Kind m_kind;
    std::map<std::string, std::string> m_properties;
    std::vector<float> m_volumes;
    std::vector<std::string> m_channels;
    bool m_muted = false;
    bool m_writable = true;
    int m_state = IdleState;
    uint32_t m_deviceId = InvalidId;
    std::vector<Choice> m_profiles;
    std::vector<Choice> m_routes;
    std::map<int, int> m_activeRoutes;
    int m_profile = -1;
};

} // namespace onyx::audio

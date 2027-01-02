// SPDX-License-Identifier: BSD-3-Clause

#pragma once

#include <memory>
#include <vector>

#include "base/signal.h"
#include "onyx/audio/audio_object.h"

namespace onyx::audio {

class Backend;

// Reads live peak level published by aka-audiod (no silent capture stream opened).
class VolumeMonitor
{
public:
    explicit VolumeMonitor(std::shared_ptr<Backend> backend);
    ~VolumeMonitor();

    VolumeMonitor(const VolumeMonitor&) = delete;
    VolumeMonitor& operator=(const VolumeMonitor&) = delete;

    std::shared_ptr<AudioObject> target() const { return m_target.lock(); }
    void setTarget(const std::shared_ptr<AudioObject>& target);
    double volume() const { return m_volume; }
    bool isAvailable() const { return m_available; }

    base::Signal<> targetChanged;
    base::Signal<> volumeChanged;
    base::Signal<> availableChanged;

private:
    std::shared_ptr<Backend> m_backend;
    std::weak_ptr<AudioObject> m_target;
    double m_volume = 0.0;
    bool m_available = false;
    std::vector<base::Subscription> m_subscriptions;
};

} // namespace onyx::audio

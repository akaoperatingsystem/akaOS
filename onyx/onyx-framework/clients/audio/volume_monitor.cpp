// SPDX-License-Identifier: BSD-3-Clause

#include "onyx/audio/volume_monitor.h"

#include "onyx/audio/backend.h"

namespace onyx::audio {

VolumeMonitor::VolumeMonitor(std::shared_ptr<Backend> backend)
    : m_backend(std::move(backend))
{
    m_subscriptions.push_back(m_backend->peakChanged.connect([this] {
        if (!m_target.lock())
            return;
        const double next = m_backend->peakLevel();
        if (next != m_volume) {
            m_volume = next;
            volumeChanged.emit();
        }
    }));
    m_subscriptions.push_back(m_backend->disconnecting.connect([this] {
        setTarget(nullptr);
    }));
}

VolumeMonitor::~VolumeMonitor() = default;

void VolumeMonitor::setTarget(const std::shared_ptr<AudioObject>& target)
{
    if (m_target.lock() == target)
        return;
    m_target = target;
    const bool avail = target && m_backend->isConnected();
    if (avail != m_available) {
        m_available = avail;
        availableChanged.emit();
    }
    m_volume = avail ? m_backend->peakLevel() : 0.0;
    targetChanged.emit();
    volumeChanged.emit();
}

} // namespace onyx::audio

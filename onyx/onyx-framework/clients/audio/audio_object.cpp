// SPDX-License-Identifier: BSD-3-Clause

#include "onyx/audio/audio_object.h"

#include <algorithm>
#include <cmath>

#include "onyx/audio/backend.h"

namespace onyx::audio {

AudioObject::AudioObject(Backend* backend, uint32_t id, Kind kind)
    : m_backend(backend)
    , m_id(id)
    , m_kind(kind)
{
}

std::string AudioObject::property(const std::string& key) const
{
    const auto found = m_properties.find(key);
    return found == m_properties.end() ? std::string() : found->second;
}

std::string AudioObject::name() const
{
    return property("node.name");
}

std::string AudioObject::description() const
{
    const std::string desc = property("node.description");
    return desc.empty() ? name() : desc;
}

std::string AudioObject::displayName() const
{
    return description();
}

std::string AudioObject::iconName() const
{
    if (m_kind == Source)
        return "audio-input-microphone";
    if (m_muted || volume() <= 0.0)
        return "audio-volume-muted";
    if (volume() < 0.33)
        return "audio-volume-low";
    if (volume() < 0.66)
        return "audio-volume-medium";
    return "audio-volume-high";
}

double AudioObject::volume() const
{
    if (m_volumes.empty())
        return 0.0;
    float peak = 0.0f;
    for (float v : m_volumes)
        peak = std::max(peak, v);
    return std::clamp(double(peak), MinimalVolume, MaximalVolume);
}

std::vector<double> AudioObject::channelVolumes() const
{
    std::vector<double> out;
    out.reserve(m_volumes.size());
    for (float v : m_volumes)
        out.push_back(std::clamp(double(v), MinimalVolume, MaximalVolume));
    return out;
}

std::vector<std::string> AudioObject::channels() const
{
    return m_channels;
}

bool AudioObject::isDefault() const
{
    if (!m_backend)
        return false;
    return m_backend->defaultNode(m_kind).get() == this;
}

bool AudioObject::isVirtualDevice() const
{
    return property("device.bus") == "virtual";
}

uint32_t AudioObject::cardIndex() const
{
    return m_id;
}

std::string AudioObject::bus() const
{
    return property("device.bus");
}

std::vector<AudioObject::Choice> AudioObject::ports() const
{
    return m_routes;
}

int AudioObject::activePortIndex() const
{
    return m_routes.empty() ? -1 : 0;
}

int AudioObject::activeProfileIndex() const
{
    return m_profile;
}

void AudioObject::setVolume(double vol)
{
    if (!m_backend || !m_writable)
        return;
    const double clamped = std::clamp(vol, MinimalVolume, NormalVolume);
    m_volumes.assign(std::max<size_t>(1, m_volumes.size()), float(clamped));
    changed.emit();
    m_backend->setVolume(this, m_volumes);
}

void AudioObject::setMuted(bool mute)
{
    if (!m_backend)
        return;
    m_muted = mute;
    changed.emit();
    m_backend->setMute(this, mute);
}

void AudioObject::setChannelVolumes(const std::vector<double>& volumes)
{
    if (!m_backend || !m_writable || volumes.empty())
        return;
    m_volumes.clear();
    m_volumes.reserve(volumes.size());
    for (double v : volumes)
        m_volumes.push_back(float(std::clamp(v, MinimalVolume, NormalVolume)));
    changed.emit();
    m_backend->setVolume(this, m_volumes);
}

void AudioObject::setChannelVolume(int channel, double vol)
{
    if (channel < 0 || size_t(channel) >= m_volumes.size())
        return;
    std::vector<double> vols = channelVolumes();
    vols[size_t(channel)] = std::clamp(vol, MinimalVolume, NormalVolume);
    setChannelVolumes(vols);
}

void AudioObject::setDefault(bool enable)
{
    if (!m_backend)
        return;
    m_backend->setDefault(this, enable);
}

void AudioObject::setActivePortIndex(int index)
{
    if (!m_backend)
        return;
    m_backend->setRoute(this, index);
}

void AudioObject::setActiveProfileIndex(int index)
{
    if (!m_backend)
        return;
    m_backend->setProfile(this, index);
}

void AudioObject::setDeviceIndex(uint32_t id)
{
    if (!m_backend)
        return;
    m_backend->moveStream(this, id);
}

void AudioObject::switchStreams()
{
}

double AudioObject::fromLinear(float v)
{
    return std::clamp(double(v), MinimalVolume, MaximalVolume);
}

float AudioObject::toLinear(double v)
{
    return float(std::clamp(v, MinimalVolume, MaximalVolume));
}

} // namespace onyx::audio

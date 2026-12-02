// Copyright 2026 Reion Wong <reionwong@gmail.com>
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef ONYX_SHELL_OSD_LEVEL_TRACK_H_
#define ONYX_SHELL_OSD_LEVEL_TRACK_H_

#include <memory>
#include <string>

#include "ui/view.h"

namespace onyx::ui {
class Animation;
}

namespace onyx::shell {

class LevelTrack : public ui::View
{
public:
    LevelTrack();
    ~LevelTrack() override;

    // From 0 to 1.
    void setPosition(double position);
    double position() const { return m_target; }
    // What is drawn now, during a glide.
    double drawnPosition() const { return m_drawn; }
    // An SVG file of the light variant, tinted light in dark mode.
    void setIcon(std::string file);
    const std::string &icon() const { return m_icon; }
    // Whether a change of position glides (120 ms, OutCubic) rather than snaps.
    void setAnimated(bool animated) { m_animated = animated; }
    void setSunken(bool sunken);

    // The icon's side and its distance from the cap's edge.
    static constexpr double kIconSize = 14;

protected:
    void paint(ui::Painter &painter) override;

private:
    double m_target = 0;
    double m_drawn = 0;
    double m_from = 0;
    bool m_animated = false;
    bool m_sunken = false;
    std::string m_icon;
    std::unique_ptr<ui::Animation> m_animation;
};

} // namespace onyx::shell

#endif // ONYX_SHELL_OSD_LEVEL_TRACK_H_

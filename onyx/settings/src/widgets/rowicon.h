// SPDX-FileCopyrightText: 2026 Reion Wong <reionwong@gmail.com>
// SPDX-License-Identifier: BSD-3-Clause

#pragma once

#include <string>

#include "ui/view.h"

namespace onyx::ui {
class Icon;
}

namespace settings {

class Picture;

// The sidebar's tile: a coloured rounded square with a white glyph, for the
// sidebar and a list row's leading slot. The glyph is one of settings'
// sidebar pictures, or a toolkit glyph when the name has no ".svg".
class RowIcon : public onyx::ui::View
{
public:
    RowIcon(std::string glyph, onyx::ui::Color tint);

    void set(std::string glyph, onyx::ui::Color tint);

    onyx::ui::SizeF sizeHint() const override { return {24, 24}; }

protected:
    void layout() override;
    void paint(onyx::ui::Painter& painter) override;

private:
    onyx::ui::Color m_tint;
    Picture* m_picture;
    onyx::ui::Icon* m_glyph;
};

} // namespace settings

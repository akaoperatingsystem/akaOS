// SPDX-FileCopyrightText: 2026 Reion Wong <reionwong@gmail.com>
// SPDX-License-Identifier: BSD-3-Clause

#pragma once

#include <functional>
#include <optional>
#include <string>

#include "ui/view.h"

namespace onyx::ui {
class Label;
}

namespace settings {

// A full-width button standing alone between cards: a flat plate that only
// darkens while pressed.
class StandardButton : public onyx::ui::View
{
public:
    explicit StandardButton(std::string text = {});

    void setText(std::string text);
    // Unset: #363636 in dark mode, white otherwise.
    void setBackgroundColor(std::optional<onyx::ui::Color> color);

    onyx::ui::SizeF sizeHint() const override;
    bool acceptsPointer() const override { return true; }
    bool acceptsFocus() const override { return true; }

    std::function<void()> onClicked;

protected:
    void layout() override;
    void paint(onyx::ui::Painter& painter) override;
    void pointerPress(const onyx::ui::PointerEvent& event) override;
    void pointerRelease(const onyx::ui::PointerEvent& event) override;
    bool keyPress(const onyx::ui::KeyEvent& event) override;

private:
    onyx::ui::Color backgroundColor() const;

    onyx::ui::Label* m_label;
    std::optional<onyx::ui::Color> m_background;
    bool m_pressed = false;
};

} // namespace settings

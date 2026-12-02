// SPDX-FileCopyrightText: 2026 Reion Wong <reionwong@gmail.com>
// SPDX-License-Identifier: MIT

#pragma once

#include <functional>
#include <string>

#include "base/signal.h"
#include "ui/view.h"

namespace term {
class TerminalView;
}

namespace onyx::ui {
class HeaderButton;
}

class FindField;

// Floats over a terminal while searching its output and history. Enter goes to
// the next older match, Shift+Enter to the next newer one. Drawn in the
// terminal's colours; the field itself has no frame, only the bar does.
class FindBar : public onyx::ui::View
{
public:
    explicit FindBar(term::TerminalView* terminal);
    ~FindBar() override;

    // The colour scheme's own colours.
    void setColors(onyx::ui::Color background, onyx::ui::Color text, bool darkMode,
                   onyx::ui::Color error, onyx::ui::Color accent);

    void open(const std::string& text);
    void close();
    void retranslate();

    std::function<void()> onClosed;

    onyx::ui::SizeF sizeHint() const override { return {320, 40}; }
    bool acceptsPointer() const override { return true; }

protected:
    void layout() override;
    void paint(onyx::ui::Painter& painter) override;

private:
    void search(bool forwards, bool fromSelection);
    void updateColors();

    term::TerminalView* m_terminal;
    FindField* m_field;
    onyx::ui::HeaderButton* m_previous;
    onyx::ui::HeaderButton* m_next;
    onyx::ui::HeaderButton* m_close;
    onyx::base::Subscription m_findResult;
    bool m_notFound = false;
    onyx::ui::Color m_background = onyx::ui::Color::rgb(0x1A1B26);
    onyx::ui::Color m_text = onyx::ui::Color::rgb(0xC0CAF5);
    onyx::ui::Color m_error = onyx::ui::Color::rgb(0xF7768E);
    onyx::ui::Color m_accent = onyx::ui::Color::rgb(0x7AA2F7);
    bool m_darkMode = true;
};

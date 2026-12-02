// SPDX-FileCopyrightText: 2026 Reion Wong <reionwong@gmail.com>
// SPDX-License-Identifier: BSD-3-Clause

#pragma once

#include <memory>

namespace onyx::ui {
class DialogWindow;
class Window;
}

// Help > Keyboard Shortcuts: the keys, in cards by what they do, as the
// Video Player lists its own.
class ShortcutsDialog
{
public:
    explicit ShortcutsDialog(onyx::ui::Window* parent);
    ~ShortcutsDialog();

    void show();

private:
    class Card;
    class Column;
    class Row;
    class Scroller;

    onyx::ui::Window* m_parent;
    std::unique_ptr<onyx::ui::DialogWindow> m_dialog;
};

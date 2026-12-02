// SPDX-FileCopyrightText: 2026 Reion Wong <reionwong@gmail.com>
// SPDX-License-Identifier: BSD-3-Clause

#ifndef SYNTAXTHEME_H
#define SYNTAXTHEME_H

#include "syntax.h"

#include "ui/geometry.h"

// The text area's own colours and one per syntax style, in a light and a dark
// variant that follow the system appearance.
struct SyntaxTheme
{
    onyx::ui::Color background;
    onyx::ui::Color text;
    onyx::ui::Color gutterText;
    onyx::ui::Color currentLine;
    onyx::ui::Color selection;
    onyx::ui::Color match;
    onyx::ui::Color currentMatch;
    onyx::ui::Color bracket;
    onyx::ui::Color whitespace;
    onyx::ui::Color styles[int(SyntaxStyle::Count)];

    static SyntaxTheme theme(bool dark, onyx::ui::Color accent);
    // The background the theme gives the text area, which the window takes.
    static onyx::ui::Color windowBackground(bool dark);
};

#endif

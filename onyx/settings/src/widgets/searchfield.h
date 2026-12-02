// SPDX-FileCopyrightText: 2026 Reion Wong <reionwong@gmail.com>
// SPDX-License-Identifier: BSD-3-Clause

#pragma once

#include "ui/search_field.h"

namespace settings {

// Settings' search field: the toolkit's pill at 28 high, its glyphs 8 from
// the ends and 4 from the text.
class SearchField : public onyx::ui::SearchField
{
public:
    SearchField();

    onyx::ui::SizeF sizeHint() const override;
};

} // namespace settings

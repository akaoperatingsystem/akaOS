// SPDX-FileCopyrightText: 2026 Reion Wong <reionwong@gmail.com>
// SPDX-License-Identifier: BSD-3-Clause

#include "base/i18n.h"
#include "widgets/card.h"
#include "widgets/listrow.h"
#include "widgets/sections.h"
#include "window/page.h"
#include "window/pagelist.h"

using namespace onyx::ui;
using onyx::i18n::tr;

namespace settings {

namespace {

class LicensesPage : public Page
{
public:
    explicit LicensesPage(SettingsWindow& window)
        : Page(window, tr("Open-Source Licenses"))
    {
        Section* onyx = content()->addChild<Section>("Onyx");
        Card* onyxCard = onyx->addChild<Card>(Card::Style::List);
        onyxCard->addChild<InfoRow>(tr("Desktop and applications"), "BSD-3-Clause")->setName("licenses:notice");
        onyx->addChild<Footnote>(tr("Terminal and the icon theme are under the GNU General Public License 3.0."))
                ->setName("licenses:footnote");

        Section* compositor = content()->addChild<Section>(tr("Compositor"));
        Card* compositorCard = compositor->addChild<Card>(Card::Style::List);
        compositorCard->addChild<InfoRow>(tr("Wayland and window management, designed after Chromium's Exo and Ash"),
                                          "BSD-3-Clause")
                ->setName("licenses:notice");
        compositorCard->addChild<InfoRow>(tr("Xwayland window manager and selection bridge, adapted from sommelier"),
                                          "BSD-3-Clause")
                ->setName("licenses:notice");
        compositorCard->addChild<InfoRow>(tr("Pointer acceleration curve"), "APSL-2.0")->setName("licenses:notice");
        // Apple Public Source License 2.0, section 2.3: the executable carries a notice of where its source is.
        compositor->addChild<Footnote>(
                tr("The source code of the pointer acceleration curve is available under the Apple Public Source "
                   "License 2.0 at https://github.com/akaoperatingsystem/onyx"))
                ->setName("licenses:footnote");
    }
};

} // namespace

static const PageRegistration registration("licenses", [](SettingsWindow& window) -> std::unique_ptr<Page> {
    return std::make_unique<LicensesPage>(window);
});

} // namespace settings

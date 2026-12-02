// SPDX-FileCopyrightText: 2026 Reion Wong <reionwong@gmail.com>
// SPDX-License-Identifier: BSD-3-Clause

#pragma once

#include <memory>
#include <string>

#include "base/signal.h"
#include "onyx/fprint/fingerprint_reader.h"
#include "widgets/formdialog.h"

namespace onyx::ui {
class Animation;
class DialogButton;
class Label;
class RowLayout;
}

namespace settings {

class FingerprintView;

// Records one fingerprint: a print that fills in as the finger is placed on
// the sensor again and again, and what to do next under it. It opens on an
// enrollment that has started, and closes at once when polkit was refused.
// Cancel (or Escape) closes it and stops the enrollment.
class EnrollDialog : public FormDialog
{
public:
    EnrollDialog(SettingsWindow& parent, onyx::fprint::Reader& reader,
                 std::unique_ptr<onyx::fprint::Enrollment> enrollment);
    ~EnrollDialog() override;

private:
    void watch();
    void update();
    void tryAgain();
    void showAction(bool show);

    onyx::fprint::Reader& m_reader;
    std::unique_ptr<onyx::fprint::Enrollment> m_enrollment;
    onyx::base::Subscription m_changed;
    FingerprintView* m_print;
    onyx::ui::Label* m_title;
    onyx::ui::Label* m_detail;
    onyx::ui::RowLayout* m_buttons;
    std::unique_ptr<onyx::ui::Animation> m_fade;
    onyx::ui::DialogButton* m_cancel;
    onyx::ui::DialogButton* m_action;
};

} // namespace settings

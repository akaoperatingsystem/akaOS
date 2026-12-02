// Copyright 2019 The Chromium Authors
// Copyright 2026 Reion Wong <reionwong@gmail.com>
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE.chromium file.
//
// Upstream: chromium/src/ui/wm/core/shadow_controller_delegate.h
// Revision: 7acd40ddefff49c9d36144999aafdbb674dbd07a

#ifndef ONYX_WM_SHADOW_CONTROLLER_DELEGATE_H_
#define ONYX_WM_SHADOW_CONTROLLER_DELEGATE_H_

#include "wm/shadow_types.h"

namespace onyx::wm {

class Window;

class ShadowControllerDelegate
{
public:
    virtual ~ShadowControllerDelegate() = default;

    // False means the compositor draws no shadow at all for this window.
    virtual bool shouldShowShadowForWindow(const Window* window) = 0;

    // Only asked when shouldShowShadowForWindow said yes; returning None is allowed.
    virtual ShadowElevation elevationForWindow(const Window* window) = 0;
};

} // namespace onyx::wm

#endif // ONYX_WM_SHADOW_CONTROLLER_DELEGATE_H_

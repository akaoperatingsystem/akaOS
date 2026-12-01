#!/usr/bin/env python3
"""Apply the deterministic Onyx privacy patch to the pinned Cutefish sources.

The source checkouts are never fetched or reset here.  A first run requires the
pinned Git revisions and pristine tracked files, validates every edit in memory,
and only then writes the changes.  The small manifest beside the repositories
makes later runs strict no-ops: any missing, reverted, or additionally modified
file is an error rather than a reason to guess at new upstream text.
"""

from __future__ import annotations

import argparse
from collections import OrderedDict
from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path
import re
import sys
from typing import Iterable


PATCH_ID = "onyx-privacy-v1"
MANIFEST_NAME = ".onyx-privacy-patched.json"
PRISTINE_MANIFEST = Path(__file__).resolve().parents[1] / "config" / "onyx-pristine.sha256"

# Only repositories touched by this patch are required.  The values are the
# revisions in config/onyx-sources.lock at the time the guards were written.
EXPECTED_REVISIONS = {
    "calculator": "c99dbc2c401d530c2a18e5b5d03084a1ebde5ebe",
    "calendar": "3b04d05111bab3780defeb7a93c9ac887297c5d9",
    "cutefish-compositor": "ee710a6b869997a06b7cb25917285fdf551bb187",
    "cutefish-core": "a4c62455ff628dda79d6650bae7be2eddce05099",
    "cutefish-framework": "14c7d5788a48930bf980d84164bdf9721f379e33",
    "cutefish-toolkit": "111537ff7c6a92f41dcd96ca60f53cacc83b770c",
    "icons": "79e92537a2c67d7023db9fd9395b36f09de18218",
    "preview": "9b51e945760f3c7b1dcdf4879f94e2598dd50e81",
    "settings": "ea2b36b596c75c3b9eebbdab1d6f2a166b8d5dbb",
    "system-monitor": "e309f89d0f019c4ebb723da01f2b8e2c1a898b1a",
    "terminal": "d7ba4b534240e7f79ff27609a9a1ec98312221c4",
    "text-editor": "60a1ed611b8cbcecdb657b27e7ff77221af2c3ea",
    "video-player": "c773dc6cecd7bd8c76681a7c40ac58dda5d7ac92",
}

FORBIDDEN_REPOSITORIES = {
    "cutefish-computer-use",
    "computer-use",
    "telemetry",
    "analytics",
    "crash-uploader",
    "electron",
    "webview",
}


class PatchError(RuntimeError):
    pass


@dataclass(frozen=True)
class Replace:
    old: str
    new: str
    count: int = 1


@dataclass(frozen=True)
class Cut:
    start: str
    end: str | None = None


Operation = Replace | Cut
PATCHES: "OrderedDict[str, tuple[Operation, ...]]" = OrderedDict()
DELETIONS: set[str] = set()


def R(path: str, old: str, new: str, count: int = 1) -> None:
    PATCHES.setdefault(path, ())
    PATCHES[path] += (Replace(old, new, count),)


def E(path: str, old: str, count: int = 1) -> None:
    R(path, old, "", count)


def C(path: str, start: str, end: str | None = None) -> None:
    PATCHES.setdefault(path, ())
    PATCHES[path] += (Cut(start, end),)


def D(path: str) -> None:
    DELETIONS.add(path)


def replace_exact(text: str, spec: Replace, label: str) -> str:
    found = text.count(spec.old)
    if found != spec.count:
        raise PatchError(
            f"{label}: expected exactly {spec.count} occurrence(s) of guarded text, "
            f"found {found}: {spec.old[:100]!r}"
        )
    return text.replace(spec.old, spec.new, spec.count)


def cut_exact(text: str, spec: Cut, label: str) -> str:
    if text.count(spec.start) != 1:
        raise PatchError(f"{label}: guarded block start is not unique: {spec.start[:100]!r}")
    start = text.index(spec.start)
    if spec.end is None:
        end = len(text)
    else:
        if text.count(spec.end) != 1:
            raise PatchError(f"{label}: guarded block end is not unique: {spec.end[:100]!r}")
        end = text.index(spec.end)
        if end < start:
            raise PatchError(f"{label}: guarded block end precedes its start")
    return text[:start] + text[end:]


def apply_operations(text: str, operations: Iterable[Operation], label: str) -> str:
    for operation in operations:
        if isinstance(operation, Replace):
            text = replace_exact(text, operation, label)
        else:
            text = cut_exact(text, operation, label)
    return text


# ---------------------------------------------------------------------------
# cutefish-compositor: remove the computer-control stack and its shell UI.
# ---------------------------------------------------------------------------

COMPOSITOR = "cutefish-compositor/"
R(COMPOSITOR + "CMakeLists.txt", '    DESCRIPTION "Cutefish Wayland compositor and window manager"',
  '    DESCRIPTION "Onyx Wayland compositor and window manager"')
E(COMPOSITOR + "CMakeLists.txt",
  "cutefish_wayland_protocol(cutefish-computer-control-v1\n"
  "    ${CUTEFISH_PRIVATE_PROTOCOL_DIR}/cutefish-computer-control-v1.xml)\n")
R(COMPOSITOR + "CMakeLists.txt",
  "    ${linux-drm-syncobj-v1_SOURCES} ${cutefish-shell-v1_SOURCES}\n"
  "    ${cutefish-computer-control-v1_SOURCES})",
  "    ${linux-drm-syncobj-v1_SOURCES} ${cutefish-shell-v1_SOURCES})")
C(COMPOSITOR + "CMakeLists.txt", "add_library(cutefish-computer-control STATIC",
  "add_library(cutefish-accelerators STATIC")
E(COMPOSITOR + "CMakeLists.txt",
  "    src/wayland/protocols/cutefish_computer_control.cpp\n"
  "    src/wayland/protocols/cutefish_computer_control.h\n")
R(COMPOSITOR + "CMakeLists.txt",
  "           cutefish-input cutefish-input-method-settings cutefish-computer-control\n",
  "           cutefish-input cutefish-input-method-settings\n")
E(COMPOSITOR + "CMakeLists.txt",
  "    src/core/computer_control_environment.cpp\n"
  "    src/core/computer_control_environment.h\n")
R(COMPOSITOR + "CMakeLists.txt", '"PAM service file for Cutefish lock-screen authentication"',
  '"PAM service file for Onyx lock-screen authentication"')
R(COMPOSITOR + "CMakeLists.txt", '"PAM service file for Cutefish fingerprint unlock"',
  '"PAM service file for Onyx fingerprint unlock"')

R(COMPOSITOR + "src/core/compositor_options.cpp", '    parser.setApplicationDescription("Cutefish Wayland compositor");',
  '    parser.setApplicationDescription("Onyx Wayland compositor");')
E(COMPOSITOR + "src/core/compositor_options.cpp",
  '    parser.addOption({"computer-control-client",\n'
  '                      "Allow this executable to ask for control of the computer (repeatable).",\n'
  '                      "path"});\n')
E(COMPOSITOR + "src/core/compositor_options.cpp",
  '    options.computerControlClients = parser.values("computer-control-client");\n')
E(COMPOSITOR + "src/core/compositor_options.h", "    std::vector<std::string> computerControlClients;\n")

E(COMPOSITOR + "src/core/compositor_shell.cpp",
  '#include "computer_control/controller.h"\n'
  '#include "computer_control/permission_consent.h"\n'
  '#include "computer_control/remembered_apps.h"\n')
E(COMPOSITOR + "src/core/compositor_shell.cpp", '#include "core/computer_control_environment.h"\n')
C(COMPOSITOR + "src/core/compositor_shell.cpp",
  "void CompositorShell::ComputerControlPolicy::setController(",
  "CompositorShell::CompositorShell(const CompositorOptions &options)")
C(COMPOSITOR + "src/core/compositor_shell.cpp", "void CompositorShell::initComputerControl()",
  "void CompositorShell::initAccelerators()")
E(COMPOSITOR + "src/core/compositor_shell.cpp", "    m_sessionController.addObserver(&m_computerControlPolicy);\n")
R(COMPOSITOR + "src/core/compositor_shell.cpp",
  "    // Before Wayland, whose control global and capture filter read it.\n"
  "    initComputerControl();\n",
  "    // Before Wayland, whose capture filter reads the input manager.\n")
C(COMPOSITOR + "src/core/compositor_shell.cpp", "    if (m_computerControl) {\n",
  "    bar->setAppMenus(")
E(COMPOSITOR + "src/core/compositor_shell.cpp",
  '            withExecutables({"/usr/bin/cutefish-computer-use"}, m_options.computerControlClients),\n')
E(COMPOSITOR + "src/core/compositor_shell.cpp", "    dependencies.computerControl = m_computerControl.get();\n")
R(COMPOSITOR + "src/core/compositor_shell.cpp",
  "    m_xwayland.reset();\n",
  "#ifdef CUTEFISH_ENABLE_XWAYLAND\n    m_xwayland.reset();\n#endif\n")
R(COMPOSITOR + "src/core/compositor_shell.cpp",
  "    if (!m_backend->initRenderer() || !m_backend->refreshDevices())\n"
  "        return false;\n",
  "    if (!m_backend->initRenderer() || !m_backend->refreshDevices())\n"
  "        return false;\n\n"
  "    if (auto *eglRenderer = m_backend->renderer()) {\n"
  "        const std::string &gl = eglRenderer->glesRenderer();\n"
  '        if (gl.find("softpipe") != std::string::npos ||\n'
  '            gl.find("llvmpipe") != std::string::npos ||\n'
  '            gl.find("swrast") != std::string::npos) {\n'
  "            toolkit::setGpuRenderingAllowed(false);\n"
  "        }\n"
  "    }\n")
E(COMPOSITOR + "src/core/compositor_shell.cpp",
  "    // With input stopped, so what the agent holds is left to the seat's teardown.\n"
  "    m_computerControlPolicy.setController(nullptr);\n"
  "    m_computerControlDrawn.reset();\n"
  "    m_menuBarAgentControl.reset();\n"
  "    m_computerControl.reset();\n")

C(COMPOSITOR + "src/core/compositor_shell.h", "namespace computer_control {", "namespace display {")
E(COMPOSITOR + "src/core/compositor_shell.h", "    void initComputerControl();\n")
C(COMPOSITOR + "src/core/compositor_shell.h",
  "    // A blocked session ends an agent's control, and a pending request for it.\n",
  "    const CompositorOptions m_options;")
E(COMPOSITOR + "src/core/compositor_shell.h", "    ComputerControlPolicy m_computerControlPolicy;\n")
C(COMPOSITOR + "src/core/compositor_shell.h",
  "    // The consent outlives the controller, which goes before the input manager it\n",
  "    compositor::Output m_outputModel;")
R(COMPOSITOR + "src/core/compositor_shell.h",
  "namespace xwayland {\nclass XwaylandServer;\n}\n",
  "#ifdef CUTEFISH_ENABLE_XWAYLAND\nnamespace xwayland {\nclass XwaylandServer;\n}\n#endif\n")
R(COMPOSITOR + "src/core/compositor_shell.h",
  "    std::unique_ptr<xwayland::XwaylandServer> m_xwayland;\n",
  "#ifdef CUTEFISH_ENABLE_XWAYLAND\n    std::unique_ptr<xwayland::XwaylandServer> m_xwayland;\n#endif\n")
E(COMPOSITOR + "src/core/compositor_shell.h",
  "    base::Subscription m_computerControlDrawn;\n"
  "    base::Subscription m_menuBarAgentControl;\n")

E(COMPOSITOR + "src/wayland/protocol_globals.cpp", '#include "computer_control/controller.h"\n')
E(COMPOSITOR + "src/wayland/protocol_globals.cpp", '#include "wayland/protocols/cutefish_computer_control.h"\n')
R(COMPOSITOR + "src/wayland/protocol_globals.cpp",
  "            && registerCapture() && registerComputerControl() && registerWindowPlacement()\n",
  "            && registerCapture() && registerWindowPlacement()\n")
R(COMPOSITOR + "src/wayland/protocol_globals.cpp",
  "    // The computer-use service binds the output managers early: it cannot bind once it has dropped its /proc identity.\n"
  "    const auto authorize = [security = m_deps.security, privileged = m_privileged.get(),\n"
  "                            control = m_deps.computerControl](const wl_client *client) {\n"
  "        return privileged->isTrusted(client) || privileged->isCaptureConnection(client)\n"
  "                || security->canCaptureOutputs(client) || (control && control->allowsCapture(client));\n"
  "    };\n"
  "    const auto visible = [security = m_deps.security, authorize](const wl_client *client) {\n"
  "        return authorize(client) || security->canControlComputer(client);\n"
  "    };\n",
  "    // Capture clients bind the output managers before dropping their /proc identity.\n"
  "    const auto authorize = [security = m_deps.security, privileged = m_privileged.get()](\n"
  "                            const wl_client *client) {\n"
  "        return privileged->isTrusted(client) || privileged->isCaptureConnection(client)\n"
  "                || security->canCaptureOutputs(client);\n"
  "    };\n"
  "    const auto visible = [authorize](const wl_client *client) { return authorize(client); };\n")
C(COMPOSITOR + "src/wayland/protocol_globals.cpp", "bool ProtocolGlobals::registerComputerControl()",
  "bool ProtocolGlobals::registerWindowPlacement()")
E(COMPOSITOR + "src/wayland/protocol_globals.cpp",
  "    if (m_privileged && m_computerControl)\n"
  "        m_privileged->removeRestrictedGlobal(m_computerControl->global());\n"
  "    m_computerControl.reset();\n")

C(COMPOSITOR + "src/wayland/protocol_globals.h", "namespace computer_control {", "namespace input {")
E(COMPOSITOR + "src/wayland/protocol_globals.h", "class WaylandComputerControl;\n")
E(COMPOSITOR + "src/wayland/protocol_globals.h",
  "        // Null leaves computer control out.\n"
  "        computer_control::Controller *computerControl = nullptr;\n")
E(COMPOSITOR + "src/wayland/protocol_globals.h", "    bool registerComputerControl();\n")
E(COMPOSITOR + "src/wayland/protocol_globals.h", "    std::unique_ptr<WaylandComputerControl> m_computerControl;\n")

E(COMPOSITOR + "src/wayland/security_delegate.h",
  "    // The computer-use service, which may ask the user to let an agent drive\n"
  "    // the seat, and reads the screen while it does.\n"
  "    virtual bool canControlComputer(const wl_client *) const { return false; }\n")
R(COMPOSITOR + "src/wayland/security_delegate.h",
  "                               bool captureEnabled,\n"
  "                               const std::vector<std::string> &computerControlClients = {},\n"
  "                               const std::vector<std::string> &windowPlacementClients = {});",
  "                               bool captureEnabled,\n"
  "                               const std::vector<std::string> &windowPlacementClients = {});")
E(COMPOSITOR + "src/wayland/security_delegate.h", "    bool canControlComputer(const wl_client *client) const override;\n")
E(COMPOSITOR + "src/wayland/security_delegate.h", "    const std::vector<std::string> m_computerControlClients;\n")
R(COMPOSITOR + "src/wayland/security_delegate.h",
  "    // Capture has nothing to read without a display, and computer control\n"
  "    // nothing to show.\n",
  "    // Capture has nothing to read without a display.\n")
R(COMPOSITOR + "src/wayland/security_delegate.cpp",
  "        const std::vector<std::string> &systemDialogClients, bool captureEnabled,\n"
  "        const std::vector<std::string> &computerControlClients,\n"
  "        const std::vector<std::string> &windowPlacementClients)",
  "        const std::vector<std::string> &systemDialogClients, bool captureEnabled,\n"
  "        const std::vector<std::string> &windowPlacementClients)")
E(COMPOSITOR + "src/wayland/security_delegate.cpp",
  "    , m_computerControlClients(canonicalPaths(computerControlClients))\n")
C(COMPOSITOR + "src/wayland/security_delegate.cpp",
  "bool ExecutableSecurityDelegate::canControlComputer(",
  "bool ExecutableSecurityDelegate::canPlaceWindows(")

E(COMPOSITOR + "src/shell/menubar/menu_bar_window.h",
  "    void setAgentControl(bool active);\n"
  "    std::function<void()> onStopAgentControl;\n")
E(COMPOSITOR + "src/shell/menubar/menu_bar_window.h", "    StopItem *m_agentControl = nullptr;\n")
C(COMPOSITOR + "src/shell/menubar/menu_bar_window.cpp", "    m_agentControl = m_root->addChild<StopItem>(this);\n",
  "    m_statusItems = m_root->addChild<StatusItemsView>(")
E(COMPOSITOR + "src/shell/menubar/menu_bar_window.cpp", "    m_agentControl->updateLook();\n")
C(COMPOSITOR + "src/shell/menubar/menu_bar_window.cpp", "void MenuBarWindow::setAgentControl(",
  "void MenuBarWindow::layoutRow()")
E(COMPOSITOR + "src/shell/menubar/menu_bar_window.cpp",
  "    preferred(m_agentControl, m_agentControl->preferredWidth());\n")

R(COMPOSITOR + "src/input/input_manager.h",
  "    // A point already in global logical coordinates, from a source other than\n"
  "    // a device (computer control).\n",
  "    // A point already in global logical coordinates, from a source other than a device.\n")
R(COMPOSITOR + "src/session/window_debug_service.cpp",
  "    // Where the computer control puts the pointer: logical, whatever the scale.\n",
  "    // Logical coordinates, whatever the scale.\n")

E(COMPOSITOR + "tests/CMakeLists.txt",
  "cutefish_add_test(computer_control_test cutefish-computer-control)\n"
  "cutefish_add_test(remembered_apps_test cutefish-computer-control)\n")
R(COMPOSITOR + "tests/CMakeLists.txt",
  "cutefish_add_test(shell_test cutefish-shell cutefish-computer-control cutefish-session\n"
  "    cutefish-wayland-input)\n"
  "target_sources(shell_test PRIVATE ${PROJECT_SOURCE_DIR}/src/core/computer_control_environment.cpp)\n",
  "cutefish_add_test(shell_test cutefish-shell cutefish-session cutefish-wayland-input)\n")
R(COMPOSITOR + "tests/CMakeLists.txt",
  'target_compile_definitions(window_visual_toolkit_test PRIVATE\n'
  '    TOOLKIT_RESIZE_CLIENT="$<TARGET_FILE:toolkit-resize-client>"\n'
  '    ELECTRON_VISUAL_CLIENT="${CMAKE_CURRENT_SOURCE_DIR}/visuals/electron_client.js")',
  'target_compile_definitions(window_visual_toolkit_test PRIVATE\n'
  '    TOOLKIT_RESIZE_CLIENT="$<TARGET_FILE:toolkit-resize-client>")')
E(COMPOSITOR + "tests/protocol_fuzzer.cpp", "    bool canControlComputer(const wl_client *) const override { return true; }\n\n")
R(COMPOSITOR + "tests/protocol_binding_test.cpp",
  "    bool canControlComputer(const wl_client *client) const override\n"
  "    {\n"
  "        return client && client == computerUse;\n"
  "    }\n\n",
  "")
E(COMPOSITOR + "tests/protocol_binding_test.cpp", "    const wl_client *computerUse = nullptr;\n")
R(COMPOSITOR + "tests/protocol_binding_test.cpp",
  "    std::unique_ptr<Client> connect(bool trusted = false, bool computerUse = false, bool typist = false)",
  "    std::unique_ptr<Client> connect(bool trusted = false, bool typist = false)")
E(COMPOSITOR + "tests/protocol_binding_test.cpp",
  "        if (computerUse)\n"
  "            m_security.computerUse = serverClient;\n")
C(COMPOSITOR + "tests/protocol_binding_test.cpp",
  "TEST_F(ProtocolBindingTest, TheComputerUseServiceBindsOutputCaptureButSeesNoWindows)",
  "TEST_F(ProtocolBindingTest, ATypistSeesTheVirtualKeyboardAlone)")
E(COMPOSITOR + "tests/shell_test.cpp",
  '#include "computer_control/controller.h"\n'
  '#include "core/computer_control_environment.h"\n')
C(COMPOSITOR + "tests/shell_test.cpp", "class RejectionRecorder : public computer_control::ControlClient",
  "class TestPanel : public shell::Component")
C(COMPOSITOR + "tests/shell_test.cpp", "TEST_F(ShellTest, ComputerControlLeavesTheShellsSecretPromptsAlone)")
C(COMPOSITOR + "tests/window_visual_toolkit_test.cpp", "TEST(WindowVisualToolkit, ElectronClientChrome)",
  "TEST(WindowVisualToolkit, ToolkitInteractiveResize)")

for path in (
    "protocols/cutefish-computer-control-v1.xml",
    "src/computer_control/controller.cpp",
    "src/computer_control/controller.h",
    "src/computer_control/permission_consent.cpp",
    "src/computer_control/permission_consent.h",
    "src/computer_control/remembered_apps.cpp",
    "src/computer_control/remembered_apps.h",
    "src/core/computer_control_environment.cpp",
    "src/core/computer_control_environment.h",
    "src/wayland/protocols/cutefish_computer_control.cpp",
    "src/wayland/protocols/cutefish_computer_control.h",
    "tests/computer_control_test.cpp",
    "tests/remembered_apps_test.cpp",
    "tests/visuals/electron_client.js",
):
    D(COMPOSITOR + path)

# User-visible compositor identity.  Executable, D-Bus, protocol, theme and
# installation names deliberately remain compatible with the rest of the stack.
R(COMPOSITOR + "src/compositor/output.h", '    std::string name = "Cutefish-1";', '    std::string name = "Onyx-1";')
R(COMPOSITOR + "src/backend/headless/headless_backend.cpp", '    primary->name = "Cutefish-1";', '    primary->name = "Onyx-1";')
R(COMPOSITOR + "src/backend/headless/headless_backend.cpp", '        model->name = "Cutefish-" + std::to_string(index + 1);',
  '        model->name = "Onyx-" + std::to_string(index + 1);')
R(COMPOSITOR + "src/xwayland/xwm.cpp", '        const char name[] = "Cutefish";', '        const char name[] = "Onyx";')
R(COMPOSITOR + "src/shell/notification/notification_server.cpp", '("Cutefish", "CutefishOS", "1.0", "1.2")',
  '("Onyx", "Onyx", "1.0", "1.2")')
R(COMPOSITOR + "src/shell/menubar/device_usage.cpp", 'PW_KEY_APP_NAME, "Cutefish Privacy"', 'PW_KEY_APP_NAME, "Onyx Privacy"')
R(COMPOSITOR + "src/session/power_button.cpp", 'std::string("handle-power-key"), std::string("Cutefish")',
  'std::string("handle-power-key"), std::string("Onyx")')
R(COMPOSITOR + "src/session/sleep_lock.cpp", 'std::string("sleep"), std::string("Cutefish")',
  'std::string("sleep"), std::string("Onyx")')
R(COMPOSITOR + "data/cutefish-screenshot.desktop", "OnlyShowIn=Cutefish;", "OnlyShowIn=Onyx;")

# ---------------------------------------------------------------------------
# cutefish-core: crash journal/dialogs, automatic update checks, session output.
# ---------------------------------------------------------------------------

CORE = "cutefish-core/"
E(CORE + "cutefish-services/CMakeLists.txt",
  "    crash/coredump.cpp\n"
  "    crash/coredump.h\n"
  "    crash/coredumpjournal.cpp\n"
  "    crash/coredumpjournal.h\n"
  "    crash/crashdialog.cpp\n"
  "    crash/crashdialog.h\n"
  "    crash/crashmanager.cpp\n"
  "    crash/crashmanager.h\n")
E(CORE + "cutefish-services/application.cpp", '#include "crash/crashmanager.h"\n')
R(CORE + "cutefish-services/application.cpp",
  "    // The crash dialogs and permission prompts in this process follow too.\n",
  "    // The permission prompts in this process follow too.\n")
E(CORE + "cutefish-services/application.cpp",
  "    m_crashManager = std::make_unique<CrashManager>([this] { return m_themeManager->systemFixedFont(); });\n")
E(CORE + "cutefish-services/application.h", "class CrashManager;\n")
E(CORE + "cutefish-services/application.h", "    std::unique_ptr<CrashManager> m_crashManager;\n")
for path in (
    "crash/coredump.cpp",
    "crash/coredump.h",
    "crash/coredumpjournal.cpp",
    "crash/coredumpjournal.h",
    "crash/crashdialog.cpp",
    "crash/crashdialog.h",
    "crash/crashmanager.cpp",
    "crash/crashmanager.h",
    "tests/crash_dialog_test.cpp",
    "tests/coredump_test.cpp",
):
    D(CORE + "cutefish-services/" + path)
C(CORE + "cutefish-services/tests/CMakeLists.txt", "add_executable(crash-dialog-test")

# The generic permission service keeps screen sharing, but no longer exposes a
# computer-control consent kind or remembered-app checkbox.
E(CORE + "cutefish-services/permissions/permissionprompt.cpp", '#include "ui/check_box.h"\n')
C(CORE + "cutefish-services/permissions/permissionprompt.cpp",
  "// A check box that tells how far its box sits inside it.", "// The window's view:")
E(CORE + "cutefish-services/permissions/permissionprompt.cpp", '        {"computer-control", "computer"},\n')
R(CORE + "cutefish-services/permissions/permissionprompt.cpp",
  '    if (kind == "screen-recording")\n'
  "        m_ownedContent = std::make_unique<ScreenRecordingContent>(m_application, options);\n"
  "    else\n"
  "        m_ownedContent = std::make_unique<ComputerControlContent>(options);\n",
  "    m_ownedContent = std::make_unique<ScreenRecordingContent>(m_application, options);\n")
R(CORE + "tests/permissions/permission_prompt_test.cpp", 'prompt("", "computer-control", {}, empty);',
  'prompt("", "screen-recording", {}, empty);')
R(CORE + "tests/permissions/permission_prompt_test.cpp", 'prompt("b", "computer-control", {}, first);',
  'prompt("b", "screen-recording", screenRecording(false), first);')
R(CORE + "tests/permissions/permission_prompt_test.cpp", 'prompt("b", "computer-control", {}, second);',
  'prompt("b", "screen-recording", screenRecording(false), second);')
R(CORE + "tests/permissions/permission_prompt_test.cpp",
  '    prompt("t", "computer-control", {{"agent_name", dbus::Variant(std::string("Claude"))}}, answer);',
  '    prompt("t", "screen-recording", screenRecording(false), answer);')
E(CORE + "tests/permissions/permission_prompt_test.cpp",
  '    EXPECT_EQ(prompt->content()->title(), "Let “Claude” control this computer?");\n')
C(CORE + "tests/permissions/permission_prompt_test.cpp", "TEST_F(PermissionPromptTest, AllowingComputerControlChoosesNothing)",
  "TEST_F(PermissionPromptTest, OnlyTheCallerDismisses)")
R(CORE + "tests/permissions/permission_prompt_test.cpp", 'prompt("t", "computer-control", {}, answer);',
  'prompt("t", "screen-recording", screenRecording(false), answer);', count=3)
R(CORE + "tests/permissions/permission_prompt_test.cpp", 'prompt(*caller, "t", "computer-control", {}, answer);',
  'prompt(*caller, "t", "screen-recording", screenRecording(false), answer);')

# Keep PackageKit's user-driven check/update/cancel API.  Only the periodic
# timer, due-check bookkeeping and unsolicited update notification are removed.
E(CORE + "cutefish-services/softwareupdate/softwareupdate.cpp", "#include <chrono>\n#include <ctime>\n")
E(CORE + "cutefish-services/softwareupdate/softwareupdate.cpp",
  'static constexpr const char *kLastCheckKey = "SoftwareUpdate/LastCheck";\n')
E(CORE + "cutefish-services/softwareupdate/softwareupdate.cpp",
  "static constexpr int64_t kCheckAge = 24 * 60 * 60;\n"
  "// The first check waits for the session to settle.\n"
  "static constexpr std::chrono::minutes kFirstCheckDelay(2);\n"
  "static constexpr std::chrono::hours kCheckInterval(1);\n")
E(CORE + "cutefish-services/softwareupdate/softwareupdate.cpp", "    , m_updatesNotification(session)\n")
E(CORE + "cutefish-services/softwareupdate/softwareupdate.cpp", "    setupNotification(m_updatesNotification);\n")
C(CORE + "cutefish-services/softwareupdate/softwareupdate.cpp", "    m_timer.setSingleShot(true);",
  "}\n\nSoftwareUpdate::~SoftwareUpdate()")
E(CORE + "cutefish-services/softwareupdate/softwareupdate.cpp", "        m_backgroundCheck = false;\n")
C(CORE + "cutefish-services/softwareupdate/softwareupdate.cpp", "void SoftwareUpdate::checkIfDue()",
  "// PackageKit can be installed while the session runs")
R(CORE + "cutefish-services/softwareupdate/softwareupdate.cpp",
  "            if (!m_timer.isActive())\n"
  "                m_timer.start(kCheckInterval);\n",
  "")
E(CORE + "cutefish-services/softwareupdate/softwareupdate.cpp",
  "    m_subscriptions.push_back(m_updates->checkFinished.connect([this](bool success) { checkFinished(success); }));\n")
E(CORE + "cutefish-services/softwareupdate/softwareupdate.cpp", "    m_timer.start(kFirstCheckDelay);\n")
C(CORE + "cutefish-services/softwareupdate/softwareupdate.cpp", "void SoftwareUpdate::checkFinished(",
  "void SoftwareUpdate::installed()")
C(CORE + "cutefish-services/softwareupdate/softwareupdate.cpp", "void SoftwareUpdate::notifyUpdates()",
  "void SoftwareUpdate::setupNotification(")
R(CORE + "cutefish-services/softwareupdate/softwareupdate.h", '#include "base/timer.h"\n', "")
R(CORE + "cutefish-services/softwareupdate/softwareupdate.h",
  "// System updates through PackageKit, installed while the session runs:\n"
  "// checked once a day and announced when there are some, installed from\n"
  "// Settings, which reads and drives them through\n"
  "// org.cutefish.Services.SoftwareUpdate. After an install it suggests a\n"
  "// restart until the next boot. Without PackageKit it does nothing.\n",
  "// System updates through PackageKit, checked and installed only when the\n"
  "// user asks through Settings and org.cutefish.Services.SoftwareUpdate.\n"
  "// After an install it suggests a restart until the next boot. Without\n"
  "// PackageKit it does nothing.\n")
R(CORE + "cutefish-services/softwareupdate/softwareupdate.h",
  "    // PackageKit on `system`; the object, the notifications and the restart\n"
  "    // on `session`. `settings` keeps the time of the last check and the boot\n"
  "    // that installed updates.\n",
  "    // PackageKit on `system`; the object, the notification and the restart\n"
  "    // on `session`. `settings` keeps the boot that installed updates.\n")
C(CORE + "cutefish-services/softwareupdate/softwareupdate.h", "    // Checks in the background once a day", "    // Opens Settings")
E(CORE + "cutefish-services/softwareupdate/softwareupdate.h", "    void checkFinished(bool success);\n")
E(CORE + "cutefish-services/softwareupdate/softwareupdate.h", "    void notifyUpdates();\n")
E(CORE + "cutefish-services/softwareupdate/softwareupdate.h", "    Notification m_updatesNotification;\n")
E(CORE + "cutefish-services/softwareupdate/softwareupdate.h",
  "    cutefish::base::Timer m_timer;\n"
  "    bool m_backgroundCheck = false;\n")
C(CORE + "tests/softwareupdate/softwareupdate_test.cpp", "TEST_F(SoftwareUpdateTest, ADueCheckAnnouncesTheUpdates)",
  "TEST_F(SoftwareUpdateTest, AnInstallSuggestsARestart)")
E(CORE + "tests/softwareupdate/softwareupdate_test.cpp",
  '    EXPECT_TRUE(settings->contains("SoftwareUpdate/LastCheck"));\n')
E(CORE + "tests/softwareupdate/softwareupdate_test.cpp", "    service->checkIfDue();\n")

E(CORE + "session/CMakeLists.txt", "pkg_check_modules(Systemd REQUIRED IMPORTED_TARGET libsystemd)\n\n")
E(CORE + "session/CMakeLists.txt", "    journalstream.cpp\n")
E(CORE + "session/CMakeLists.txt", "        PkgConfig::Systemd\n")
E(CORE + "session/CMakeLists.txt",
  "install(FILES document-portal-stop.conf\n"
  "        DESTINATION /usr/lib/systemd/user/xdg-document-portal.service.d\n"
  "        RENAME cutefish-session.conf)\n")
E(CORE + "session/main.cpp", '#include "journalstream.h"\n')
E(CORE + "session/main.cpp", '    useOwnJournalStream("cutefish-session");\n\n')
E(CORE + "session/processmanager.cpp", '#include <systemd/sd-bus.h>\n\n')
E(CORE + "session/processmanager.cpp", '#include "journalstream.h"\n')
E(CORE + "session/processmanager.cpp",
  "    // Only a running notification server shows it; none is started for it.\n"
  "    sd_bus_message_set_auto_start(notify.get(), 0);\n")
R(CORE + "session/processmanager.cpp", "    if (!startWithOwnJournalStream(*process, program, arguments)) {",
  "    if (!process->start(program, arguments)) {")
E(CORE + "session/compositorprocess.cpp", '#include "journalstream.h"\n')
R(CORE + "session/compositorprocess.cpp", "    const bool started = startWithOwnJournalStream(m_process, program, arguments);",
  "    const bool started = m_process.start(program, arguments);")
E(CORE + "session/shellprocess.cpp", '#include "journalstream.h"\n')
R(CORE + "session/shellprocess.cpp", "    const bool started = startWithOwnJournalStream(m_process, program, arguments);",
  "    const bool started = m_process.start(program, arguments);")
D(CORE + "session/journalstream.cpp")
D(CORE + "session/journalstream.h")
D(CORE + "session/document-portal-stop.conf")
D(CORE + "session/tests/journal_stream_test.cpp")
E(CORE + "session/tests/CMakeLists.txt", "pkg_check_modules(Systemd REQUIRED IMPORTED_TARGET libsystemd)\n\n")
R(CORE + "session/tests/CMakeLists.txt",
  "session_test(session-lifecycle SOURCES lifecycle_test.cpp ${SESSION_DIR}/compositorprocess.cpp\n"
  "             ${SESSION_DIR}/journalstream.cpp)\n"
  "target_link_libraries(session-lifecycle-test PRIVATE PkgConfig::Systemd)\n"
  "session_test(shell-lifecycle SOURCES shell_lifecycle_test.cpp ${SESSION_DIR}/shellprocess.cpp\n"
  "             ${SESSION_DIR}/shellconnection.cpp ${SESSION_DIR}/journalstream.cpp)\n"
  "target_link_libraries(shell-lifecycle-test PRIVATE PkgConfig::Systemd)\n"
  "session_test(journal-stream SOURCES journal_stream_test.cpp ${SESSION_DIR}/journalstream.cpp)\n"
  "target_link_libraries(journal-stream-test PRIVATE PkgConfig::Systemd GTest::gtest_main)\n",
  "session_test(session-lifecycle SOURCES lifecycle_test.cpp ${SESSION_DIR}/compositorprocess.cpp)\n"
  "session_test(shell-lifecycle SOURCES shell_lifecycle_test.cpp ${SESSION_DIR}/shellprocess.cpp\n"
  "             ${SESSION_DIR}/shellconnection.cpp)\n")

R(CORE + "session/application.cpp", '    parser.setApplicationDescription("Cutefish Session");',
  '    parser.setApplicationDescription("Onyx Session");')
R(CORE + "session/application.cpp", '    setenv("DESKTOP_SESSION", "Cutefish", 1);',
  '    setenv("DESKTOP_SESSION", "Onyx", 1);')
R(CORE + "session/application.cpp", '    setenv("XDG_CURRENT_DESKTOP", "Cutefish", 1);',
  '    setenv("XDG_CURRENT_DESKTOP", "Onyx", 1);')
R(CORE + "session/application.cpp", '    setenv("XDG_SESSION_DESKTOP", "Cutefish", 1);',
  '    setenv("XDG_SESSION_DESKTOP", "Onyx", 1);')
R(CORE + "session/processmanager.cpp", 'environmentValue("XDG_CURRENT_DESKTOP", "Cutefish")',
  'environmentValue("XDG_CURRENT_DESKTOP", "Onyx")')
R(CORE + "session/processmanager.cpp", '    m_compositorProcess->start(kCompositor, m_waylandSocket, m_controlSocket, 15000,',
  '    m_compositorProcess->start(kCompositor, m_waylandSocket, m_controlSocket, 120000,')
R(CORE + "session/cutefish-wayland.desktop", "Name=Cutefish (Wayland)", "Name=Onyx (Wayland)")
R(CORE + "session/cutefish-wayland.desktop", "Comment=Cutefish desktop session", "Comment=Onyx desktop session")
R(CORE + "session/cutefish-wayland.desktop", "DesktopNames=Cutefish;", "DesktopNames=Onyx;")
R(CORE + "session/cutefish-wayland-session", "export XDG_CURRENT_DESKTOP=Cutefish", "export XDG_CURRENT_DESKTOP=Onyx")
R(CORE + "session/cutefish-wayland-session", "export XDG_SESSION_DESKTOP=Cutefish", "export XDG_SESSION_DESKTOP=Onyx")
R(CORE + "session/cutefish-wayland-session", "export DESKTOP_SESSION=Cutefish", "export DESKTOP_SESSION=Onyx")
R(CORE + "cutefish-services/power/displaypolicy.cpp", 'std::string("handle-lid-switch"), std::string("Cutefish")',
  'std::string("handle-lid-switch"), std::string("Onyx")')
R(CORE + "cutefish-services/power/displaypolicy.cpp", 'std::string("Cutefish manages lid power policy")',
  'std::string("Onyx manages lid power policy")')
for path in (
    "applicationsfolder/cutefish-applications-folder.service.in",
    "locales/cutefish-locales.service.in",
    "privacy/cutefish-privacy.service.in",
):
    R(CORE + path, "Description=Cutefish ", "Description=Onyx ")
for path in (
    "applicationsfolder/org.cutefish.applications-folder.policy",
    "locales/org.cutefish.locales.policy",
    "privacy/org.cutefish.privacy.policy",
):
    R(CORE + path, "<vendor>Cutefish</vendor>", "<vendor>Onyx</vendor>")

# ---------------------------------------------------------------------------
# Settings: remove the remembered-app client/page; keep network and update UI.
# ---------------------------------------------------------------------------

E("settings/CMakeLists.txt", "    privacy/computercontrol.cpp\n")
C("settings/src/window/pagelist.cpp", '    add({.id = "privacy",', '    add({.id = "power",')
for path in (
    "src/pages/privacy/computercontrol.cpp",
    "src/pages/privacy/computercontrol.h",
    "src/pages/privacy/privacypage.cpp",
):
    D("settings/" + path)
R("settings/src/pages/about/aboutpage.cpp", 'Label* name = brand->addChild<Label>("Cutefish");',
  'Label* name = brand->addChild<Label>("Onyx");')
R("settings/src/main.cpp", '           "Cutefish Settings\\n"', '           "Onyx Settings\\n"')
R("settings/src/pages/shortcuts/shortcutspage.cpp",
  'tr("Keyboard shortcuts are managed by the Cutefish compositor, which is not running.")',
  'tr("Keyboard shortcuts are managed by the Onyx compositor, which is not running.")')
R("settings/src/pages/hotcorners/hotcornerspage.cpp",
  'tr("Hot corners are managed by the Cutefish compositor, which is not running.")',
  'tr("Hot corners are managed by the Onyx compositor, which is not running.")')
R("settings/src/pages/keyboard/keyboardpage.cpp",
  'tr("Input methods can only be selected in a Cutefish Wayland session.")',
  'tr("Input methods can only be selected in an Onyx Wayland session.")')

# ---------------------------------------------------------------------------
# Product-visible names in the remaining built applications and shared bits.
# Internal Cutefish names, API names, paths and attribution are not rewritten.
# ---------------------------------------------------------------------------

R("cutefish-toolkit/CMakeLists.txt", '    DESCRIPTION "Cutefish UI toolkit"', '    DESCRIPTION "Onyx UI toolkit"')
R("cutefish-toolkit/src/base/desktop_entry.cpp", '    return {"Cutefish"};', '    return {"Onyx"};')
R("cutefish-framework/clients/audio/backend.cpp", 'PW_KEY_APP_NAME, "Cutefish Audio"', 'PW_KEY_APP_NAME, "Onyx Audio"')
R("cutefish-framework/clients/audio/volume_monitor.cpp", '"Cutefish volume monitor"', '"Onyx volume monitor"')
R("icons/src/index.theme", "Name=Cutefish", "Name=Onyx")
R("icons/src/index.theme", "Comment=Cutefish style icon theme for Linux.", "Comment=Onyx style icon theme for Linux.")
R("calendar/src/main.cpp", 'parser.setApplicationDescription("Cutefish Calendar");',
  'parser.setApplicationDescription("Onyx Calendar");')
R("calendar/src/eventfile.cpp", 'icalproperty_new_prodid("-//Cutefish//Calendar//EN")',
  'icalproperty_new_prodid("-//Onyx//Calendar//EN")')
R("calendar/cutefish-calendar-reminders.desktop", "OnlyShowIn=Cutefish;", "OnlyShowIn=Onyx;")
R("terminal/src/main.cpp", '"Usage: %s [options]\\nCutefish Terminal\\n\\nOptions:\\n"',
  '"Usage: %s [options]\\nOnyx Terminal\\n\\nOptions:\\n"')
R("text-editor/src/main.cpp", '"Usage: %s [options] [+LINE] [FILE...] [-]\\nCutefish Text Editor\\n\\nOptions:\\n"',
  '"Usage: %s [options] [+LINE] [FILE...] [-]\\nOnyx Text Editor\\n\\nOptions:\\n"')
R("calculator/src/main.cpp", '"Usage: %s [options]\\nCutefish Calculator\\n\\nOptions:\\n"',
  '"Usage: %s [options]\\nOnyx Calculator\\n\\nOptions:\\n"')
R("system-monitor/src/main.cpp", '"Usage: %s [options]\\nCutefish System Monitor\\n\\nOptions:\\n"',
  '"Usage: %s [options]\\nOnyx System Monitor\\n\\nOptions:\\n"')
R("video-player/src/main.cpp", 'parser.setApplicationDescription("Cutefish Video Player");',
  'parser.setApplicationDescription("Onyx Video Player");')
R("preview/src/main.cpp", '"Usage: %s [options] [files...]\\nCutefish Preview\\n\\nOptions:\\n"',
  '"Usage: %s [options] [files...]\\nOnyx Preview\\n\\nOptions:\\n"')


# ---------------------------------------------------------------------------
# Verification and transactional application.
# ---------------------------------------------------------------------------

SCAN_SUFFIXES = {
    ".c", ".cc", ".cpp", ".cxx", ".h", ".hh", ".hpp",
    ".cmake", ".xml", ".js", ".qml", ".desktop", ".service",
}
SCAN_NAMES = {"CMakeLists.txt"}
SKIP_DIRECTORIES = {".git", "third_party", "po", "docs", "doc", "tests", "test", "examples"}

BANNED_ACTIVE = [
    (re.compile(r"cutefish-computer-use|cutefish-computer-control|computer_control|"
                r"computer-control-client|org\.cutefish\.ComputerControl1|"
                r"canControlComputer|registerComputerControl|WaylandComputerControl|"
                r"AgentControl|agent-control|m_computerControl"), "computer control"),
    (re.compile(r"CrashManager|crashmanager|coredumpjournal|crashdialog|crash/coredump|"
                r"sd_journal|sd-journal"), "crash journal/dialog"),
    (re.compile(r"ELECTRON_VISUAL_CLIENT|ElectronClientChrome|findExecutable\([\"']electron[\"']\)|"
                r"require\([\"']electron[\"']\)"), "Electron wrapper"),
    (re.compile(r"\btelemetry\b|\banalytics\b|crash[-_ ]?upload|sentry_init|sentry_[a-z]|"
                r"SENTRY_DSN|libsentry|sentry-native|Sentry::", re.IGNORECASE),
     "telemetry/uploader"),
    (re.compile(r"QWebEngine|QtWebEngine|\bWebView\b|\bwebview\b"), "webview"),
]

REQUIRED_LOCAL = {
    COMPOSITOR + "CMakeLists.txt": ("add_executable(cutefish-screenshot", "PkgConfig::WaylandCaptureClient"),
    COMPOSITOR + "src/tools/screenshot.cpp": ("int main(",),
    COMPOSITOR + "src/wayland/protocol_globals.cpp": ("registerCapture()", "ImageCaptureManager", "canCaptureOutputs"),
    COMPOSITOR + "src/shell/screenshot/screen_capture.cpp": ("ScreenCapture::",),
    COMPOSITOR + "src/wayland/client_tracker.cpp": ("ClientTracker::",),
    COMPOSITOR + "src/wayland/server.cpp": ("Server::",),
    COMPOSITOR + "src/shell/menubar/menu_bar_window.cpp": ("showNetwork", "MenuBarIndicators::Network"),
    "settings/src/pages/network/common/networklist.cpp": ("NetworkList::",),
    "settings/src/pages/softwareupdate/softwareupdate.cpp": ("SoftwareUpdate::",),
    CORE + "cutefish-services/softwareupdate/softwareupdate.cpp": (
        'm_object->addMethod("check"', "m_updates->check(true)", 'm_object->addMethod("update"'),
    CORE + "session/processmanager.cpp": ("setOutputForwarded(true)", "process->start(program, arguments)"),
}


def load_pristine_hashes() -> dict[str, str]:
    if not PRISTINE_MANIFEST.is_file():
        raise PatchError(f"missing pristine hash manifest: {PRISTINE_MANIFEST}")
    hashes = {}
    for line in PRISTINE_MANIFEST.read_text(encoding="utf-8").splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        try:
            digest, path = line.split(None, 1)
        except ValueError as error:
            raise PatchError(f"invalid pristine manifest line: {line!r}") from error
        path = path.strip()
        if not re.fullmatch(r"[0-9a-f]{64}", digest) or path in hashes:
            raise PatchError(f"invalid or duplicate pristine manifest entry: {line!r}")
        hashes[path] = digest
    return hashes


def verify_repositories(root: Path) -> None:
    for child in sorted(root.iterdir(), key=lambda path: path.name):
        if child.is_dir() and child.name.lower() in FORBIDDEN_REPOSITORIES:
            raise PatchError(f"forbidden repository/component directory is present: {child}")
    for repo in EXPECTED_REVISIONS:
        directory = root / repo
        if not directory.is_dir():
            raise PatchError(f"missing pinned source checkout: {directory}")


def repository_for(path: str) -> str:
    return path.split("/", 1)[0]


def expected_git_path(path: str) -> str:
    return path.split("/", 1)[1]


def verify_expected_files(root: Path) -> None:
    hashes = load_pristine_hashes()
    touched = set(PATCHES) | DELETIONS
    missing = sorted(touched - hashes.keys())
    extra = sorted(hashes.keys() - touched)
    if missing or extra:
        raise PatchError(f"pristine manifest does not match patch ownership; missing={missing}, extra={extra}")
    for path in sorted(touched):
        repo = repository_for(path)
        if repo not in EXPECTED_REVISIONS:
            raise PatchError(f"internal error: no pinned revision for {path}")
        if not (root / repo).is_dir():
            raise PatchError(f"missing source repository for {path}: {repo}")


def verify_pristine(root: Path) -> None:
    hashes = load_pristine_hashes()
    for path in sorted(set(PATCHES) | DELETIONS):
        target = root / path
        if not target.is_file():
            raise PatchError(f"pristine source file is missing: {path}")
        actual = sha256(target.read_bytes().replace(b"\r\n", b"\n"))
        if actual != hashes[path]:
            raise PatchError(
                f"files owned by {PATCH_ID} are not pristine; restore the pinned file "
                f"before applying (the checkout is never reset automatically): {path}"
            )


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def manifest_bytes(revisions: dict[str, str], files: dict[str, str], deleted: list[str]) -> bytes:
    document = {
        "format": 1,
        "patch": PATCH_ID,
        "revisions": revisions,
        "files": files,
        "deleted": deleted,
    }
    return (json.dumps(document, indent=2, sort_keys=True) + "\n").encode("utf-8")


def load_manifest(path: Path) -> tuple[dict[str, str], list[str]]:
    try:
        document = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        raise PatchError(f"cannot read {path}: {error}") from error
    if document.get("format") != 1 or document.get("patch") != PATCH_ID:
        raise PatchError(f"unsupported or missing patch identity in {path}")
    if document.get("revisions") != EXPECTED_REVISIONS:
        raise PatchError(f"manifest revisions do not match the pinned revisions: {path}")
    files = document.get("files")
    deleted = document.get("deleted")
    if not isinstance(files, dict) or not isinstance(deleted, list):
        raise PatchError(f"malformed manifest: {path}")
    if set(files) != set(PATCHES) or set(deleted) != DELETIONS or len(deleted) != len(DELETIONS):
        raise PatchError(f"manifest file set does not match {PATCH_ID}: {path}")
    return files, deleted


def verify_manifest(root: Path, manifest: Path) -> None:
    files, _ = load_manifest(manifest)
    for path, expected_hash in sorted(files.items()):
        target = root / path
        if not target.is_file():
            raise PatchError(f"manifest hash mismatch: patched file is missing: {path}")
        actual_hash = sha256(target.read_bytes())
        if actual_hash != expected_hash:
            raise PatchError(f"manifest hash mismatch for {path}: {actual_hash} != {expected_hash}")
    for path in sorted(DELETIONS):
        if (root / path).exists():
            raise PatchError(f"manifest mismatch: deleted file exists again: {path}")
    # Hashes above are authoritative for patched files.  Do not reject unrelated
    # tracked changes that were already present when the patch was applied.


def projected_files(root: Path) -> tuple[dict[str, bytes], list[str]]:
    projected: dict[str, bytes] = {}
    for path, operations in PATCHES.items():
        original = (root / path).read_bytes()
        try:
            text = original.decode("utf-8")
        except UnicodeDecodeError as error:
            raise PatchError(f"expected UTF-8 source file: {path}") from error
        if "\r" in text:
            without_crlf = text.replace("\r\n", "")
            if "\r" in without_crlf or "\n" in without_crlf:
                raise PatchError(f"unexpected mixed or classic-Mac line endings: {path}")
            newline = "\r\n"
            text = text.replace("\r\n", "\n")
        else:
            newline = "\n"
        patched = apply_operations(text, operations, path).replace("\n", newline).encode("utf-8")
        if patched == original:
            raise PatchError(f"patch operation made no change: {path}")
        projected[path] = patched
    return projected, sorted(DELETIONS)


def read_projected(root: Path, path: str, projected: dict[str, bytes]) -> bytes:
    if path in projected:
        return projected[path]
    target = root / path
    if not target.is_file():
        raise PatchError(f"required local source is missing: {path}")
    return target.read_bytes()


def verify_projected(root: Path, projected: dict[str, bytes]) -> None:
    for path, tokens in REQUIRED_LOCAL.items():
        text = read_projected(root, path, projected).decode("utf-8")
        for token in tokens:
            if token not in text:
                raise PatchError(f"local functionality guard failed: {path} no longer contains {token!r}")

    session_cmake = read_projected(root, CORE + "session/CMakeLists.txt", projected).decode("utf-8")
    if re.search(r"libsystemd|PkgConfig::Systemd|journalstream|/usr/lib/systemd", session_cmake):
        raise PatchError("cutefish-core/session still has a systemd or journal-stream build dependency")
    update_cpp = read_projected(root, CORE + "cutefish-services/softwareupdate/softwareupdate.cpp", projected).decode("utf-8")
    update_h = read_projected(root, CORE + "cutefish-services/softwareupdate/softwareupdate.h", projected).decode("utf-8")
    if re.search(r"m_timer|checkIfDue|checkInBackground|kCheckInterval|kFirstCheckDelay|LastCheck|"
                 r"m_backgroundCheck", update_cpp + update_h):
        raise PatchError("automatic SoftwareUpdate/PackageKit timer code is still active")

    for repo in EXPECTED_REVISIONS:
        if repo == "icons":
            continue
        base = root / repo
        for directory, dirs, files in os.walk(base):
            dirs[:] = sorted(name for name in dirs if name not in SKIP_DIRECTORIES)
            for name in sorted(files):
                path = Path(directory) / name
                if name not in SCAN_NAMES and path.suffix.lower() not in SCAN_SUFFIXES:
                    continue
                relative = path.relative_to(root).as_posix()
                if relative in DELETIONS:
                    continue
                try:
                    text = read_projected(root, relative, projected).decode("utf-8")
                except UnicodeDecodeError:
                    continue
                for pattern, description in BANNED_ACTIVE:
                    match = pattern.search(text)
                    if match:
                        raise PatchError(f"banned active {description} in {relative}: {match.group(0)!r}")
                if repo == "cutefish-core" and relative.startswith(CORE + "session/"):
                    if re.search(r"systemd/sd-|sd_journal|startWithOwnJournalStream|useOwnJournalStream", text):
                        raise PatchError(f"systemd journal API remains in session source: {relative}")


def apply(root: Path, projected: dict[str, bytes], deleted: list[str], manifest: Path,
          check_only: bool) -> None:
    if check_only:
        print(f"Onyx privacy patch validated ({len(projected)} files, {len(deleted)} deletions); no writes made.")
        return
    for path, data in sorted(projected.items()):
        target = root / path
        target.write_bytes(data)
    for path in deleted:
        (root / path).unlink()
    files = {path: sha256(data) for path, data in sorted(projected.items())}
    manifest.write_bytes(manifest_bytes(EXPECTED_REVISIONS, files, deleted))
    print(f"Onyx privacy patch applied: {len(projected)} files updated, {len(deleted)} files removed.")


def patch(root: Path, check_only: bool = False) -> None:
    root = root.resolve()
    if not root.is_dir():
        raise PatchError(f"source root does not exist: {root}")
    verify_repositories(root)
    verify_expected_files(root)
    manifest = root / MANIFEST_NAME
    if manifest.exists():
        files, _ = load_manifest(manifest)
        verify_manifest(root, manifest)
        projected = {path: (root / path).read_bytes() for path in files}
        verify_projected(root, projected)
        print(f"Onyx privacy patch already applied and verified ({len(projected)} files, {len(DELETIONS)} deletions).")
        return
    verify_pristine(root)
    projected, deleted = projected_files(root)
    verify_projected(root, projected)
    apply(root, projected, deleted, manifest, check_only)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source_root", nargs="?", type=Path,
                        default=Path(__file__).resolve().parents[1] / "build/upstream-source/cutefish")
    parser.add_argument("--check", action="store_true", help="validate the patch without writing files")
    args = parser.parse_args(argv)
    try:
        patch(args.source_root, args.check)
    except (PatchError, OSError) as error:
        print(f"onyx privacy patch: error: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

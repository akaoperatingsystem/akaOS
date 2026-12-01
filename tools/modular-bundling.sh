#!/usr/bin/env bash
# akaOS Modular Software Bundling Architecture - Strict Per-Environment Isolation

get_initramfs_args() {
    local args=()
    local dt="${target_desktop:-${menu_desktop:-none}}"
    local sw="${menu_software:-all}"

    # 1. No Desktop Profile (--desktop none): Exclude all desktop shell and GUI binaries
    if [[ "$dt" == "none" ]]; then
        args+=(
            --exclude-prefix "/bin/lumen"
            --exclude-prefix "/bin/terminal"
            --exclude-prefix "/bin/notepad"
            --exclude-prefix "/bin/taskmgr"
            --exclude-prefix "/bin/webviewer"
            --exclude-prefix "/bin/palette"
            --exclude-prefix "/bin/status_cgi"
            --exclude-prefix "/usr/local/share/themes"
            --exclude-prefix "/usr/local/lib/libQt6"
            --exclude-prefix "/usr/local/lib/libgtk"
            --exclude-prefix "/usr/local/lib/libgdk"
            --exclude-prefix "/lib/libgtk"
            --exclude-prefix "/lib/libgdk"
            --exclude-prefix "/lib/.upstream-gtk3"
            --exclude-prefix "/bin/wayland"
            --exclude-prefix "/bin/wayland-compositor"
            --exclude-prefix "/bin/wayland-bridge"
            --exclude-prefix "/bin/wayland-upstream-test"
            --exclude-prefix "/bin/display-protocols"
            --exclude-prefix "/bin/qtwayland-smoke"
            --exclude-prefix "/bin/qtquick-wayland-smoke"
            --exclude-prefix "/usr/local/plugins"
            --exclude-prefix "/usr/lib/qt6"
            --exclude-prefix "/lib/libQt6"
            --exclude-prefix "/usr/lib/libQt6"
            --exclude-prefix "/usr/local/lib/libQt6"
            --exclude-prefix "/usr/share/icons/Cutefish"
            --exclude-prefix "/usr/share/backgrounds/cutefishos"
            --exclude-prefix "/lib/libwayland"
            --exclude-prefix "/usr/lib/libwayland"
            --exclude-prefix "/usr/local/lib/libwayland"
            --exclude-prefix "/usr/bin/cutefish"
            --exclude-prefix "/usr/bin/onyx"
            --exclude-prefix "/usr/lib/libcutefish"
            --exclude-prefix "/lib/libskia"
            --exclude-prefix "/usr/lib/libskia"
            --exclude-prefix "/usr/share/cutefish"
            --exclude-prefix "/usr/share/onyx"
            --exclude-prefix "/usr/share/icons/onyx"
            --exclude-prefix "/usr/share/backgrounds/onyx"
        )
    fi

    # 2. If not the helloDesktop desktop, exclude the desktop programs
    if [[ "$dt" != "hellodesktop" ]]; then
        args+=(
            --exclude-prefix "/bin/lumen"
            --exclude-prefix "/bin/terminal"
            --exclude-prefix "/bin/xserver"
            --exclude-prefix "/bin/hellodesktop-session"
        )
    fi

    if [[ "$dt" == "onyx" ]]; then
        args+=(
            --exclude-prefix "/bin/lumen"
            --exclude-prefix "/bin/xserver"
            --exclude-prefix "/bin/hellodesktop-session"
            --exclude-prefix "/bin/webviewer"
            --exclude-prefix "/bin/status_cgi"
            --exclude-prefix "/var/www/cgi-bin/status"
        )
    fi

    echo "${args[@]}"
}

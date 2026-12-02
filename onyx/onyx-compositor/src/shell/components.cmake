find_package(OnyxClients REQUIRED COMPONENTS appearance)
add_library(onyx-shell-wallpaper STATIC
    src/shell/wallpaper/bar_backdrop.cpp
    src/shell/wallpaper/bar_backdrop.h
    src/shell/wallpaper/wallpaper.cpp
    src/shell/wallpaper/wallpaper.h
    src/shell/wallpaper/wallpaper_cache.cpp
    src/shell/wallpaper/wallpaper_cache.h
)
target_link_libraries(onyx-shell-wallpaper PUBLIC onyx-shell Onyx::AppearanceClient)
target_link_libraries(onyx-compositor PRIVATE onyx-shell-wallpaper)

add_library(onyx-shell-osd STATIC
    src/shell/osd/level_track.cpp
    src/shell/osd/level_track.h
    src/shell/osd/osd.cpp
    src/shell/osd/osd.h
    src/shell/osd/osd_levels.cpp
)
target_link_libraries(onyx-shell-osd PUBLIC onyx-shell onyx-shell-menubar
    Onyx::AudioClient)
target_link_libraries(onyx-compositor PRIVATE onyx-shell-osd)

add_library(onyx-shell-dock-view STATIC
    src/shell/dock/dock_icon.cpp
    src/shell/dock/dock_icon.h
    src/shell/dock/dock_magnification.cpp
    src/shell/dock/dock_magnification.h
    src/shell/dock/dock_metrics.h
    src/shell/dock/dock_presentation.cpp
    src/shell/dock/dock_presentation.h
    src/shell/dock/dock_tooltip.cpp
    src/shell/dock/dock_tooltip.h
    src/shell/dock/dock_window.cpp
    src/shell/dock/dock_window.h
)
target_link_libraries(onyx-shell-dock-view PUBLIC onyx-shell onyx-shell-dock)
target_link_libraries(onyx-compositor PRIVATE onyx-shell-dock-view)

add_library(onyx-shell-clipboard-view STATIC
    src/shell/clipboard/clipboard_picker.cpp
    src/shell/clipboard/clipboard_picker.h
    src/shell/clipboard/clipboard_picker_view.cpp
    src/shell/clipboard/clipboard_picker_view.h
)
target_link_libraries(onyx-shell-clipboard-view PUBLIC onyx-shell onyx-shell-clipboard)
target_link_libraries(onyx-compositor PRIVATE onyx-shell-clipboard-view)

add_library(onyx-shell-notresponding STATIC
    src/shell/notresponding/not_responding_sheets.cpp
    src/shell/notresponding/not_responding_sheets.h
)
target_link_libraries(onyx-shell-notresponding PUBLIC onyx-shell)
target_link_libraries(onyx-compositor PRIVATE onyx-shell-notresponding)
add_library(onyx-shell-screenshot STATIC
    src/shell/screenshot/capture_clipboard.cpp
    src/shell/screenshot/capture_clipboard.h
    src/shell/screenshot/capture_notifier.cpp
    src/shell/screenshot/capture_notifier.h
    src/shell/screenshot/capture_overlay.cpp
    src/shell/screenshot/capture_overlay.h
    src/shell/screenshot/capture_settings.cpp
    src/shell/screenshot/capture_settings.h
    src/shell/screenshot/capture_toolbar.cpp
    src/shell/screenshot/capture_toolbar.h
    src/shell/screenshot/screen_capture.cpp
    src/shell/screenshot/screen_capture.h
    src/shell/screenshot/screen_grabber.cpp
    src/shell/screenshot/screen_grabber.h
    src/shell/screenshot/screen_recording.cpp
    src/shell/screenshot/screen_recording.h
)
target_link_libraries(onyx-shell-screenshot PUBLIC onyx-shell onyx-shell-common
    onyx-wayland onyx-wayland-private-shell Onyx::AudioClient)
target_link_libraries(onyx-compositor PRIVATE onyx-shell-screenshot)
find_package(OnyxClients REQUIRED COMPONENTS networkmanager bluez)
add_library(onyx-shell-secrets STATIC
    src/shell/secrets/bluetooth_pairing_dialog.cpp
    src/shell/secrets/bluetooth_pairing_dialog.h
    src/shell/secrets/network_dialogs.cpp
    src/shell/secrets/network_dialogs.h
    src/shell/secrets/network_secret_agent.cpp
    src/shell/secrets/network_secret_agent.h
    src/shell/secrets/secret_dialog.cpp
    src/shell/secrets/secret_dialog.h
    src/shell/secrets/secret_prompts.cpp
    src/shell/secrets/secret_prompts.h
    src/shell/secrets/secret_store.cpp
    src/shell/secrets/secret_store.h
    src/shell/secrets/vpn_secret_fields.cpp
    src/shell/secrets/vpn_secret_fields.h
)
target_link_libraries(onyx-shell-secrets PUBLIC onyx-shell
    Onyx::NetworkManagerClient Onyx::BluezClient)
target_link_libraries(onyx-compositor PRIVATE onyx-shell-secrets)
add_library(onyx-shell-notification-view STATIC
    src/shell/notification/notification_card.cpp
    src/shell/notification/notification_card.h
    src/shell/notification/notification_centre.cpp
    src/shell/notification/notification_centre.h
    src/shell/notification/notification_controls.cpp
    src/shell/notification/notification_controls.h
    src/shell/notification/notification_motion.cpp
    src/shell/notification/notification_motion.h
    src/shell/notification/notification_popups.cpp
    src/shell/notification/notification_popups.h
    src/shell/notification/notification_ui.cpp
    src/shell/notification/notification_ui.h
)
target_link_libraries(onyx-shell-notification-view PUBLIC onyx-shell onyx-shell-notification)
target_link_libraries(onyx-compositor PRIVATE onyx-shell-notification-view)
add_library(onyx-shell-launchpad-view STATIC
    src/shell/launchpad/launchpad_cell.cpp
    src/shell/launchpad/launchpad_cell.h
    src/shell/launchpad/launchpad_folder_view.cpp
    src/shell/launchpad/launchpad_folder_view.h
    src/shell/launchpad/launchpad_metrics.cpp
    src/shell/launchpad/launchpad_metrics.h
    src/shell/launchpad/launchpad_page_indicator.cpp
    src/shell/launchpad/launchpad_page_indicator.h
    src/shell/launchpad/launchpad_search_field.cpp
    src/shell/launchpad/launchpad_search_field.h
    src/shell/launchpad/launchpad_tween.h
    src/shell/launchpad/launchpad_view.cpp
    src/shell/launchpad/launchpad_view.h
    src/shell/launchpad/launchpad_wallpaper.cpp
    src/shell/launchpad/launchpad_wallpaper.h
    src/shell/launchpad/launchpad_window.cpp
    src/shell/launchpad/launchpad_window.h
)
target_link_libraries(onyx-shell-launchpad-view PUBLIC onyx-shell onyx-shell-launchpad
    onyx-shell-wallpaper)
target_link_libraries(onyx-compositor PRIVATE onyx-shell-launchpad-view)
find_package(OnyxClients REQUIRED COMPONENTS networkmanager bluez audio)
add_library(onyx-shell-controlcenter STATIC
    src/shell/controlcenter/control_center.cpp
    src/shell/controlcenter/control_center.h
    src/shell/controlcenter/control_center_services.h
    src/shell/controlcenter/control_center_view.cpp
    src/shell/controlcenter/control_center_view.h
    src/shell/controlcenter/level_slider.cpp
    src/shell/controlcenter/level_slider.h
    src/shell/controlcenter/panel_style.cpp
    src/shell/controlcenter/panel_style.h
    src/shell/controlcenter/power_dialog.cpp
    src/shell/controlcenter/power_dialog.h
    src/shell/controlcenter/session_services.cpp
    src/shell/controlcenter/session_services.h
    src/shell/controlcenter/status_panel.cpp
    src/shell/controlcenter/status_panel.h
    src/shell/controlcenter/tiles.cpp
    src/shell/controlcenter/tiles.h
    src/shell/menubar/menu_bar_panels.h
)
target_link_libraries(onyx-shell-controlcenter PUBLIC onyx-shell onyx-shell-osd
    onyx-shell-menubar onyx-shell-notification Onyx::NetworkManagerClient
    Onyx::BluezClient Onyx::AudioClient)
target_link_libraries(onyx-compositor PRIVATE onyx-shell-controlcenter)
add_library(onyx-shell-bar-items STATIC
    src/shell/menubar/bar_item.cpp
    src/shell/menubar/bar_item.h
    src/shell/menubar/menu_bar_panels.h
    src/shell/menubar/status_icon.cpp
    src/shell/menubar/status_icon.h
)
target_link_libraries(onyx-shell-bar-items PUBLIC onyx-shell onyx-shell-menubar)
find_package(OnyxClients REQUIRED COMPONENTS appearance)
add_library(onyx-shell-menubar-view STATIC
    src/shell/menubar/menu_popup.cpp
    src/shell/menubar/menu_popup.h
    src/shell/menubar/device_usage.cpp
    src/shell/menubar/device_usage.h
    src/shell/menubar/menu_bar_backdrop.cpp
    src/shell/menubar/menu_bar_backdrop.h
    src/shell/menubar/menu_bar_app_menus.h
    src/shell/menubar/menu_bar_panels.h
    src/shell/menubar/menu_bar_window.cpp
    src/shell/menubar/menu_bar_window.h
    src/shell/menubar/status_items_view.cpp
    src/shell/menubar/status_items_view.h
    src/shell/menubar/system_tray_view.cpp
    src/shell/menubar/system_tray_view.h
)
target_link_libraries(onyx-shell-menubar-view PUBLIC onyx-shell onyx-shell-bar-items
    onyx-shell-menubar onyx-shell-wallpaper Onyx::AudioClient)
target_link_libraries(onyx-compositor PRIVATE onyx-shell-menubar-view)
include(src/shell/menubar/app_menus.cmake)

find_package(GTest)
if(NOT GTest_FOUND)
    message(FATAL_ERROR "BUILD_TESTING=ON needs GoogleTest (Debian: libgtest-dev)")
endif()
pkg_check_modules(WaylandClient REQUIRED IMPORTED_TARGET wayland-client)

add_library(onyx-test-loop STATIC loop_test_util.cpp)
target_link_libraries(onyx-test-loop PUBLIC onyx-core)

# onyx_add_test(name libraries...)
function(onyx_add_test name)
    add_executable(${name} ${name}.cpp gtest_toolkit_main.cpp)
    target_include_directories(${name} PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
    target_link_libraries(${name} PRIVATE GTest::gtest onyx-core onyx-test-loop
        ${ARGN})
    add_test(NAME ${name} COMMAND ${name})
endfunction()

onyx_add_test(main_loop_test onyx-toolkit-host)
onyx_add_test(core_test)
target_sources(core_test PRIVATE ${PROJECT_SOURCE_DIR}/src/core/compositor_options.cpp)
target_compile_definitions(core_test PRIVATE
    ONYX_PORTAL_BACKEND="${CMAKE_INSTALL_FULL_LIBEXECDIR}/xdg-desktop-portal-onyx"
    ONYX_SCREEN_RECORDER="${CMAKE_INSTALL_FULL_LIBEXECDIR}/onyx-screenrecorder"
    ONYX_BINDIR="${CMAKE_INSTALL_FULL_BINDIR}")

onyx_add_test(image_capture_test onyx-compositor-core onyx-session PkgConfig::WaylandClient)
onyx_add_test(serial_tracker_test onyx-wayland)
onyx_add_test(client_tracker_test onyx-wayland)
onyx_add_test(wayland_server_test onyx-wayland PkgConfig::WaylandClient)
onyx_add_test(scene_test onyx-scene)
onyx_add_test(shm_pool_test onyx-compositor-core)
onyx_add_test(buffer_test onyx-compositor-core)
onyx_add_test(surface_test onyx-compositor-core)
onyx_add_test(wayland_protocol_test onyx-compositor-core onyx-wayland-dmabuf
    PkgConfig::WaylandClient)
onyx_add_test(xkb_tracker_test onyx-input)
onyx_add_test(key_translator_test onyx-input)
onyx_add_test(input_test onyx-input)
onyx_add_test(touch_test onyx-input)
foreach(test pointer_acceleration_test touchpad_click_test)
    add_executable(${test} ${test}.cpp)
    target_link_libraries(${test} PRIVATE onyx-mouse-settings GTest::gtest_main)
    add_test(NAME ${test} COMMAND ${test})
endforeach()
add_executable(mouse_settings_test mouse_settings_test.cpp)
target_include_directories(mouse_settings_test PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(mouse_settings_test PRIVATE onyx-mouse-settings GTest::gtest_main)
add_test(NAME mouse_settings_test COMMAND mouse_settings_test)
add_executable(touchpad_settings_test touchpad_settings_test.cpp)
target_include_directories(touchpad_settings_test PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(touchpad_settings_test PRIVATE onyx-mouse-settings GTest::gtest_main)
add_test(NAME touchpad_settings_test COMMAND touchpad_settings_test)
add_executable(touchscreen_settings_test touchscreen_settings_test.cpp)
target_include_directories(touchscreen_settings_test PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(touchscreen_settings_test PRIVATE onyx-mouse-settings GTest::gtest_main)
add_test(NAME touchscreen_settings_test COMMAND touchscreen_settings_test)
add_executable(keyboard_settings_test keyboard_settings_test.cpp)
target_include_directories(keyboard_settings_test PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(keyboard_settings_test PRIVATE onyx-keyboard-settings GTest::gtest_main)
add_test(NAME keyboard_settings_test COMMAND keyboard_settings_test)
onyx_add_test(drm_selection_test onyx-backend)
onyx_add_test(drm_properties_test onyx-backend)
onyx_add_test(drm_configuration_planner_test onyx-fake-drm)
onyx_add_test(drm_multi_device_planner_test onyx-backend)
onyx_add_test(drm_hotplug_monitor_test onyx-backend)
onyx_add_test(gpu_boost_policy_test onyx-backend)
onyx_add_test(libseat_session_test onyx-backend)

add_executable(onyx-shm-demo manual/shm_client.cpp)
target_link_libraries(onyx-shm-demo PRIVATE PkgConfig::WaylandClient)

onyx_add_test(sub_surface_test onyx-compositor-core)
onyx_add_test(wm_test onyx-wm)
onyx_add_test(subsurface_output_protocol_test onyx-compositor-core PkgConfig::WaylandClient)
onyx_add_test(seat_protocol_test onyx-wayland-input onyx-wm
    PkgConfig::WaylandClient PkgConfig::Xkbcommon)
onyx_add_test(xdg_positioner_test onyx-wayland-shell)
onyx_add_test(shell_surface_test onyx-decoration)
onyx_add_test(decoration_test onyx-decoration)
onyx_add_test(text_test onyx-decoration PkgConfig::TitleText)
onyx_add_test(xdg_shell_protocol_test onyx-wayland-shell onyx-wayland-input
    onyx-wayland-private-shell PkgConfig::WaylandClient)
onyx_add_test(status_item_protocol_test onyx-wayland-shell onyx-wayland-input
    PkgConfig::WaylandClient)
onyx_add_test(main_menu_protocol_test onyx-wayland-shell onyx-wayland-input
    PkgConfig::WaylandClient)
onyx_add_test(gtk_shell_protocol_test onyx-wayland-shell PkgConfig::WaylandClient)
onyx_add_test(protocol_binding_test onyx-wayland-globals PkgConfig::WaylandClient)
set_tests_properties(protocol_binding_test PROPERTIES TIMEOUT 60)
# ONYX_LIBFUZZER needs clang.
option(ONYX_LIBFUZZER "Build protocol_fuzzer for libFuzzer" OFF)
add_executable(protocol_fuzzer protocol_fuzzer.cpp)
target_include_directories(protocol_fuzzer PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(protocol_fuzzer PRIVATE onyx-wayland-globals PkgConfig::WaylandClient)
if(ONYX_LIBFUZZER)
    target_compile_definitions(protocol_fuzzer PRIVATE ONYX_LIBFUZZER)
    target_compile_options(protocol_fuzzer PRIVATE -fsanitize=fuzzer,address)
    target_link_options(protocol_fuzzer PRIVATE -fsanitize=fuzzer,address)
else()
    add_test(NAME protocol_fuzzer COMMAND protocol_fuzzer)
    set_tests_properties(protocol_fuzzer PROPERTIES TIMEOUT 300)
endif()
onyx_add_test(xdg_foreign_protocol_test onyx-wayland-shell onyx-wayland-input
    PkgConfig::WaylandClient)
onyx_add_test(xdg_toplevel_drag_protocol_test onyx-wayland-shell onyx-wayland-input
    PkgConfig::WaylandClient)
onyx_add_test(foreign_toplevel_list_test onyx-wayland-private-shell onyx-input
    onyx-compositor-core PkgConfig::WaylandClient)
onyx_add_test(private_shell_protocol_test onyx-wayland-private-shell
    onyx-wayland-shell onyx-wayland-input PkgConfig::WaylandClient)
onyx_add_test(work_area_test onyx-wm)
onyx_add_test(dock_layout_test onyx-wm)
onyx_add_test(session_lock_test onyx-session onyx-wm onyx-scene onyx-decoration)
onyx_add_test(accelerator_test onyx-accelerators onyx-session onyx-wm
    onyx-scene)
onyx_add_test(xdg_decoration_protocol_test onyx-wayland-shell onyx-wayland-input
    onyx-decoration PkgConfig::WaylandClient)
add_executable(onyx-subsurface-demo manual/subsurface_client.cpp)
target_link_libraries(onyx-subsurface-demo PRIVATE PkgConfig::WaylandClient)

add_executable(onyx-xdg-demo manual/xdg_client.cpp)
target_link_libraries(onyx-xdg-demo PRIVATE PkgConfig::WaylandClient onyx-protocols)

add_executable(onyx-decoration-demo manual/decoration_client.cpp)
target_link_libraries(onyx-decoration-demo
    PRIVATE PkgConfig::WaylandClient onyx-protocols)

add_executable(onyx-shell-session-launcher manual/shell_session_launcher.cpp)

add_executable(onyx-input-demo manual/input_client.cpp)
target_link_libraries(onyx-input-demo PRIVATE PkgConfig::WaylandClient PkgConfig::Xkbcommon)
target_compile_definitions(subsurface_output_protocol_test PRIVATE
    SUBSURFACE_DEMO_PATH="$<TARGET_FILE:onyx-subsurface-demo>")
add_dependencies(subsurface_output_protocol_test onyx-subsurface-demo)

onyx_add_test(output_scheduler_test onyx-output-scheduler onyx-compositor-core onyx-decoration)

onyx_add_test(clipboard_protocol_test onyx-wayland-input PkgConfig::WaylandClient)
set_tests_properties(clipboard_protocol_test PROPERTIES TIMEOUT 30)

onyx_add_test(selection_test onyx-input)

onyx_add_test(dmabuf_test onyx-wayland-dmabuf onyx-compositor-core
    PkgConfig::WaylandClient PkgConfig::Libdrm)

onyx_add_test(shadow_test onyx-decoration)
onyx_add_test(shadow_controller_test onyx-decoration)
onyx_add_test(shadow_pixel_test onyx-decoration onyx-render)
set_tests_properties(shadow_pixel_test PROPERTIES ENVIRONMENT "LIBGL_ALWAYS_SOFTWARE=1;EGL_PLATFORM=surfaceless")

onyx_add_test(motion_test onyx-scene)
onyx_add_test(window_animation_test onyx-scene)
onyx_add_test(screen_transition_node_test onyx-scene)
onyx_add_test(desk_switch_node_test onyx-scene)
onyx_add_test(desks_test onyx-wm)
onyx_add_test(overview_layout_test onyx-wm)
onyx_add_test(overview_node_test onyx-scene)
onyx_add_test(overview_test onyx-wm)
onyx_add_test(show_desktop_test onyx-wm)
onyx_add_test(hot_corner_test onyx-accelerators)
onyx_add_test(menu_shortcut_test onyx-accelerators)

onyx_add_test(cursor_test onyx-cursor)
onyx_add_test(output_cursor_router_test onyx-cursor)

onyx_add_test(overlay_candidate_test onyx-scene)
onyx_add_test(plane_assignment_test onyx-backend PkgConfig::Libdrm)
onyx_add_test(sync_fence_test onyx-sync onyx-compositor-core)
onyx_add_test(commit_readiness_test onyx-sync onyx-compositor-core)

add_library(onyx-fake-drm STATIC fake_drm_device.cpp fake_drm_device.h)
target_include_directories(onyx-fake-drm PUBLIC ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(onyx-fake-drm PUBLIC onyx-backend PkgConfig::Libdrm)

onyx_add_test(scanout_test onyx-fake-drm onyx-compositor-core)
onyx_add_test(hardware_cursor_test onyx-fake-drm onyx-cursor onyx-session)

onyx_add_test(window_hints_protocol_test onyx-wayland-shell PkgConfig::WaylandClient)
onyx_add_test(surface_blur_protocol_test onyx-wayland-shell PkgConfig::WaylandClient)

onyx_add_test(dnd_protocol_test onyx-cursor onyx-wayland-input
    onyx-wayland-private-shell PkgConfig::WaylandClient)

onyx_add_test(data_control_protocol_test onyx-wayland-input onyx-wayland-private-shell
    onyx-wayland-shell PkgConfig::WaylandClient)

onyx_add_test(dnd_toolkit_test onyx-wayland-input onyx-wayland-shell PkgConfig::WaylandClient)
target_compile_definitions(dnd_toolkit_test PRIVATE GTK_DND_CLIENT="${CMAKE_CURRENT_SOURCE_DIR}/dnd/gtk_client.py")
set_tests_properties(dnd_toolkit_test PROPERTIES TIMEOUT 70)

set_tests_properties(private_shell_protocol_test PROPERTIES TIMEOUT 60)

onyx_add_test(viewporter_test onyx-compositor-core)
onyx_add_test(viewporter_protocol_test onyx-compositor-core PkgConfig::WaylandClient)
set_tests_properties(viewporter_protocol_test PROPERTIES TIMEOUT 30)
onyx_add_test(viewporter_pixel_test onyx-compositor-core onyx-input onyx-render
    PkgConfig::Gbm PkgConfig::Libdrm)
set_tests_properties(viewporter_pixel_test PROPERTIES ENVIRONMENT "LIBGL_ALWAYS_SOFTWARE=1;EGL_PLATFORM=surfaceless")

onyx_add_test(fractional_scale_protocol_test onyx-compositor-core PkgConfig::WaylandClient)
set_tests_properties(fractional_scale_protocol_test PROPERTIES TIMEOUT 30)

onyx_add_test(fractional_scale_pixel_test onyx-compositor-core onyx-render)
set_tests_properties(fractional_scale_pixel_test PROPERTIES ENVIRONMENT "LIBGL_ALWAYS_SOFTWARE=1;EGL_PLATFORM=surfaceless")

onyx_add_test(output_scale_test onyx-input)
onyx_add_test(display_types_test onyx-display)
onyx_add_test(edid_test onyx-display)
onyx_add_test(display_preferences_test onyx-display)
onyx_add_test(recommended_scale_test onyx-display)
onyx_add_test(display_transform_test onyx-display)
onyx_add_test(mirror_transform_test onyx-display)
onyx_add_test(display_layout_test onyx-display)
onyx_add_test(chromeos_display_layout_test onyx-display)
onyx_add_test(display_configuration_validator_test onyx-display)
onyx_add_test(display_manager_test onyx-display)
onyx_add_test(native_display_delegate_test onyx-display)
target_sources(native_display_delegate_test PRIVATE
    fake_native_display_delegate.cpp fake_native_display_delegate.h)
onyx_add_test(display_configuration_controller_test onyx-display)
target_sources(display_configuration_controller_test PRIVATE
    fake_native_display_delegate.cpp fake_native_display_delegate.h)
onyx_add_test(night_light_test onyx-display)
onyx_add_test(display_config_service_test onyx-display-ipc)
target_sources(display_config_service_test PRIVATE
    fake_native_display_delegate.cpp fake_native_display_delegate.h)

onyx_add_test(presentation_test onyx-compositor-core)
onyx_add_test(presentation_protocol_test onyx-compositor-core PkgConfig::WaylandClient)
add_executable(onyx-presentation-client manual/presentation_client.cpp)
target_link_libraries(onyx-presentation-client PRIVATE onyx-protocols PkgConfig::WaylandClient)

onyx_add_test(drm_output_test onyx-backend onyx-compositor-core PkgConfig::WaylandClient)
target_sources(drm_output_test PRIVATE fake_drm_device.cpp)
set_tests_properties(drm_output_test PROPERTIES TIMEOUT 60 ENVIRONMENT "LIBGL_ALWAYS_SOFTWARE=1;EGL_PLATFORM=surfaceless")

onyx_add_test(window_visual_test onyx-decoration)
onyx_add_test(window_visual_pixel_test onyx-decoration onyx-render)
set_tests_properties(window_visual_pixel_test PROPERTIES ENVIRONMENT "LIBGL_ALWAYS_SOFTWARE=1;EGL_PLATFORM=surfaceless")
add_executable(toolkit-resize-client visuals/toolkit_client.cpp)
target_link_libraries(toolkit-resize-client PRIVATE Onyx::Toolkit)
# The GTK clients activate portal and gvfs services on the session bus.
onyx_add_test(window_visual_toolkit_test onyx-wayland-input onyx-wayland-shell
    onyx-decoration onyx-render PkgConfig::WaylandClient)
target_compile_definitions(window_visual_toolkit_test PRIVATE
    TOOLKIT_RESIZE_CLIENT="$<TARGET_FILE:toolkit-resize-client>")
add_dependencies(window_visual_toolkit_test toolkit-resize-client)
set_tests_properties(window_visual_toolkit_test PROPERTIES TIMEOUT 70
    ENVIRONMENT "LIBGL_ALWAYS_SOFTWARE=1;EGL_PLATFORM=surfaceless")

if(ONYX_ENABLE_XWAYLAND)
    onyx_add_test(xwayland_test onyx-xwayland onyx-wayland-shell onyx-wayland-input onyx-render onyx-decoration PkgConfig::WaylandClient)
    add_executable(xwayland-startup-fault manual/xwayland_startup_fault.cpp)
    target_compile_definitions(xwayland_test PRIVATE XWAYLAND_FAULT_PATH="$<TARGET_FILE:xwayland-startup-fault>")
    add_executable(x11-test-client xwayland/x11_client.cpp)
    target_link_libraries(x11-test-client PRIVATE PkgConfig::Xcb)
    target_compile_definitions(xwayland_test PRIVATE X11_TEST_CLIENT="$<TARGET_FILE:x11-test-client>"
        GTK_DND_CLIENT="${CMAKE_CURRENT_SOURCE_DIR}/dnd/gtk_client.py")
    add_dependencies(xwayland_test xwayland-startup-fault x11-test-client)
    set_tests_properties(xwayland_test PROPERTIES TIMEOUT 90 ENVIRONMENT "LIBGL_ALWAYS_SOFTWARE=1;EGL_PLATFORM=surfaceless")
endif()

onyx_add_test(display_runtime_test onyx-display-runtime onyx-session)

onyx_add_test(capture_pixel_test onyx-render)
onyx_add_test(render_internals_test onyx-render PkgConfig::Gbm PkgConfig::Libdrm)
set_tests_properties(render_internals_test PROPERTIES ENVIRONMENT "LIBGL_ALWAYS_SOFTWARE=1;EGL_PLATFORM=surfaceless")
set_tests_properties(capture_pixel_test PROPERTIES ENVIRONMENT "LIBGL_ALWAYS_SOFTWARE=1;EGL_PLATFORM=surfaceless")
onyx_add_test(desk_switch_pixel_test onyx-scene onyx-render)
set_tests_properties(desk_switch_pixel_test PROPERTIES ENVIRONMENT "LIBGL_ALWAYS_SOFTWARE=1;EGL_PLATFORM=surfaceless")
onyx_add_test(overview_pixel_test onyx-scene onyx-render)
set_tests_properties(overview_pixel_test PROPERTIES ENVIRONMENT "LIBGL_ALWAYS_SOFTWARE=1;EGL_PLATFORM=surfaceless")
onyx_add_test(wallpaper_pixel_test onyx-scene onyx-render)
set_tests_properties(wallpaper_pixel_test PROPERTIES ENVIRONMENT "LIBGL_ALWAYS_SOFTWARE=1;EGL_PLATFORM=surfaceless")
set_tests_properties(image_capture_test PROPERTIES TIMEOUT 15)


onyx_add_test(damage_test onyx-compositor-core)
onyx_add_test(damage_pixel_test onyx-scene onyx-render)
set_tests_properties(damage_pixel_test PROPERTIES ENVIRONMENT "LIBGL_ALWAYS_SOFTWARE=1;EGL_PLATFORM=surfaceless")
onyx_add_test(damage_gbm_test onyx-scene onyx-render PkgConfig::Gbm)
onyx_add_test(dmabuf_format_gbm_test onyx-render PkgConfig::Gbm)
onyx_add_test(capture_dmabuf_gbm_test onyx-render PkgConfig::Gbm PkgConfig::Libdrm)

onyx_add_test(idle_notify_protocol_test onyx-wayland-input PkgConfig::WaylandClient)

onyx_add_test(auth_controller_test onyx-auth)
onyx_add_test(switcher_view_test onyx-switcher)
onyx_add_test(shell_test onyx-shell onyx-session onyx-wayland-input)
onyx_add_test(shell_gpu_pixel_test onyx-shell onyx-render)
set_tests_properties(shell_gpu_pixel_test PROPERTIES ENVIRONMENT "LIBGL_ALWAYS_SOFTWARE=1;EGL_PLATFORM=surfaceless")
add_executable(onyx-shell-memory-bench manual/shell_memory_bench.cpp)
target_include_directories(onyx-shell-memory-bench PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(onyx-shell-memory-bench PRIVATE onyx-shell-osd onyx-shell-dock-view
    onyx-shell-wallpaper onyx-shell-launchpad-view onyx-shell-notification-view onyx-shell-notification
    onyx-shell-screenshot
    onyx-decoration onyx-render onyx-test-loop)
onyx_add_test(panel_gpu_pixel_test onyx-auth onyx-render)
target_include_directories(panel_gpu_pixel_test PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
set_tests_properties(panel_gpu_pixel_test PROPERTIES ENVIRONMENT "LIBGL_ALWAYS_SOFTWARE=1;EGL_PLATFORM=surfaceless")
onyx_add_test(switcher_gpu_pixel_test onyx-switcher onyx-render)
set_tests_properties(switcher_gpu_pixel_test PROPERTIES ENVIRONMENT "LIBGL_ALWAYS_SOFTWARE=1;EGL_PLATFORM=surfaceless")
onyx_add_test(auth_ui_test onyx-auth)
target_compile_definitions(auth_ui_test PRIVATE ONYX_PO_DIR="${PROJECT_SOURCE_DIR}/po")
onyx_add_test(greetd_backend_test onyx-auth)
onyx_add_test(screen_saver_service_test onyx-session)
onyx_add_test(applications_service_test onyx-session)

onyx_add_test(window_debug_service_test onyx-session)

onyx_add_test(sleep_lock_test onyx-session)

onyx_add_test(power_button_test onyx-session)

onyx_add_test(input_method_protocol_test onyx-wayland-input PkgConfig::WaylandClient)
set_tests_properties(input_method_protocol_test PROPERTIES TIMEOUT 45)

add_executable(input_method_settings_test input_method_settings_test.cpp)
target_include_directories(input_method_settings_test PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(input_method_settings_test PRIVATE onyx-input-method-settings
    GTest::gtest_main)
add_test(NAME input_method_settings_test COMMAND input_method_settings_test)

add_executable(input_method_launched_client input_method/launched_client.cpp)
target_link_libraries(input_method_launched_client PRIVATE PkgConfig::WaylandClient)
onyx_add_test(input_method_launcher_test onyx-wayland-input
    onyx-wayland-private-shell PkgConfig::WaylandClient)
target_compile_definitions(input_method_launcher_test PRIVATE
    ONYX_LAUNCHED_CLIENT="$<TARGET_FILE:input_method_launched_client>")
add_dependencies(input_method_launcher_test input_method_launched_client)
set_tests_properties(input_method_launcher_test PROPERTIES TIMEOUT 60)

# Sanitizer builds need a scale of about 5.
set(ONYX_TEST_TIMEOUT_SCALE 1 CACHE STRING "Multiplier for every test's TIMEOUT")
if(NOT ONYX_TEST_TIMEOUT_SCALE EQUAL 1)
    get_directory_property(onyx_all_tests TESTS)
    foreach(test ${onyx_all_tests})
        get_test_property(${test} TIMEOUT timeout)
        if(timeout AND NOT timeout STREQUAL "NOTFOUND")
            math(EXPR scaled "${timeout} * ${ONYX_TEST_TIMEOUT_SCALE}")
            set_tests_properties(${test} PROPERTIES TIMEOUT ${scaled})
        endif()
    endforeach()
endif()

add_subdirectory(shell)

# The last test fails when a test left a process behind or ran outside the
# launcher; ctest runs it after every other test, also when only some are
# chosen.
add_test(NAME isolation-start COMMAND ${ONYX_PYTHON} ${CMAKE_CURRENT_SOURCE_DIR}/isolate.py
    --start ${ONYX_TEST_RECORD})
add_test(NAME isolation-check
    COMMAND ${ONYX_PYTHON} ${CMAKE_CURRENT_SOURCE_DIR}/isolate.py --check ${ONYX_TEST_RECORD}/writes.log
        --since ${ONYX_TEST_RECORD}/since --ctest ${CMAKE_CTEST_COMMAND} ${CMAKE_BINARY_DIR})
set_tests_properties(isolation-start PROPERTIES FIXTURES_SETUP isolation)
set_tests_properties(isolation-check PROPERTIES FIXTURES_CLEANUP isolation)
foreach(directory ${CMAKE_CURRENT_SOURCE_DIR} ${CMAKE_CURRENT_SOURCE_DIR}/shell)
    get_property(tests DIRECTORY ${directory} PROPERTY TESTS)
    list(REMOVE_ITEM tests isolation-start isolation-check)
    set_property(TEST ${tests} DIRECTORY ${directory} APPEND PROPERTY FIXTURES_REQUIRED isolation)
endforeach()

find_package(OnyxClients REQUIRED COMPONENTS accounts)

add_library(onyx-shell-app-menus STATIC
    src/shell/menubar/app_menus_model.cpp
    src/shell/menubar/app_menus_model.h
    src/shell/menubar/app_menus_view.cpp
    src/shell/menubar/app_menus_view.h
)
target_link_libraries(onyx-shell-app-menus PUBLIC onyx-shell onyx-shell-menubar
    onyx-shell-menubar-view Onyx::AccountsClient)
target_link_libraries(onyx-compositor PRIVATE onyx-shell-app-menus)

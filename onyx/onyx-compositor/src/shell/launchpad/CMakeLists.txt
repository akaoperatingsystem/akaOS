add_library(onyx-shell-launchpad STATIC
    launchpad.cpp
    launchpad.h
    launchpad_model.cpp
    launchpad_model.h
)
target_link_libraries(onyx-shell-launchpad PUBLIC onyx-shell-dock)

project(onyx-session)
set(TARGET onyx-session)

set(SOURCES
    application.cpp
    autostartentries.cpp
    main.cpp
    processmanager.cpp
    restartpolicy.cpp
    compositorprocess.cpp
    xwaylandenvironment.cpp
    shellprocess.cpp
    shellconnection.cpp
    power.cpp
    userdirectories.cpp
)

add_executable(${TARGET} ${SOURCES})
target_link_libraries(${TARGET}
        onyx-core-common
        Onyx::ToolkitBase
)

install(TARGETS ${TARGET} DESTINATION ${CMAKE_INSTALL_BINDIR})
install(PROGRAMS onyx-wayland-session DESTINATION ${CMAKE_INSTALL_BINDIR})
install(FILES onyx-mimeapps.list DESTINATION ${CMAKE_INSTALL_DATAROOTDIR}/applications)

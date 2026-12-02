# Clients of system services, one library per directory, linking only
# the toolkit's base library. They form the OnyxClients package; a
# consumer asks for them by directory name:
#   find_package(OnyxClients REQUIRED COMPONENTS appearance)
#   target_link_libraries(app PRIVATE Onyx::AppearanceClient)

find_package(OnyxToolkit REQUIRED)

set(ONYX_FRAMEWORK_CLIENTS "all" CACHE STRING
    "The clients/ directories to build: all, or a list of their names")

# onyx_add_client(<name> TARGET <Target> SOURCES ... HEADERS ... [LIBRARIES ...])
# builds libonyx-<name>-client as Onyx::<Target>, its headers included
# as <onyx/<name>/...>.
function(onyx_add_client name)
    cmake_parse_arguments(arg "" "TARGET" "SOURCES;HEADERS;LIBRARIES" ${ARGN})
    onyx_framework_add_library(onyx-${name}-client
        TARGET ${arg_TARGET}
        MODULE ${name}
        EXPORT OnyxClient${name}Targets
        SOURCES ${arg_SOURCES}
        HEADERS ${arg_HEADERS}
        PUBLIC_LIBRARIES Onyx::ToolkitBase ${arg_LIBRARIES}
    )
    onyx_framework_export(OnyxClients OnyxClient${name}Targets)
endfunction()

file(GLOB client_directories LIST_DIRECTORIES true ${CMAKE_CURRENT_SOURCE_DIR}/*)
foreach(directory ${client_directories})
    get_filename_component(name ${directory} NAME)
    if(NOT EXISTS ${directory}/CMakeLists.txt)
        continue()
    endif()
    if(ONYX_FRAMEWORK_CLIENTS STREQUAL "all" OR name IN_LIST ONYX_FRAMEWORK_CLIENTS)
        add_subdirectory(${name})
    endif()
endforeach()

onyx_framework_add_package(OnyxClients)

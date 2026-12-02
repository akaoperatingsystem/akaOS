cmake_minimum_required(VERSION 3.16)

project(OnyxFramework
    VERSION 1.0
    LANGUAGES CXX
)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

list(APPEND CMAKE_MODULE_PATH ${PROJECT_SOURCE_DIR}/cmake)

include(GNUInstallDirs)
include(CTest)
include(OnyxFrameworkHelpers)

add_subdirectory(clients)
add_subdirectory(files)
add_subdirectory(pdf)

onyx_add_translations(onyx-framework SOURCES clients common files)

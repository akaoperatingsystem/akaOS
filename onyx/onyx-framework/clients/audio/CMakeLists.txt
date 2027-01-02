find_package(PkgConfig REQUIRED)
pkg_check_modules(AKA_AUDIO REQUIRED aka-audio)

onyx_add_client(audio TARGET AudioClient
    SOURCES
        audio_model.cpp
        audio_object.cpp
        backend.cpp
        volume_monitor.cpp
    HEADERS
        audio_model.h
        audio_object.h
        backend.h
        volume_monitor.h
)
target_include_directories(onyx-audio-client PUBLIC ${AKA_AUDIO_INCLUDE_DIRS})
target_link_libraries(onyx-audio-client PUBLIC ${AKA_AUDIO_LIBRARIES})

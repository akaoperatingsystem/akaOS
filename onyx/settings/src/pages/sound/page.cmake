find_package(OnyxClients REQUIRED COMPONENTS audio)
target_link_libraries(settings-core PUBLIC Onyx::AudioClient)

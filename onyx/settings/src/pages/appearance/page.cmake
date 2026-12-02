find_package(OnyxClients REQUIRED COMPONENTS appearance)
target_link_libraries(settings-core PUBLIC Onyx::AppearanceClient)

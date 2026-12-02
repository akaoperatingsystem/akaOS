find_package(OnyxClients REQUIRED COMPONENTS display)
target_link_libraries(settings-core PUBLIC Onyx::DisplayClient)

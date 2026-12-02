find_package(OnyxClients REQUIRED COMPONENTS upower)
target_link_libraries(settings-core PUBLIC Onyx::UPowerClient)

find_package(OnyxClients REQUIRED COMPONENTS bluez)
target_link_libraries(settings-core PUBLIC Onyx::BluezClient)

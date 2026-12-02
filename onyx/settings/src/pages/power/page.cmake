find_package(OnyxClients REQUIRED COMPONENTS upower powerprofiles)
target_link_libraries(settings-core PUBLIC Onyx::UPowerClient Onyx::PowerProfilesClient)

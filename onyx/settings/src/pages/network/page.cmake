find_package(OnyxClients REQUIRED COMPONENTS networkmanager)
target_link_libraries(settings-core PUBLIC Onyx::NetworkManagerClient)

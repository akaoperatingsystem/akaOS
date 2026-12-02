find_package(OnyxClients REQUIRED COMPONENTS fprint)
target_link_libraries(settings-core PUBLIC Onyx::FprintClient)

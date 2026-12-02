find_package(OnyxClients REQUIRED COMPONENTS packagekit)
target_link_libraries(settings-core PUBLIC Onyx::PackageKitClient)

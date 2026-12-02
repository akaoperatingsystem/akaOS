find_package(OnyxClients REQUIRED COMPONENTS accounts)
find_library(SETTINGS_CRYPT_LIBRARY crypt REQUIRED)
target_link_libraries(settings-core PUBLIC Onyx::AccountsClient ${SETTINGS_CRYPT_LIBRARY})

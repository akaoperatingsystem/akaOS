add_executable(onyx-toolkit-demo
    demo/main.cpp
)

target_link_libraries(onyx-toolkit-demo PRIVATE onyx-toolkit)

add_executable(onyx-toolkit-gallery
    gallery/main.cpp
)

target_link_libraries(onyx-toolkit-gallery PRIVATE onyx-toolkit)

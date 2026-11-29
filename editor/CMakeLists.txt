cmake_minimum_required(VERSION 3.16)
project(yonder_map_editor LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

set(CMAKE_RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/bin)
find_package(Threads REQUIRED)
find_package(ZLIB REQUIRED)
add_library(yonder_map_generation STATIC src/Generate.cpp src/MapFile.cpp src/LargeGenerate.cpp src/LargeRegions.cpp src/LargeMapFile.cpp src/CompactMapFile.cpp src/History.cpp src/HistoryFile.cpp src/HistoryTerrain.cpp)
target_include_directories(yonder_map_generation PUBLIC src)
target_link_libraries(yonder_map_generation PUBLIC Threads::Threads ZLIB::ZLIB)
add_executable(yonder_map_generator src/GenerateMain.cpp)
target_link_libraries(yonder_map_generator PRIVATE yonder_map_generation)

option(YONDER_BUILD_EDITOR "Build SDL map editor" ON)
if(YONDER_BUILD_EDITOR)

include(FetchContent)

set(SDL_SHARED ON CACHE BOOL "" FORCE)
set(SDL_STATIC OFF CACHE BOOL "" FORCE)
set(SDL_TEST OFF CACHE BOOL "" FORCE)
set(SDL_TESTS OFF CACHE BOOL "" FORCE)
FetchContent_Declare(
    sdl2
    URL https://github.com/libsdl-org/SDL/releases/download/release-2.32.10/SDL2-2.32.10.tar.gz
)
FetchContent_MakeAvailable(sdl2)

FetchContent_Declare(
    imgui
    GIT_REPOSITORY https://github.com/ocornut/imgui.git
    GIT_TAG v1.91.8
    GIT_SHALLOW TRUE
)
FetchContent_GetProperties(imgui)
if(NOT imgui_POPULATED)
    FetchContent_Populate(imgui)
endif()

add_library(imgui STATIC
    ${imgui_SOURCE_DIR}/imgui.cpp
    ${imgui_SOURCE_DIR}/imgui_draw.cpp
    ${imgui_SOURCE_DIR}/imgui_tables.cpp
    ${imgui_SOURCE_DIR}/imgui_widgets.cpp
    ${imgui_SOURCE_DIR}/backends/imgui_impl_sdl2.cpp
    ${imgui_SOURCE_DIR}/backends/imgui_impl_sdlrenderer2.cpp
)
target_include_directories(imgui PUBLIC
    ${imgui_SOURCE_DIR}
    ${imgui_SOURCE_DIR}/backends
)
target_link_libraries(imgui PUBLIC SDL2::SDL2)

add_executable(yonder_map_editor
    src/main.cpp
)
target_include_directories(yonder_map_editor PRIVATE src)
target_link_libraries(yonder_map_editor PRIVATE yonder_map_generation imgui SDL2::SDL2)

if(APPLE)
    set_target_properties(yonder_map_editor PROPERTIES
        BUILD_RPATH "@executable_path"
        INSTALL_RPATH "@executable_path"
    )
endif()

add_custom_command(TARGET yonder_map_editor POST_BUILD
    COMMAND "${CMAKE_COMMAND}" -E copy_if_different
        "$<TARGET_FILE:SDL2::SDL2>"
        "$<TARGET_FILE_DIR:yonder_map_editor>"
)
endif()

include(CTest)
if(BUILD_TESTING)
    add_executable(yonder_history_accounts_test tests/HistoryAccountsTest.cpp)
    target_link_libraries(yonder_history_accounts_test PRIVATE yonder_map_generation)
    add_test(NAME yonder_history_accounts COMMAND yonder_history_accounts_test)
    add_executable(yonder_history_density_test tests/HistoryDensityTest.cpp)
    target_link_libraries(yonder_history_density_test PRIVATE yonder_map_generation)
    add_test(NAME yonder_history_density COMMAND yonder_history_density_test)
    add_executable(yonder_history_asset_test tests/HistoryAssetTest.cpp)
    target_link_libraries(yonder_history_asset_test PRIVATE yonder_map_generation)
    add_test(NAME yonder_history_asset COMMAND yonder_history_asset_test)
    add_executable(yonder_history_terrain_test tests/HistoryTerrainTest.cpp)
    target_link_libraries(yonder_history_terrain_test PRIVATE yonder_map_generation)
    add_test(NAME yonder_history_terrain COMMAND yonder_history_terrain_test)
    add_executable(yonder_history_test tests/HistoryTest.cpp)
    target_link_libraries(yonder_history_test PRIVATE yonder_map_generation)
    add_test(NAME yonder_history COMMAND yonder_history_test)
    add_executable(yonder_history_file_test tests/HistoryFileTest.cpp)
    target_link_libraries(yonder_history_file_test PRIVATE yonder_map_generation)
    add_test(NAME yonder_history_file COMMAND yonder_history_file_test)
    add_executable(yonder_generate_test
        tests/GenerateTest.cpp
        src/Generate.cpp
        src/MapFile.cpp
        src/HistoryFile.cpp
    )
    target_include_directories(yonder_generate_test PRIVATE src)
    target_compile_definitions(yonder_generate_test PRIVATE YONDER_EDITOR_TEST_DATA="${CMAKE_CURRENT_SOURCE_DIR}/tests/fixtures")
    add_test(NAME yonder_generate COMMAND yonder_generate_test)
    add_executable(yonder_large_map_file_test tests/LargeMapFileTest.cpp src/LargeMapFile.cpp src/HistoryFile.cpp)
    target_include_directories(yonder_large_map_file_test PRIVATE src)
    add_test(NAME yonder_large_map_file COMMAND yonder_large_map_file_test)
    add_executable(yonder_compact_map_file_test tests/CompactMapFileTest.cpp)
    target_link_libraries(yonder_compact_map_file_test PRIVATE yonder_map_generation)
    add_test(NAME yonder_compact_map_file COMMAND yonder_compact_map_file_test)
    add_executable(yonder_large_generate_test tests/LargeGenerateTest.cpp)
    target_link_libraries(yonder_large_generate_test PRIVATE yonder_map_generation)
    add_test(NAME yonder_large_generate COMMAND yonder_large_generate_test)
    add_executable(yonder_large_regions_test tests/LargeRegionsTest.cpp src/LargeRegions.cpp)
    target_include_directories(yonder_large_regions_test PRIVATE src)
    add_test(NAME yonder_large_regions COMMAND yonder_large_regions_test)
    add_executable(yonder_regional_export_test tests/RegionalExportTest.cpp)
    target_link_libraries(yonder_regional_export_test PRIVATE yonder_map_generation)
    add_test(NAME yonder_regional_export COMMAND yonder_regional_export_test)
endif()

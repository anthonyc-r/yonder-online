cmake_minimum_required(VERSION 3.16)
project(yonder_client LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

set(CMAKE_RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/bin)
set(CMAKE_LIBRARY_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/bin)
set(CMAKE_ARCHIVE_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/lib)

find_package(Threads REQUIRED)

include(FetchContent)

# Ogre only auto-builds SDL2 on Windows; Bites needs it for input on Mac/Linux.
set(SDL2_INSTALL_DIR "${CMAKE_BINARY_DIR}/sdl2-install")
FetchContent_Declare(
    sdl2
    URL https://github.com/libsdl-org/SDL/releases/download/release-2.32.10/SDL2-2.32.10.tar.gz
)
FetchContent_GetProperties(sdl2)
if(NOT sdl2_POPULATED)
    FetchContent_Populate(sdl2)
    if(NOT EXISTS "${SDL2_INSTALL_DIR}/lib" AND NOT EXISTS "${SDL2_INSTALL_DIR}/lib64")
        file(MAKE_DIRECTORY "${sdl2_BINARY_DIR}")
        execute_process(
            COMMAND "${CMAKE_COMMAND}"
                -S "${sdl2_SOURCE_DIR}"
                -B "${sdl2_BINARY_DIR}"
                -DCMAKE_INSTALL_PREFIX=${SDL2_INSTALL_DIR}
                -DCMAKE_BUILD_TYPE=${CMAKE_BUILD_TYPE}
                -DSDL_SHARED=ON
                -DSDL_STATIC=OFF
                -DSDL_TEST=OFF
                -DSDL_TESTS=OFF
            RESULT_VARIABLE _sdl_cfg
        )
        if(NOT _sdl_cfg EQUAL 0)
            message(FATAL_ERROR "SDL2 configure failed")
        endif()
        execute_process(
            COMMAND "${CMAKE_COMMAND}" --build "${sdl2_BINARY_DIR}" --config Release --target install -j
            RESULT_VARIABLE _sdl_bld
        )
        if(NOT _sdl_bld EQUAL 0)
            message(FATAL_ERROR "SDL2 build failed")
        endif()
    endif()
endif()
list(PREPEND CMAKE_PREFIX_PATH "${SDL2_INSTALL_DIR}")

set(OGRE_BUILD_SAMPLES OFF CACHE BOOL "" FORCE)
set(OGRE_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(OGRE_BUILD_TOOLS OFF CACHE BOOL "" FORCE)
set(OGRE_INSTALL_SAMPLES OFF CACHE BOOL "" FORCE)
set(OGRE_BUILD_COMPONENT_PYTHON OFF CACHE BOOL "" FORCE)
set(OGRE_BUILD_COMPONENT_JAVA OFF CACHE BOOL "" FORCE)
set(OGRE_BUILD_COMPONENT_CSHARP OFF CACHE BOOL "" FORCE)
set(OGRE_BUILD_COMPONENT_BITES ON CACHE BOOL "" FORCE)
set(OGRE_BUILD_COMPONENT_OVERLAY ON CACHE BOOL "" FORCE)
set(OGRE_BUILD_COMPONENT_OVERLAY_IMGUI ON CACHE BOOL "" FORCE)
set(OGRE_BUILD_COMPONENT_RTSHADERSYSTEM ON CACHE BOOL "" FORCE)
set(OGRE_BUILD_PLUGIN_ASSIMP OFF CACHE BOOL "" FORCE)
set(OGRE_BUILD_PLUGIN_PCZ OFF CACHE BOOL "" FORCE)
set(OGRE_BUILD_PLUGIN_BSP OFF CACHE BOOL "" FORCE)
set(OGRE_BUILD_DEPENDENCIES ON CACHE BOOL "" FORCE)
set(OGRE_BUILD_LIBS_AS_FRAMEWORKS OFF CACHE BOOL "" FORCE)
set(OGRE_INSTALL_PDB OFF CACHE BOOL "" FORCE)
if(WIN32)
    set(OGRE_BUILD_RENDERSYSTEM_D3D9 OFF CACHE BOOL "" FORCE)
    set(OGRE_BUILD_RENDERSYSTEM_GL OFF CACHE BOOL "" FORCE)
endif()
if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
    set(OGRE_BUILD_RENDERSYSTEM_GL OFF CACHE BOOL "" FORCE)
    set(OGRE_BUILD_RENDERSYSTEM_GL3PLUS ON CACHE BOOL "" FORCE)
endif()

FetchContent_Declare(
    ogre
    GIT_REPOSITORY https://github.com/OGRECave/ogre.git
    GIT_TAG v14.5.2
    GIT_SHALLOW TRUE
)
FetchContent_MakeAvailable(ogre)

add_executable(yonder_client
    src/main.cpp
    src/Protocol.cpp
    src/NetClient.cpp
    src/WorldView.cpp
    src/YmsLoader.cpp
    src/ClientApp.cpp
    src/Hud.cpp
    src/Paths.cpp
)

target_include_directories(yonder_client PRIVATE src)
target_link_libraries(yonder_client PRIVATE OgreBites OgreRTShaderSystem OgreOverlay Threads::Threads)
find_package(SDL2 REQUIRED)
if(WIN32 AND TARGET SDL2::SDL2main)
    target_link_libraries(yonder_client PRIVATE SDL2::SDL2main)
endif()
target_link_libraries(yonder_client PRIVATE SDL2::SDL2)

if(WIN32)
    target_link_libraries(yonder_client PRIVATE ws2_32)
    set_target_properties(yonder_client PROPERTIES
        OUTPUT_NAME "Yonder"
        WIN32_EXECUTABLE TRUE
    )
    if(MSVC)
        target_compile_definitions(yonder_client PRIVATE _CRT_SECURE_NO_WARNINGS NOMINMAX)
        target_compile_options(yonder_client PRIVATE /utf-8)
    endif()
    set(YONDER_ICO "${CMAKE_CURRENT_SOURCE_DIR}/windows/Yonder.ico")
    configure_file(
        "${CMAKE_CURRENT_SOURCE_DIR}/windows/Yonder.rc.in"
        "${CMAKE_CURRENT_BINARY_DIR}/Yonder.rc"
        @ONLY
    )
    target_sources(yonder_client PRIVATE "${CMAKE_CURRENT_BINARY_DIR}/Yonder.rc")
endif()

# Plugins are dlopen'd from plugins.cfg, so they are not link dependencies.
foreach(_yonder_plugin IN ITEMS
        RenderSystem_GL3Plus
        RenderSystem_Direct3D11
        Codec_STBI
        Plugin_ParticleFX
        Plugin_OctreeSceneManager
        Plugin_DotScene)
    if(TARGET ${_yonder_plugin})
        add_dependencies(yonder_client ${_yonder_plugin})
    endif()
endforeach()

set(YONDER_DEFAULT_HOST "51.195.216.102" CACHE STRING "Public game server host compiled into the client")
set(YONDER_DEFAULT_PORT 4000 CACHE STRING "Public game server port compiled into the client")

target_compile_definitions(yonder_client PRIVATE
    OGRE_MEDIA_DIR="${ogre_SOURCE_DIR}/Media"
    YONDER_ASSET_DIR="${CMAKE_CURRENT_SOURCE_DIR}/assets"
    YONDER_ICON_PATH="${CMAKE_CURRENT_SOURCE_DIR}/macos/Yonder.png"
    YONDER_DEFAULT_HOST="${YONDER_DEFAULT_HOST}"
    YONDER_DEFAULT_PORT=${YONDER_DEFAULT_PORT}
)

if(APPLE)
    enable_language(OBJCXX)
    target_sources(yonder_client PRIVATE src/MacIcon.mm)
    set_source_files_properties(src/MacIcon.mm PROPERTIES COMPILE_FLAGS "-fobjc-arc")
    target_link_libraries(yonder_client PRIVATE "-framework AppKit")
    set_target_properties(yonder_client PROPERTIES
        MACOSX_BUNDLE TRUE
        OUTPUT_NAME "Yonder"
        MACOSX_BUNDLE_BUNDLE_NAME "Yonder"
        MACOSX_BUNDLE_GUI_IDENTIFIER "online.yonder.client"
        MACOSX_BUNDLE_BUNDLE_VERSION "0.1.0"
        MACOSX_BUNDLE_SHORT_VERSION_STRING "0.1.0"
        MACOSX_BUNDLE_COPYRIGHT "Yonder"
        MACOSX_BUNDLE_ICON_FILE "Yonder"
        MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_SOURCE_DIR}/macos/Info.plist.in"
        BUILD_WITH_INSTALL_RPATH TRUE
        BUILD_RPATH "@executable_path"
        INSTALL_RPATH "@executable_path"
    )

    add_custom_command(TARGET yonder_client POST_BUILD
        COMMAND "${CMAKE_COMMAND}" -E copy_directory
            "${SDL2_INSTALL_DIR}/lib"
            "$<TARGET_FILE_DIR:yonder_client>"
        COMMAND "${CMAKE_COMMAND}" -E copy_directory
            "${ogre_BINARY_DIR}/lib/macosx"
            "$<TARGET_FILE_DIR:yonder_client>"
        COMMAND "${CMAKE_COMMAND}" -E make_directory
            "$<TARGET_BUNDLE_DIR:yonder_client>/Contents/Resources/assets"
        COMMAND "${CMAKE_COMMAND}" -E make_directory
            "$<TARGET_BUNDLE_DIR:yonder_client>/Contents/Resources/Media"
        COMMAND "${CMAKE_COMMAND}" -E copy_if_different
            "${CMAKE_CURRENT_SOURCE_DIR}/macos/plugins.cfg"
            "$<TARGET_BUNDLE_DIR:yonder_client>/Contents/Resources/plugins.cfg"
        COMMAND "${CMAKE_COMMAND}" -E copy_if_different
            "${CMAKE_CURRENT_SOURCE_DIR}/macos/resources.cfg"
            "$<TARGET_BUNDLE_DIR:yonder_client>/Contents/Resources/resources.cfg"
        COMMAND "${CMAKE_COMMAND}" -E rm -f
            "$<TARGET_BUNDLE_DIR:yonder_client>/Contents/Resources/server.cfg"
        COMMAND /bin/bash "${CMAKE_CURRENT_SOURCE_DIR}/macos/make_icns.sh"
            "${CMAKE_CURRENT_SOURCE_DIR}/macos/Yonder.png"
            "$<TARGET_BUNDLE_DIR:yonder_client>/Contents/Resources/Yonder.icns"
        COMMAND "${CMAKE_COMMAND}" -E copy_if_different
            "${CMAKE_CURRENT_SOURCE_DIR}/macos/Yonder.png"
            "$<TARGET_BUNDLE_DIR:yonder_client>/Contents/Resources/Yonder.png"
        COMMAND "${CMAKE_COMMAND}" -E copy_directory
            "${CMAKE_CURRENT_SOURCE_DIR}/assets"
            "$<TARGET_BUNDLE_DIR:yonder_client>/Contents/Resources/assets"
        COMMAND "${CMAKE_COMMAND}" -E copy_directory
            "${ogre_SOURCE_DIR}/Media/Main"
            "$<TARGET_BUNDLE_DIR:yonder_client>/Contents/Resources/Media/Main"
        COMMAND "${CMAKE_COMMAND}" -E copy_directory
            "${ogre_SOURCE_DIR}/Media/RTShaderLib"
            "$<TARGET_BUNDLE_DIR:yonder_client>/Contents/Resources/Media/RTShaderLib"
        COMMAND /bin/bash "${CMAKE_CURRENT_SOURCE_DIR}/macos/fixup_bundle.sh"
            "$<TARGET_BUNDLE_DIR:yonder_client>"
        COMMAND "${CMAKE_COMMAND}" -E rm -f
            "${CMAKE_BINARY_DIR}/bin/yonder_client"
        COMMAND "${CMAKE_COMMAND}" -E create_symlink
            "Yonder.app/Contents/MacOS/Yonder"
            "${CMAKE_BINARY_DIR}/bin/yonder_client"
    )
elseif(WIN32)
    add_custom_command(TARGET yonder_client POST_BUILD
        COMMAND "${CMAKE_COMMAND}"
            -DSRC="$<TARGET_FILE_DIR:OgreMain>"
            -DROOT="${CMAKE_BINARY_DIR}"
            -DDST="$<TARGET_FILE_DIR:yonder_client>"
            -P "${CMAKE_CURRENT_SOURCE_DIR}/windows/copy_dlls.cmake"
        COMMAND "${CMAKE_COMMAND}" -E copy_if_different
            "$<TARGET_FILE:SDL2::SDL2>"
            "$<TARGET_FILE_DIR:yonder_client>"
        COMMAND "${CMAKE_COMMAND}" -E copy_if_different
            "${CMAKE_CURRENT_SOURCE_DIR}/windows/plugins.cfg"
            "$<TARGET_FILE_DIR:yonder_client>/plugins.cfg"
        COMMAND "${CMAKE_COMMAND}" -E copy_if_different
            "${CMAKE_CURRENT_SOURCE_DIR}/windows/resources.cfg"
            "$<TARGET_FILE_DIR:yonder_client>/resources.cfg"
        COMMAND "${CMAKE_COMMAND}" -E rm -f
            "$<TARGET_FILE_DIR:yonder_client>/server.cfg"
        COMMAND "${CMAKE_COMMAND}" -E copy_if_different
            "${CMAKE_CURRENT_SOURCE_DIR}/macos/Yonder.png"
            "$<TARGET_FILE_DIR:yonder_client>/Yonder.png"
        COMMAND "${CMAKE_COMMAND}" -E copy_directory
            "${CMAKE_CURRENT_SOURCE_DIR}/assets"
            "$<TARGET_FILE_DIR:yonder_client>/assets"
        COMMAND "${CMAKE_COMMAND}" -E copy_directory
            "${ogre_SOURCE_DIR}/Media/Main"
            "$<TARGET_FILE_DIR:yonder_client>/Media/Main"
        COMMAND "${CMAKE_COMMAND}" -E copy_directory
            "${ogre_SOURCE_DIR}/Media/RTShaderLib"
            "$<TARGET_FILE_DIR:yonder_client>/Media/RTShaderLib"
    )
elseif(CMAKE_SYSTEM_NAME STREQUAL "Linux")
    include(linux/build.cmake)
else()
    add_custom_command(TARGET yonder_client POST_BUILD
        COMMAND "${CMAKE_COMMAND}" -E copy_directory
            "${SDL2_INSTALL_DIR}/lib"
            "$<TARGET_FILE_DIR:yonder_client>"
        COMMAND "${CMAKE_COMMAND}" -E copy_if_different
            "${CMAKE_SOURCE_DIR}/plugins.cfg"
            "$<TARGET_FILE_DIR:yonder_client>/plugins.cfg"
        COMMAND "${CMAKE_COMMAND}" -E copy_if_different
            "${CMAKE_SOURCE_DIR}/ogre.cfg"
            "$<TARGET_FILE_DIR:yonder_client>/ogre.cfg"
        COMMAND "${CMAKE_COMMAND}" -E copy_if_different
            "${ogre_BINARY_DIR}/bin/resources.cfg"
            "$<TARGET_FILE_DIR:yonder_client>/resources.cfg"
    )
endif()

option(YONDER_BUILD_PERF_TESTS "Build offline rendering and picking checks" OFF)
if(YONDER_BUILD_PERF_TESTS)
    enable_testing()
    if(UNIX)
        add_executable(yonder_net_client_test tests/NetClientTest.cpp src/NetClient.cpp src/Protocol.cpp)
        target_include_directories(yonder_net_client_test PRIVATE src)
        target_link_libraries(yonder_net_client_test PRIVATE Threads::Threads)
        add_test(NAME net_client COMMAND yonder_net_client_test)
    endif()

    add_executable(yonder_inventory_drag_test tests/InventoryDragTest.cpp src/Hud.cpp src/Paths.cpp src/Protocol.cpp)
    target_include_directories(yonder_inventory_drag_test PRIVATE src)
    target_compile_definitions(yonder_inventory_drag_test PRIVATE
        $<TARGET_PROPERTY:yonder_client,COMPILE_DEFINITIONS>)
    target_link_libraries(yonder_inventory_drag_test PRIVATE OgreOverlay)
    add_test(NAME inventory_drag COMMAND yonder_inventory_drag_test)

    add_executable(yonder_local_movement_test tests/LocalMovementTest.cpp)
    target_include_directories(yonder_local_movement_test PRIVATE src)
    add_test(NAME local_movement COMMAND yonder_local_movement_test)

    add_executable(yonder_protocol_test tests/ProtocolTest.cpp src/Protocol.cpp)
    target_include_directories(yonder_protocol_test PRIVATE src)
    add_test(NAME protocol COMMAND yonder_protocol_test)
    add_executable(yonder_terrain_inspection_test tests/TerrainInspectionTest.cpp)
    target_include_directories(yonder_terrain_inspection_test PRIVATE src)
    add_test(NAME terrain_inspection COMMAND yonder_terrain_inspection_test)
    add_executable(yonder_terrain_footing_test tests/TerrainFootingTest.cpp)
    target_include_directories(yonder_terrain_footing_test PRIVATE src)
    add_test(NAME terrain_footing COMMAND yonder_terrain_footing_test)
    add_executable(yonder_woodcutting_geometry_test tests/WoodcuttingGeometryTest.cpp)
    target_include_directories(yonder_woodcutting_geometry_test PRIVATE src)
    add_test(NAME woodcutting_geometry COMMAND yonder_woodcutting_geometry_test "${CMAKE_CURRENT_SOURCE_DIR}/assets/pine_lod0.yms")
    add_test(NAME woodcutting_geometry_lod1 COMMAND yonder_woodcutting_geometry_test "${CMAKE_CURRENT_SOURCE_DIR}/assets/pine_lod1.yms")
    add_executable(yonder_construction_geometry_test tests/ConstructionGeometryTest.cpp)
    target_include_directories(yonder_construction_geometry_test PRIVATE src)
    add_test(NAME construction_geometry COMMAND yonder_construction_geometry_test)
    add_executable(yonder_water_geometry_test tests/WaterGeometryTest.cpp)
    target_include_directories(yonder_water_geometry_test PRIVATE src)
    add_test(NAME water_geometry COMMAND yonder_water_geometry_test)
    add_executable(yonder_mining_geometry_test tests/MiningGeometryTest.cpp)
    target_include_directories(yonder_mining_geometry_test PRIVATE src)
    add_test(NAME mining_geometry COMMAND yonder_mining_geometry_test)

    add_executable(yonder_quadtree_test tests/TerrainQuadtreeTest.cpp)
    target_include_directories(yonder_quadtree_test PRIVATE src)
    add_test(NAME terrain_quadtree COMMAND yonder_quadtree_test)

    add_executable(yonder_resident_corners_test tests/ResidentCornersTest.cpp)
    target_include_directories(yonder_resident_corners_test PRIVATE src)
    add_test(NAME resident_corners COMMAND yonder_resident_corners_test)

    add_executable(yonder_tree_picking_test tests/TreePickingTest.cpp)
    target_include_directories(yonder_tree_picking_test PRIVATE src)
    target_link_libraries(yonder_tree_picking_test PRIVATE OgreMain)
    add_test(NAME tree_picking COMMAND yonder_tree_picking_test
        "${CMAKE_CURRENT_SOURCE_DIR}/assets/pine_lod0.yms")

    add_executable(yonder_graphical_recovery EXCLUDE_FROM_ALL tests/GraphicalRecoveryTest.cpp
        src/ClientApp.cpp src/WorldView.cpp src/Protocol.cpp src/NetClient.cpp src/Hud.cpp src/YmsLoader.cpp src/Paths.cpp)
    target_include_directories(yonder_graphical_recovery PRIVATE src)
    target_compile_definitions(yonder_graphical_recovery PRIVATE
        $<TARGET_PROPERTY:yonder_client,COMPILE_DEFINITIONS> YONDER_TEST_SETTINGS_DIR="./gui-config")
    target_link_libraries(yonder_graphical_recovery PRIVATE OgreBites OgreRTShaderSystem OgreOverlay SDL2::SDL2 Threads::Threads)
    if(APPLE)
        target_sources(yonder_graphical_recovery PRIVATE src/MacIcon.mm)
        target_link_libraries(yonder_graphical_recovery PRIVATE "-framework AppKit")
    endif()
    if(WIN32)
        target_link_libraries(yonder_graphical_recovery PRIVATE ws2_32)
        if(TARGET SDL2::SDL2main)
            target_link_libraries(yonder_graphical_recovery PRIVATE SDL2::SDL2main)
        endif()
    endif()

    add_executable(yonder_display_test EXCLUDE_FROM_ALL tests/DisplayTest.cpp
        src/ClientApp.cpp src/WorldView.cpp src/Protocol.cpp src/NetClient.cpp src/Hud.cpp src/YmsLoader.cpp src/Paths.cpp)
    target_include_directories(yonder_display_test PRIVATE src)
    target_compile_definitions(yonder_display_test PRIVATE
        $<TARGET_PROPERTY:yonder_client,COMPILE_DEFINITIONS> YONDER_TEST_SETTINGS_DIR="./display-test-config")
    target_link_libraries(yonder_display_test PRIVATE OgreBites OgreRTShaderSystem OgreOverlay SDL2::SDL2 Threads::Threads)
    if(APPLE)
        target_sources(yonder_display_test PRIVATE src/MacIcon.mm)
        target_link_libraries(yonder_display_test PRIVATE "-framework AppKit")
    endif()
    if(WIN32)
        target_link_libraries(yonder_display_test PRIVATE ws2_32)
        if(TARGET SDL2::SDL2main)
            target_link_libraries(yonder_display_test PRIVATE SDL2::SDL2main)
        endif()
    endif()

    add_executable(yonder_render_benchmark tests/RenderBenchmark.cpp
        src/WorldView.cpp src/Protocol.cpp src/YmsLoader.cpp src/Paths.cpp)
    target_include_directories(yonder_render_benchmark PRIVATE src)
    target_compile_definitions(yonder_render_benchmark PRIVATE
        $<TARGET_PROPERTY:yonder_client,COMPILE_DEFINITIONS>)
    target_link_libraries(yonder_render_benchmark PRIVATE
        OgreBites OgreRTShaderSystem OgreOverlay SDL2::SDL2)
    if(WIN32 AND TARGET SDL2::SDL2main)
        target_link_libraries(yonder_render_benchmark PRIVATE SDL2::SDL2main)
    endif()
endif()

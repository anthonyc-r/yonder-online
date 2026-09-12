cmake_minimum_required(VERSION 3.24)
project(yonder_vulkan_lab LANGUAGES CXX)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
include(CTest)

add_executable(yonder_render_world_test tests/RenderWorldTest.cpp src/RenderWorld.cpp)
target_include_directories(yonder_render_world_test PRIVATE src)
add_test(NAME render_world COMMAND yonder_render_world_test)
option(YONDER_VULKAN_CPU_ONLY "Build extraction tests without a GPU SDK" OFF)
if(YONDER_VULKAN_CPU_ONLY)
    return()
endif()

find_package(Vulkan REQUIRED)
find_package(SDL2 CONFIG REQUIRED)
find_program(YONDER_GLSLANG NAMES glslangValidator glslang
    HINTS "$ENV{VULKAN_SDK}/bin" REQUIRED)
include(FetchContent)
FetchContent_Declare(vma
    GIT_REPOSITORY https://github.com/GPUOpen-LibrariesAndSDKs/VulkanMemoryAllocator.git
    GIT_TAG v3.3.0 GIT_SHALLOW TRUE)
FetchContent_MakeAvailable(vma)
# Keep third-party implementation diagnostics separate from renderer warnings.
set_property(TARGET VulkanMemoryAllocator PROPERTY INTERFACE_SYSTEM_INCLUDE_DIRECTORIES
    "${vma_SOURCE_DIR}/include")

set(shader_outputs)
foreach(shader scene.vert scene.frag)
    set(output "${CMAKE_CURRENT_BINARY_DIR}/shaders/${shader}.spv")
    add_custom_command(OUTPUT "${output}"
        COMMAND ${CMAKE_COMMAND} -E make_directory "${CMAKE_CURRENT_BINARY_DIR}/shaders"
        COMMAND "${YONDER_GLSLANG}" -V --target-env vulkan1.1
            "${CMAKE_CURRENT_SOURCE_DIR}/shaders/${shader}" -o "${output}"
        DEPENDS "shaders/${shader}" VERBATIM)
    list(APPEND shader_outputs "${output}")
endforeach()
add_custom_target(yonder_vulkan_shaders DEPENDS ${shader_outputs})
add_executable(yonder_vulkan_lab src/main.cpp src/RenderWorld.cpp src/VulkanRenderer.cpp)
add_dependencies(yonder_vulkan_lab yonder_vulkan_shaders)
target_include_directories(yonder_vulkan_lab PRIVATE src)
target_compile_definitions(yonder_vulkan_lab PRIVATE SDL_MAIN_HANDLED
    YONDER_SHADER_DIR="${CMAKE_CURRENT_BINARY_DIR}/shaders")
target_link_libraries(yonder_vulkan_lab PRIVATE Vulkan::Vulkan SDL2::SDL2 GPUOpen::VulkanMemoryAllocator)
if(APPLE)
    get_filename_component(vulkan_library_dir "${Vulkan_LIBRARY}" DIRECTORY)
    set_property(TARGET yonder_vulkan_lab APPEND PROPERTY BUILD_RPATH "${vulkan_library_dir}")
endif()
if(MSVC)
    target_compile_definitions(yonder_vulkan_lab PRIVATE NOMINMAX)
    target_compile_options(yonder_vulkan_lab PRIVATE /W4)
else()
    target_compile_options(yonder_vulkan_lab PRIVATE -Wall -Wextra -Wno-missing-field-initializers)
endif()

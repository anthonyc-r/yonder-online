include_guard(GLOBAL)
include(FetchContent)
find_package(Python3 3.9 REQUIRED COMPONENTS Interpreter)
find_program(YONDER_GLSLANG_VALIDATOR NAMES glslangValidator glslang
    HINTS "$ENV{VULKAN_SDK}/bin" DOC "GLSL compiler for the AMD FSR 2 shaders" REQUIRED)

# Upstream's build and shader permutation tool target Windows. Build only its
# public API and Vulkan backend, with reviewed portability changes applied to
# a build-local copy. The archive is immutable and verified for offline caches.
FetchContent_Declare(yonder_fsr2_source
    URL https://github.com/GPUOpen-Effects/FidelityFX-FSR2/archive/1680d1edd5c034f88ebbbb793d8b88f8842cf804.tar.gz
    URL_HASH SHA256=19df8378ea882d437a6d61eeaa1c50b7e091fe409dd3029be8f0d819c7a89d75
    SOURCE_SUBDIR yonder-no-upstream-build)
FetchContent_MakeAvailable(yonder_fsr2_source)
set(fsr2_source "${CMAKE_CURRENT_BINARY_DIR}/fsr2/source")
set(fsr2_generated "${CMAKE_CURRENT_BINARY_DIR}/fsr2/generated")
execute_process(COMMAND "${Python3_EXECUTABLE}" "${CMAKE_CURRENT_LIST_DIR}/../scripts/prepare_fsr2.py"
    "${yonder_fsr2_source_SOURCE_DIR}/src/ffx-fsr2-api" "${fsr2_source}"
    RESULT_VARIABLE fsr2_prepare_result)
if(NOT fsr2_prepare_result EQUAL 0)
    message(FATAL_ERROR "Unable to prepare the FSR 2 Vulkan backend")
endif()
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
    "${CMAKE_CURRENT_LIST_DIR}/../scripts/prepare_fsr2.py")
file(GLOB fsr2_shader_sources CONFIGURE_DEPENDS "${fsr2_source}/shaders/*")
set(fsr2_validation_args)
if(YONDER_SPIRV_VAL)
    set(fsr2_validation_args --validator "${YONDER_SPIRV_VAL}")
endif()
add_custom_command(OUTPUT "${fsr2_generated}/Fsr2Shaders.cpp"
    COMMAND "${Python3_EXECUTABLE}" "${CMAKE_CURRENT_LIST_DIR}/../scripts/compile_fsr2.py"
        --compiler "${YONDER_GLSLANG_VALIDATOR}" --source "${fsr2_source}"
        --output "${fsr2_generated}" ${fsr2_validation_args}
    DEPENDS ${fsr2_shader_sources} "${CMAKE_CURRENT_LIST_DIR}/../scripts/compile_fsr2.py"
    COMMENT "Compile AMD FSR 2.2.1 portable Vulkan shaders" VERBATIM)
add_library(yonder_fsr2 STATIC
    "${fsr2_source}/ffx_fsr2.cpp" "${fsr2_source}/ffx_assert.cpp"
    "${fsr2_source}/vk/ffx_fsr2_vk.cpp" "${fsr2_generated}/Fsr2Shaders.cpp")
target_include_directories(yonder_fsr2 SYSTEM PUBLIC "${fsr2_source}")
# In this pinned SDK, FFX_GCC only makes FFX_API empty instead of dllexport;
# it selects no compiler intrinsics. Apply it on MSVC too because this is a
# static library, and propagate it to consumers of the public API headers.
target_compile_definitions(yonder_fsr2 PUBLIC FFX_GCC)
target_link_libraries(yonder_fsr2 PUBLIC Vulkan::Vulkan)
install(FILES "${yonder_fsr2_source_SOURCE_DIR}/LICENSE.txt"
    DESTINATION licenses RENAME FidelityFX-FSR2.txt COMPONENT Runtime)

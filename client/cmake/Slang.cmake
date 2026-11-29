include_guard(GLOBAL)
# Use the same compiler on developer machines and packaging runners. An explicit
# YONDER_SLANGC supports SDK/offline installations without fetching anything.
set(YONDER_SLANG_VERSION "2026.17.1")
set(YONDER_SLANGC "" CACHE FILEPATH "Path to slangc (empty downloads the pinned release)")
if(NOT YONDER_SLANGC)
    if(CMAKE_HOST_SYSTEM_NAME STREQUAL "Darwin")
        if(CMAKE_HOST_SYSTEM_PROCESSOR MATCHES "arm64|aarch64")
            set(slang_platform macos-aarch64)
            set(slang_hash 20577fd1e09b82dfe23e6b1765825fac5d13a41c4e98066963a102932cde4efc)
        else()
            set(slang_platform macos-x86_64)
            set(slang_hash 0ea622ed274fdc847d566873a63d724393100742c0b47d437a0a99550858f937)
        endif()
    elseif(CMAKE_HOST_SYSTEM_NAME STREQUAL "Linux" AND CMAKE_HOST_SYSTEM_PROCESSOR MATCHES "x86_64|AMD64")
        set(slang_platform linux-x86_64-glibc-2.27)
        set(slang_hash 1f9c838631d2e77be6f3db7921aba364b0f2443e36bcbf1de8d1b841309b5224)
    elseif(CMAKE_HOST_SYSTEM_NAME STREQUAL "Windows" AND CMAKE_HOST_SYSTEM_PROCESSOR MATCHES "x86_64|AMD64")
        set(slang_platform windows-x86_64)
        set(slang_hash a41896cba523ecfecaf67d18bdb7767349112a45540ac0b88e8ce48e10ce239f)
    else()
        message(FATAL_ERROR "Set YONDER_SLANGC to a native Slang compiler for ${CMAKE_HOST_SYSTEM_NAME}/${CMAKE_HOST_SYSTEM_PROCESSOR}")
    endif()
    include(FetchContent)
    FetchContent_Declare(yonder_slang
        URL "https://github.com/shader-slang/slang/releases/download/v${YONDER_SLANG_VERSION}/slang-${YONDER_SLANG_VERSION}-${slang_platform}.zip"
        URL_HASH "SHA256=${slang_hash}")
    FetchContent_MakeAvailable(yonder_slang)
    find_program(slang_compiler NAMES slangc PATHS "${yonder_slang_SOURCE_DIR}/bin" NO_DEFAULT_PATH NO_CACHE REQUIRED)
    set(YONDER_SLANGC "${slang_compiler}")
endif()
execute_process(COMMAND "${YONDER_SLANGC}" -version OUTPUT_VARIABLE slang_version
    ERROR_VARIABLE slang_error RESULT_VARIABLE slang_result OUTPUT_STRIP_TRAILING_WHITESPACE)
if(NOT slang_result EQUAL 0)
    message(FATAL_ERROR "Cannot run Slang compiler ${YONDER_SLANGC}: ${slang_error}")
endif()
if(NOT slang_version)
    string(STRIP "${slang_error}" slang_version)
endif()
message(STATUS "Slang ${slang_version}: ${YONDER_SLANGC}")

find_program(YONDER_SPIRV_VAL NAMES spirv-val HINTS "$ENV{VULKAN_SDK}/bin"
    "${CMAKE_CURRENT_LIST_DIR}/../../tools/vulkan/validation/spirv-tools/1.4.357.0/bin")

# Each source imports real modules. Depending on the complete module library is
# conservative and portable across Make/Ninja/Visual Studio, including clean builds.
function(yonder_compile_shader source entry output_name profile)
    file(GLOB shader_modules CONFIGURE_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/${YONDER_SHADER_SOURCE_DIR}/*.slang")
    set(output "${CMAKE_CURRENT_BINARY_DIR}/shaders/${output_name}.spv")
    set(reflection "${CMAKE_CURRENT_BINARY_DIR}/shaders/${output_name}.json")
    set(validation_command)
    if(YONDER_SPIRV_VAL)
        if(profile STREQUAL "spirv_1_3")
            set(validation_env vulkan1.1)
        else()
            set(validation_env vulkan1.2)
        endif()
        set(validation_command COMMAND "${YONDER_SPIRV_VAL}" --target-env "${validation_env}" "${output}")
    endif()
    add_custom_command(OUTPUT "${output}" "${reflection}"
        COMMAND ${CMAKE_COMMAND} -E make_directory "${CMAKE_CURRENT_BINARY_DIR}/shaders"
        COMMAND "${YONDER_SLANGC}" "${CMAKE_CURRENT_SOURCE_DIR}/${YONDER_SHADER_SOURCE_DIR}/${source}.slang"
            -entry "${entry}" -target spirv -profile "${profile}" -emit-spirv-directly
            -matrix-layout-column-major -O2 -warnings-as-errors all
            -reflection-json "${reflection}" -o "${output}"
        ${validation_command}
        DEPENDS ${shader_modules} "${YONDER_SLANGC}" "${CMAKE_CURRENT_FUNCTION_LIST_FILE}"
        COMMENT "Slang ${output_name} (${entry})" VERBATIM)
    set(shader_outputs ${shader_outputs} "${output}" PARENT_SCOPE)
    set(shader_reflections ${shader_reflections} "${reflection}" PARENT_SCOPE)
endfunction()

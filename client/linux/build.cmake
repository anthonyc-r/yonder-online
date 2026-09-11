# Record exact plugin paths, including their unversioned dlopen names.
set(_linux_plugins "")
set(_linux_plugin_config "")
foreach(_plugin IN ITEMS RenderSystem_GL3Plus Codec_STBI Plugin_ParticleFX
        Plugin_OctreeSceneManager Plugin_DotScene)
    if(NOT TARGET ${_plugin})
        message(FATAL_ERROR "Linux client requires ${_plugin}")
    endif()
    list(APPEND _linux_plugins "$<TARGET_LINKER_FILE:${_plugin}>")
    string(APPEND _linux_plugin_config "Plugin=${_plugin}\n")
endforeach()
file(GENERATE OUTPUT "${CMAKE_BINARY_DIR}/linux-package-$<CONFIG>.cmake" CONTENT
    "set(YONDER_EXECUTABLE [==[$<TARGET_FILE:yonder_client>]==])\nset(YONDER_PLUGINS [==[${_linux_plugins}]==])\n")
file(GENERATE OUTPUT "${CMAKE_BINARY_DIR}/linux-plugins.cfg" CONTENT
    "PluginFolder=./lib\n${_linux_plugin_config}")
file(GENERATE OUTPUT "${CMAKE_BINARY_DIR}/bin/plugins.cfg" CONTENT
    "PluginFolder=$<TARGET_FILE_DIR:RenderSystem_GL3Plus>\n${_linux_plugin_config}")

# Development builds use the same resource layout as the downloadable package.
add_custom_command(TARGET yonder_client POST_BUILD
    COMMAND "${CMAKE_COMMAND}" -E copy_if_different
        "${CMAKE_CURRENT_SOURCE_DIR}/linux/resources.cfg"
        "$<TARGET_FILE_DIR:yonder_client>/resources.cfg"
    COMMAND "${CMAKE_COMMAND}" -E copy_if_different
        "${CMAKE_CURRENT_SOURCE_DIR}/macos/Yonder.png"
        "$<TARGET_FILE_DIR:yonder_client>/Yonder.png"
    COMMAND "${CMAKE_COMMAND}" -E copy_directory
        "${CMAKE_CURRENT_SOURCE_DIR}/assets" "$<TARGET_FILE_DIR:yonder_client>/assets"
    COMMAND "${CMAKE_COMMAND}" -E copy_directory
        "${ogre_SOURCE_DIR}/Media/Main" "$<TARGET_FILE_DIR:yonder_client>/Media/Main"
    COMMAND "${CMAKE_COMMAND}" -E copy_directory
        "${ogre_SOURCE_DIR}/Media/RTShaderLib" "$<TARGET_FILE_DIR:yonder_client>/Media/RTShaderLib"
)

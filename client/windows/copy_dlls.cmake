# Copy every .dll from SRC into DST. Used at POST_BUILD so Ogre plugins (loaded
# by name from plugins.cfg, not linked) sit next to Yonder.exe.
if(NOT IS_DIRECTORY "${SRC}")
    message(FATAL_ERROR "copy_dlls: SRC is not a directory: ${SRC}")
endif()
if(NOT IS_DIRECTORY "${DST}")
    message(FATAL_ERROR "copy_dlls: DST is not a directory: ${DST}")
endif()
file(GLOB _dlls "${SRC}/*.dll")
foreach(_dll ${_dlls})
    execute_process(COMMAND "${CMAKE_COMMAND}" -E copy_if_different "${_dll}" "${DST}")
endforeach()

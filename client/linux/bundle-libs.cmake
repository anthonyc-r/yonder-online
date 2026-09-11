cmake_minimum_required(VERSION 3.16)
include("${MANIFEST}")

# Resolve linked libraries AND plugins loaded by name at runtime. Keep the host's
# C/C++ runtimes and X11/graphics driver stack; bundle the remaining closure.
# Newer Mesa can require newer libstdc++ and Xlib's thread-safe initialization.
file(GET_RUNTIME_DEPENDENCIES
    EXECUTABLES "${YONDER_EXECUTABLE}"
    LIBRARIES ${YONDER_PLUGINS}
    RESOLVED_DEPENDENCIES_VAR _resolved
    UNRESOLVED_DEPENDENCIES_VAR _unresolved
    PRE_EXCLUDE_REGEXES
        "^ld-linux.*" "^lib(c|m|pthread|dl|rt|resolv|util|anl)\\.so.*"
        "^lib(stdc\\+\\+|gcc_s)\\.so.*"
        "^lib(X.*|xcb.*)\\.so.*"
        "^lib(GL|EGL|OpenGL|GLX|GLdispatch|glapi|drm|gbm|vulkan|nvidia).*"
)
if(_unresolved)
    message(FATAL_ERROR "Unresolved Linux package libraries: ${_unresolved}")
endif()
file(COPY ${YONDER_PLUGINS} ${_resolved}
    DESTINATION "${STAGE}/lib" FOLLOW_SYMLINK_CHAIN)
string(REPLACE ";" "\n" _library_list "${_resolved}")
file(WRITE "${LIBRARY_LIST}" "${_library_list}\n")
file(COPY "${YONDER_EXECUTABLE}" DESTINATION "${STAGE}")
get_filename_component(_exe_name "${YONDER_EXECUTABLE}" NAME)
file(RENAME "${STAGE}/${_exe_name}" "${STAGE}/Yonder")

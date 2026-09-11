Yonder for Linux (x86-64)

Extract the whole archive, then run ./Yonder-linux/Yonder, or open Yonder from
your file manager. The login screen connects to the public server.
To choose a server: ./Yonder-linux/Yonder HOST PORT

Requires Ubuntu 22.04 or newer (glibc 2.35+), an X11 desktop or XWayland,
and working OpenGL 3.3 graphics drivers. Other distributions are not yet tested.
Ogre, SDL2 and their supporting libraries are included. Graphics drivers and
the system C/C++ runtimes are provided by your Linux installation.

Settings and logs are stored in ~/.yonder. The package can be moved freely,
including to a path containing spaces, and does not need to be writable.

Diagnostics: ./Yonder-linux/Yonder --smoke-test
This opens the login screen, renders five frames and exits without logging in.

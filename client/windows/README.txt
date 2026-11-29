Yonder Vulkan client

Extract the entire archive and run Yonder.exe. Keep SDL2.dll, the VC++ runtime
DLLs, assets and shaders beside the executable. Requires 64-bit Windows and a
Vulkan 1.2 graphics driver with timeline semaphores and indirect first-instance
support. Install a current Vulkan driver from your GPU vendor.

The client connects to the public server by default. To use a local server:
Yonder.exe 127.0.0.1 4000

Offline rendering check: Yonder.exe --demo --frames 120
For development validation, install the Vulkan SDK and add --validation.

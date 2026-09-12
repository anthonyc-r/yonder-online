Yonder Vulkan client

Run ./Yonder from an extracted folder. Requires Ubuntu 24.04 or newer,
an X11 desktop or XWayland, and a Vulkan 1.2 driver with timeline semaphores.
Keep assets, shaders and lib beside Yonder. Install your GPU vendor's Vulkan
driver (Mesa Vulkan drivers for supported AMD/Intel devices).

The client connects to the public server by default. To use a local server:
./Yonder 127.0.0.1 4000

Offline rendering check: ./Yonder --demo --frames 120

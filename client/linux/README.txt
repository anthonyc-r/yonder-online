Yonder Vulkan client

Run ./Yonder from an extracted folder. Requires Ubuntu 24.04 or newer,
an X11 desktop or XWayland, and a Vulkan 1.2 driver with timeline semaphores.
Keep assets, shaders and lib beside Yonder. Install your GPU vendor's Vulkan
driver (Mesa Vulkan drivers for supported AMD/Intel devices).

On a minimal Ubuntu installation, install the host X11 and Vulkan libraries:
sudo apt-get install libvulkan1 libx11-6 libxext6 libxrandr2 libxcursor1 libxi6 libxinerama1
The package uses these system libraries rather than bundling the graphics stack.
The optional X11 screensaver extension library (libXss) is included with SDL.

The client connects to the public server by default. To use a local server:
./Yonder 127.0.0.1 4000

Offline rendering check: ./Yonder --demo --frames 120

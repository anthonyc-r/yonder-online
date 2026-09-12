# Yonder Vulkan lab

An **offline, standalone experiment**, independent of the game client and server.
This is the original minimal Vulkan baseline. The playable client now uses the
custom renderer described in [the client guide](../README-vulkan.md).

The scene contains 81 terrain patches and 20,000 deterministic tree proxies.
Each patch uses one reusable 33 × 33 grid, displaced in the vertex shader from
a page of height samples in a storage buffer. Trees share one indexed mesh and
one instanced draw. Terrain uses another instanced draw. Depth testing, directional
lighting and distance fog make the result navigable. Resize, HiDPI drawables,
minimization, two frames in flight and optional GPU screenshot readback are handled.

`WorldModel` owns double-precision world positions and stable object IDs.
`extract()` reads it and produces a compact `RenderWorld` snapshot with
camera-relative floats, visible instances and a camera matrix. `VulkanRenderer`
reads only that snapshot after its initial resident asset upload. There are no
scene-graph dependencies, network calls or simulation writes in this path.

## Build

Requires CMake 3.24+, C++17, SDL2, Vulkan headers/loader, a Vulkan 1.2 driver
(MoltenVK on macOS) and `glslangValidator` or `glslang`. CMake fetches VMA 3.3.0
for allocation. First configuration needs network access for VMA. Use an installed Vulkan SDK, or equivalent system packages.

```sh
cmake -S client/vulkan -B client/build-vulkan -DCMAKE_BUILD_TYPE=Release
cmake --build client/build-vulkan --config Release -j 6
ctest --test-dir client/build-vulkan -C Release --output-on-failure
./client/build-vulkan/yonder_vulkan_lab
```

If SDL2 was built for the existing client, add
`-DCMAKE_PREFIX_PATH="$PWD/client/build/sdl2-install"` to configuration. SDK installs
can require their environment setup script to expose `VULKAN_SDK`, the loader,
MoltenVK ICD and validation layer. Windows multi-configuration generators place
the executable under `client/build-vulkan/Release/`; put SDL2's DLL beside it or
on `PATH`. Windows and Linux runtime testing remains outstanding.

For the local Mac toolchain prepared during this experiment:

```sh
cmake -S client/vulkan -B client/build-vulkan -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_PREFIX_PATH="$PWD/client/build/sdl2-install" \
  -DVulkan_INCLUDE_DIR="$PWD/tools/vulkan/MoltenVK/MoltenVK/include" \
  -DVulkan_LIBRARY="$PWD/tools/vulkan/validation/vulkan-loader/1.4.357.0/lib/libvulkan.dylib" \
  -DYONDER_GLSLANG="$PWD/tools/vulkan/glslang-build/StandAlone/glslang"
./client/vulkan/run.sh
```

`tools/` is ignored local tooling, not distributed with the source. For a fresh
checkout use a Vulkan SDK instead of those local paths. `run.sh` rebuilds and
uses the configured loader; on this Mac it also locates the local MoltenVK ICD
and validation layer. Explicit environment overrides are respected.

WASD flies, Q/E lowers/raises the camera, Shift increases speed, right-drag looks
around, and Escape exits. The title shows submitted FPS and visible/candidate
counts. The fixture has finite terrain boundaries; flying beyond them does not
stream a new region.

## Checks

```sh
./client/vulkan/run.sh --frames 120 --resize-test --validation \
  --screenshot "$PWD/client/build-vulkan/forest.bmp"
./client/vulkan/run.sh --trees 100000 --frames 300 --orbit --validation
```

`--validation` requires `VK_LAYER_KHRONOS_validation`; it fails clearly if absent.
For synchronization validation with current layers, set `VK_LAYER_VALIDATE_SYNC=1`.
The normal path uses the Vulkan loader so layers can intercept calls. Linking
directly to MoltenVK and passing `--vulkan-library /path/libMoltenVK.dylib` is also
possible, but bypasses loader-provided validation layers.

The final-frame screenshot is a BMP read back from the swapchain, with explicit
image transitions and transfer-to-host synchronization. It needs transfer-source
support from the surface. Automated capture requires a nonzero `--frames` value.
CPU extraction and draw/present timings are printed at exit. Presentation uses
FIFO; these figures include pacing and are **not GPU throughput measurements**.

Verified locally on 2026-09-11: Intel macOS, AMD Radeon Pro 5700 XT, MoltenVK 1.4.2,
Vulkan loader/Khronos layers 1.4.357.0. The 20,000-tree fixture completed 120 frames
with two resizes and capture; 100,000 candidates completed a 300-frame rotating
camera run; zero trees completed a 90-frame terrain-only resize/capture run.
All three ran with synchronization validation and zero validation errors.
The larger run averaged about 59 presented FPS at FIFO pacing, with about
2.2 ms CPU extraction per frame; this does not establish a production capacity
or a comparison against the production renderer. Both captures were visually inspected. CPU checks
also passed in the standalone SDK-free configuration.

The independent CPU checks cover centimetre precision at large coordinates,
translation invariance, all frustum planes, deterministic instances, matching
terrain edges, page IDs and mesh index bounds. Run them without a GPU SDK:

```sh
cmake -S client/vulkan -B client/build-vulkan-cpu -DYONDER_VULKAN_CPU_ONLY=ON
cmake --build client/build-vulkan-cpu
ctest --test-dir client/build-vulkan-cpu --output-on-failure
```

## Lab boundaries and original roadmap

The authoritative game still lives on the Erlang server. This lab deliberately
has a local visual fixture. Its 32-tile/128-metre patches match today's protocol
chunk size and 4-metre tiles; the proposed 64-tile chunk size does not require a
protocol migration to start experimenting. Double precision here cannot recover
precision already lost in the current float player protocol; integration must
define region/local coordinates or change that wire representation explicitly.

The GPU floor for this slice is Vulkan 1.2, a graphics+compute+present queue,
vertex storage buffers and instancing. Only features actually used are enabled.
Timeline semaphores, descriptor indexing and multi-draw indirect support are
reported, not assumed. MoltenVK's portability enumeration and device subset
extensions are enabled when advertised. Fixed descriptor bindings work without
bindless materials. Sparse resources and mesh shaders are not dependencies.

The original roadmap below describes work beyond this frozen lab. Many of these
features now exist in the production client; consult its guide for current status.

1. Feed a renderer-independent client world model from existing protocol messages;
   import the existing glTF-derived YMS assets using renderer-independent types. Add textures,
   material tables, skeletal animation and game UI/input integration.
2. Async chunk preparation, staging uploads, residency budgets and coarse parent
   fallback. This fixture uploads everything at startup into VMA-managed mapped
   allocations; it has **no asynchronous streaming or upload queue yet**.
3. Persistent GPU instance storage, compute visibility and indirect draw lists.
   Current visibility scans candidates on the CPU and rewrites visible instances
   each frame; it is the comparison baseline for that work.
4. Terrain hierarchy and LOD, then HZB, tree impostors/HLOD and independent shadow
   visibility. Current terrain is uniform resolution and trees are single-LOD
   proxies. HZB ordering must distinguish previous-frame visibility from a current
   depth prepass and handle camera motion conservatively.
5. Page-pool eviction, dirty-region edits and hierarchy regeneration, then virtual
   texturing and visual clutter if profiling calls for them. The height page
   indices used now establish a layout but do not implement residency or eviction.

Introduce the render graph when the next dependent passes arrive; this slice
has one opaque pass with synchronization kept in the renderer. Resize/shutdown
use device-idle waits, while normal frames use fences and semaphores. Static
buffers are host-visible for simplicity; production discrete-GPU assets should
use device-local storage and a staging path.

References: [MoltenVK portability setup](https://github.com/KhronosGroup/MoltenVK),
[Khronos present-semaphore lifetime guidance](https://docs.vulkan.org/guide/latest/swapchain_semaphore_reuse.html).

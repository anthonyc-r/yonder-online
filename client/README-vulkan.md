# Custom Vulkan client

Requires CMake 3.24+, a C++17 compiler, Git, Vulkan headers/loader, and glslang.
Use a recent Vulkan SDK on macOS/Windows. On Ubuntu 24.04 run
`sudo ./client/linux/install-deps.sh`. CMake fetches GLM, VMA, Dear ImGui, stb
and SDL2 (unless a local SDL2 installation is available).

```sh
cmake -S client -B client/build -DCMAKE_BUILD_TYPE=Release
cmake --build client/build -j
./client/run.sh
```

`VULKAN_SDK` should identify your SDK installation. Set `Vulkan_LIBRARY`,
`Vulkan_INCLUDE_DIR`, or `YONDER_GLSLANG` as CMake cache arguments when needed.
On macOS the loader must find the MoltenVK ICD; the SDK environment normally
sets this up. `client/run.sh` also detects this repository's ignored development
SDK under `tools/vulkan` when present. Direct macOS development launches also
use the loader and MoltenVK ICD discovered at CMake configuration time, while
respecting explicit Vulkan driver environment variables.

`client/build` is the default build directory, including when upgrading an old
Ogre build. `./client/run.sh` configures and rebuilds it before launching;
`./client/build/bin/yonder_client` launches the resulting executable directly.

## Device baseline

Vulkan 1.2, timeline semaphores, indirect first-instance support, a
graphics/compute/presentation queue, linearly filtered sampled depth attachments,
and R32F/RGBA16F storage/sampled images. Device limits are checked before allocating scene
buffers. MoltenVK portability enumeration/subset are enabled when advertised.
Shadow comparison samplers are immutable. Geometry/tessellation/mesh shaders,
sparse residency and ray tracing are not required. The renderer uses explicit
buffer/image synchronization and VMA allocations. There is one rendering path;
material descriptors are intentionally ordinary bounded sets.

## Checks

```sh
ctest --test-dir client/build --output-on-failure
YONDER_SETTINGS_DIR=/tmp/yonder-render-check ./client/run.sh --demo --validation \
  --frames 180 --resize-test --screenshot /tmp/yonder.bmp
```

The non-graphical suite covers protocol, networking/replay, inventory drag,
movement, geometry, every YMS asset, skeletons, stream epochs, terrain edits,
bounded terrain page preparation and picking. Two additional executables require a display,
Vulkan runtime and `VK_LAYER_KHRONOS_validation`:

```sh
client/build/bin/yonder_gpu_test
client/build/bin/yonder_client_integration_test
```

On macOS pass the loader dylib path as the first argument. Set `VK_DRIVER_FILES`
to the MoltenVK ICD and `VK_LAYER_PATH` to the SDK validation layer directory
when these are not already configured. `VK_LAYER_VALIDATE_SYNC=1` enables
synchronization validation. The integration fixture uses loopback TCP and an
isolated temporary settings directory; no public server/account is involved.
The GPU fixture checks compute visibility against CPU reference geometry and
exercises camera translation millions of metres from the origin, anchor rebasing,
empty scenes and a terrain edit that uploads exactly four bytes. It also checks
static uploads, camera rotation, shadow-cache invalidation, immediate occlusion
reveal, alpha holes, odd window sizes and pixel equality against uncached rendering. Set
`YONDER_TEST_CAPTURES=/tmp/yonder-weather` on the integration executable to also
capture rain and night scenes with a burning campfire.

`--demo` is an offline gameplay/rendering fixture; WASD and mouse look work.
`--frames N` limits a run and reports GPU visibility (from a completed frame),
indirect batch count and validation errors. `--screenshot` writes a BMP on the
last frame. `YONDER_SETTINGS_DIR` isolates all client settings and HUD layout.

## Packaging

Use `client/macos/package.sh`, `client/windows/package.ps1`, or
`client/linux/package.sh`. `YONDER_BUILD_DIR` chooses the build directory.
macOS additionally accepts `YONDER_MOLTENVK_LIBRARY` for the MoltenVK dylib;
the package copies its dependency closure, rewrites install names, writes a
relative ICD manifest and ad-hoc signs the bundle. Runtime shaders and assets
are located relative to the executable, independently of the working directory.

Terrain uses one reusable grid and 512 recyclable height/material pages. A page
contains 33 by 33 heights and 34 by 34 tile material/hole masks, including a one-tile neighbor border. The vertex shader
displaces the grid and derives normals; six material textures share one array. Neighboring materials blend through an irregular texture-weighted transition across tile and chunk boundaries; uniform areas use one texture sample.
Edits compare page words and stage only changed spans. A coarse quadtree node
remains visible until its replacement grid and page are resident.

The active client uses SDL2, Vulkan and Dear ImGui throughout. It includes GPU
instance culling and tree LOD, separate visibility for three shadow cascades,
skinned YMS models, normal/ORM materials, procedural sky/clouds/stars, rain,
water, fuelled lights and flames. Gameplay uses the existing protocol and
networking, with terrain edits, construction, mining, picking, inventory,
menus, movement prediction and reconnect handling attached to the new renderer.

Trees and stumps appear once their meshes are ready, without loading cubes.
Hover selection uses a two-pixel teal silhouette from the visible object mask;
the interior stays unchanged, including for terrain and edge targets. The mask
shares the world draw's depth test and alpha cutouts, then a screen-space pass
draws its boundary before the UI. No extra tree geometry pass is needed.

## Performance path

Tree instances persist on the GPU; camera movement and hover highlighting only
update frame constants. Each terrain chunk owns an independent immutable scenery
page. Streaming rebuilds only affected pages, which occupy reusable GPU ranges;
unchanged pages retain their instances and occlusion history. Buffer growth copies
existing records on the GPU and retires the old allocation after its frame completes.
Origin rebases update the resident records. GPU compute selects LOD and visibility, then bins each material's
instances by distance for near-to-far indirect drawing. Multi-draw indirect submits
the eight bins together where supported; the same commands can be submitted
individually without a separate rendering implementation.

Visibility uses two phases. Previously visible opaque objects are shaded at the
current camera position; a compute pass builds a conservative maximum-depth
pyramid. Every candidate is then checked against that current depth, and newly
revealed objects are drawn in the same frame. Transparency follows afterward.
History only chooses the early set: it cannot permanently hide a newly visible
object. The pyramid preserves holes and odd-sized image edges.

Three 2048² shadow cascades cache static trees. Moving objects and edited terrain
are overlaid each frame. A scenery change refreshes only cascades whose light
frustum intersects the old or new page bounds. Movement beyond a guarded cascade
cell and quantized sun movement also refresh the affected cache. The guarded
projection covers camera movement inside each cell. Filtering uses a separable
3×3 tent reconstructed with four hardware bilinear comparison samples.

Trees retain mesh LODs near the camera and use camera-facing cards beyond 220 m,
with alpha-coverage-preserving mipmaps. Shadow LOD is selected independently.
Normal/ORM calculations are skipped when those maps are absent.

The current pine set comes from `tree_lods-4`, normalized to 15 m: the sculpted LOD0 has 55,336
triangles, LOD1 9,898 and LOD2 4,905. LOD0 is limited to 24 m. The distant card is baked from LOD0. This set
updates geometry and normals; it retains the previous 1024×1024 bark and leaf
textures. Reimport all levels and the matching billboard with:

```sh
python3 client/scripts/import_tree_lods.py /path/to/tree_lods-4 client/assets --billboard --gnarled-trunks
```

All tree LODs use the same trunk origin for GPU distance selection. Complementary
screen-space dithering overlaps each boundary by 0.75–4 m. Replacement scenery
pages remain resident until the complete LOD set is ready. The lower trunk has
baked flutes, knots and height-map-driven bark plates, with a restrained root
flare. Cut faces use filtered procedural growth rings in cap-local coordinates.

Forest atmosphere is integrated with 24 shadow-map samples per quarter-resolution
pixel in a compute pass, then depth-aware upsampled and composited. It reuses the
cached cascades; it requires no ray-tracing or mesh-shader extensions. Nearby
grass, fern, broadleaf, flower and mushroom clusters use shared meshes, varied greens/browns and bright accents, GPU wind, GPU culling and
a 42 m dithered distance cutoff. Their immutable pages rebuild only with terrain;
they receive shadows but do not add shadow casters. Ground materials gain filtered
nearby grain and normal variation. Water uses analytic wave normals, sky reflections,
opaque-depth absorption and animated shoreline foam, reusing the depth pyramid.
Bark, ordinary objects, terrain and transparency use specialized pipelines from one fragment shader. Near bark and canopy are separate batches so leaf pixels never pay for parallax loops.
`YONDER_NO_ATMOSPHERE=1` and `YONDER_NO_BARK_RELIEF=1` isolate their costs.

Press **F3** for CPU update/extraction/render preparation times, GPU pass timings,
uploaded bytes, rebuilt instance counts, shadow refreshes and submitted geometry.
Timing and visibility results come from completed frames, without a GPU readback
stall. Normal presentation is synchronized to the display. For profiling, set
`YONDER_UNCAPPED=1` to select immediate/mailbox presentation when available.

```sh
YONDER_UNCAPPED=1 client/build/bin/yonder_render_perf 100000
```

Use `YONDER_PERF_STUMP=1`, `YONDER_PERF_BARK=1`, or `YONDER_PERF_BIOME=1` for close-up cut wood, trunk, or terrain/shoreline captures.
Set `YONDER_PERF_HIGHLIGHT=1` to include a nearby tree's outline in the benchmark.

On macOS, the benchmark's second argument is the Vulkan loader dylib path; use the
same `VK_DRIVER_FILES` environment as the GPU test. The fixture creates 100,000
trees and 64 terrain chunks, warms up for 80 frames, then measures 120 frames
while translating and rotating the camera. It reports actual framebuffer size,
median/p95 frame time, CPU extraction, uploads and GPU pass timing. Optional
`YONDER_PERF_CAPTURE=/absolute/path/forest.bmp` captures outside the timed interval.
`YONDER_NO_OCCLUSION=1` and `YONDER_NO_SHADOW_CACHE=1` support controlled comparisons;
`YONDER_VALIDATE=1` enables validation. `YONDER_PERF_STREAMING=1` withholds the last
25,600 trees, sorts them by chunk, and delivers 128 per frame throughout the run.
This measures ongoing loading instead of only the settled scene. Use
`YONDER_PERF_STREAMING=cold` to deliver all trees from an empty scene, 512 per
frame with nearby chunks first, and include the first frame onward in the timing results.

That streaming fixture exposed a global invalidation bug missed by the original
warm-cache benchmark. At 100,000 trees and 2560×1600 on the development Radeon Pro
5700 XT, replacing the global snapshot with independent pages reduced average CPU
updates/extraction from 46.09 ms to 0.95 ms and per-frame uploads from 53.22 MB to
1.07 MB. Median frame time fell from 109.66 ms to 11.89 ms; p95 fell from 139.38 ms
to 17.05 ms. These figures include tree delivery throughout the measurement window.
The empty-scene streaming run measured 10.96 ms median / 16.81 ms p95, including
initial buffer allocation and growth, with zero synchronization validation errors
in a separate validation run.
The GPU regression also checks two in-flight frames, partial uploads, page removal,
slot reuse, buffer growth, preserved visibility history and localized shadow updates.

On the development Radeon Pro 5700 XT via MoltenVK at 2560×1600, the saved initial
implementation measured 109.97 ms median / 117.23 ms p95 in this fixture. Before the forest material/atmosphere additions, the
paged implementation measured 11.56 ms median / 16.74 ms p95 in the
settled uncapped run, with approximately 0.032 ms CPU extraction and 768 uploaded
bytes per steady-state frame. Average GPU passes totaled about 9.6 ms. These are fixture measurements,
not a guarantee for all live-server scenes; the frame-time tail still matters when
spending the recovered budget on additional detail and effects.

Terrain quadtree selection still runs on the CPU. Forest HLOD, GPU terrain
hierarchy traversal, virtual textures and HDR postprocessing remain later stages.
Historical Ogre graphical fixtures live under `tests/legacy-ogre`; the current checks do not establish full visual parity.

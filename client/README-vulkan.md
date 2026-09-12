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

`client/build` is the default build directory. For a clean migration from a
previous renderer, remove the old generated build directory before configuring. `./client/run.sh` configures and rebuilds it before launching;
`./client/build/bin/yonder_client` launches the resulting executable directly.

## Device baseline

Vulkan 1.2, timeline semaphores, indirect first-instance support, a
graphics/compute/presentation queue, transfer-source swapchain images, linearly filtered sampled depth attachments,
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

The manually dispatched **Package Linux client** and **Package Windows client**
actions build the production client, explicitly enable the regression suite and
fail if no CTest tests are discovered. Only fetched dependency directories are
cached; executables, shader outputs and the top-level CMake cache are rebuilt.
Linux builds on Ubuntu 24.04, runs Vulkan validation under Xvfb/Mesa, and checks
the relocated archive both on the runner and in a clean Ubuntu runtime container.
Windows builds x64 with Visual Studio 2022 and the Vulkan SDK. CI also installs
the standalone Vulkan runtime for non-graphical startup checks; the SDK does not
replace a GPU driver ([SDK requirements](https://vulkan.lunarg.com/doc/view/latest/windows/getting_started.html)).
The action checks the extracted
archive's assets/SPIR-V, and runs `--help` without build/SDK directories on PATH.
This Windows check verifies startup dependencies without opening a GPU window;
run `Yonder.exe --demo --validation --frames 180 --resize-test` on a Windows
Vulkan host for graphical qualification. The loopback graphical integration test
currently uses POSIX sockets and is built only on Linux/macOS.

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
Hover outlines are limited to tiles and tile borders while a shovel, mallet or
metal hammer is equipped in the main hand. Objects retain picking, labels and
context actions without an outline. The two-pixel teal boundary uses a depth-tested
selection mask and a screen-space pass; the selected tile interior stays unchanged.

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
current camera position; a compute pass builds a conservative minimum-depth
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
triangles, LOD1 7,648 and LOD2 3,012. LOD0 is limited to 24 m. The distant card is baked from LOD0. This set
updates geometry and normals; it retains the previous 1024×1024 bark and leaf
textures. Reimport all levels and the matching billboard with:

```sh
python3 client/scripts/import_tree_lods.py /path/to/tree_lods-4 client/assets --billboard --gnarled-trunks
```

All tree LODs use the same trunk origin for GPU distance selection. Complementary
screen-space dithering overlaps each boundary by 0.75–4 m. Replacement scenery
pages remain resident until the complete LOD set is ready. The authored trunk profile is retained; only texture-driven bark plates displace the near surface. Relief is 40% lighter than the first sculpted version, with per-tree bark tone, weathering, moss and roughness variation. No added widening, root flare or broad knots remain. Cut faces use filtered procedural growth rings in cap-local coordinates.

Forest atmosphere is integrated with 24–48 shadow-map samples per quarter-resolution
pixel in a compute pass, then depth-aware upsampled and composited. It reuses the
cached cascades; it requires no ray-tracing or mesh-shader extensions. Nearby
grass, fern, broadleaf, flower and mushroom clusters use shared meshes, varied greens/browns and bright accents, GPU wind, GPU culling and
two GPU-selected detail levels (12 m boundary) and a 42 m dithered distance cutoff. Curved indexed surfaces share continuous normals and colours; leaf, petal, cap and stalk materials use a shared normal/roughness atlas, thin-leaf transmission and GGX highlights. Wind deforms the normals along with the surface. Their immutable pages rebuild only with terrain;
they receive shadows but do not add shadow casters. Ground materials blend matched colour/normal/height/roughness arrays. An eight-step parallax ray fades out from 3–8 m and with pixel footprint; normal and roughness detail remain mip-filtered at distance. Wet shoreline soil darkens and smooths. Baked height is inferred from the existing colour textures, not measured photogrammetry. Water uses a camera-centered grid with 0.25 m nearby cells, transitioning through 0.5 m to 1 m cells with GPU wave displacement, advected ripple detail, depth-aware refraction, short screen-space reflection rays, sky fallback and animated shoreline foam. It reuses the depth pyramid and an opaque color snapshot; waves flatten into the distant skirts. Small waves continue through shallow shoreline pixels, with depth-soft coverage and animated foam; the fragment normals use the same wave attenuation as the geometry. Ripple filtering uses a continuous analytic screen footprint; screen derivatives previously exposed triangle edges in reflections. Reflections cannot recover offscreen geometry.
Bark, ordinary objects, terrain and transparency use specialized pipelines from one fragment shader. Near bark and canopy are separate batches so leaf pixels never pay for parallax loops.
`YONDER_NO_ATMOSPHERE=1` and `YONDER_NO_BARK_RELIEF=1` isolate their costs.

Bake the plant atlas and six terrain detail maps with `python3 client/scripts/bake_surface_detail.py` (Pillow).
All are shared mipmapped GPU textures; no per-frame CPU texture generation is involved. Height-ray work is confined to nearby materials; vegetation geometry remains shared across immutable chunk pages.

Mesh uploads pack vertex attributes into 52 bytes (formerly 80), retaining float positions/UVs, signed-normalized 16-bit normals, normalized 16-bit skin weights, and half-float colours. Static TRS normals avoid a general matrix inverse. The main view uses reversed floating-point depth, minimum-depth Hi-Z and matching water/fog reconstruction; orthographic shadow maps retain their conventional depth convention. Terrain alone enables early fragment depth tests; alpha-tested/dithered vegetation retains discard-compatible depth handling.
A device/driver-keyed Vulkan pipeline cache persists under the app preferences cache directory (or `YONDER_SETTINGS_DIR/cache`). This reuses MoltenVK shader conversion work across launches and resize pipeline rebuilds. Invalid/mismatched cache headers are ignored and persistence failures are nonfatal.

The renderer keeps compute culling/LOD, indirect multi-draw, conservative current-frame Hi-Z reveal, cached cascaded shadows, timeline retirement and specialized material pipelines. Enabling extensions by name alone does not guarantee faster rendering. A global near-to-far batch-order experiment showed no meaningful GPU improvement on the 100k-tree fixture and was removed. MoltenVK's [performance guidance](https://github.com/KhronosGroup/MoltenVK/blob/main/Docs/MoltenVK_Runtime_UserGuide.md#performance) specifically recommends pipeline caching and three swapchain images; both are used. The target remains Vulkan 1.2 portability without a mesh-shader or ray-tracing requirement.

Visual fixtures: `YONDER_PERF_PLANTS=1` shows all five real groundcover species; `YONDER_PERF_PLANT_KIND=0..4` moves in close. `YONDER_PERF_GROUND=1` inspects the grass/soil/sand transition, and `YONDER_PERF_WATER=1` the shoreline. `YONDER_PERF_TRACE=/absolute/path.csv` records CPU frame/prepare time and completed GPU pass timings (the latter are delayed by frame retirement).


Press **F3** for CPU update/extraction/render preparation times, GPU pass timings,
uploaded bytes, rebuilt instance counts, shadow refreshes and submitted geometry.
Timing and visibility results come from completed frames, without a GPU readback
stall. Normal presentation is synchronized to the display. For profiling, set
`YONDER_UNCAPPED=1` to select immediate/mailbox presentation when available.

```sh
YONDER_UNCAPPED=1 client/build/bin/yonder_render_perf 100000
```

Use `YONDER_PERF_STUMP=1`, `YONDER_PERF_BARK=1`, or `YONDER_PERF_BIOME=1` / `YONDER_PERF_WATER=1` for close-up cut wood, trunk, or terrain/shoreline captures.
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

With the curved plant LODs/material atlas, terrain relief, refined water and reversed
depth enabled, two final 100,000-tree runs at 2560×1600 measured 14.88/14.89 ms
median and 17.04/17.00 ms p95 on the Radeon Pro 5700 XT. CPU extraction averaged
0.032/0.034 ms, with no steady-state scenery repacking. Before this material pass,
the same fixture measured 14.03 ms median / 29.76 ms p95. Added quality costs about
0.86 ms at the median; the lower observed tail is not a guarantee of a locked 60 FPS.
Logs and captures are generated under `client/build` by the fixture commands above.

Terrain quadtree selection still runs on the CPU. Forest HLOD, GPU terrain
hierarchy traversal, virtual textures and HDR postprocessing remain later stages.
The previous renderer’s shaders, plugin configuration and graphical fixtures
have been removed. Historical benchmark records under `docs/benchmarks` retain
their original commands and results; they are not instructions for this build.
Current checks do not establish full visual parity with those fixtures.

### Night lighting and forest air

The client follows the server's 24-day lunar calendar (day 0 new, day 12 full).
Moon illumination, horizon visibility and local rain/fog control direct light,
ambient light and sky brightness together. A faint, weather-dimmed airglow floor
keeps new-moon silhouettes visible; moonlight adds a stronger phase-dependent
contribution while the moon is above the horizon. Fuelled lights still reveal
nearby detail. Rain and stars also follow available
light and weather. Low sunlight turns red-gold, and directional horizon/cloud glow
persists into twilight. Both sky bodies follow their own directions and remain
visible independently of the shadow source. The dominant sun or moon reuses the same three shadow cascades
and quarter-resolution atmosphere pass, including canopy occlusion. It uses 24
steps normally, rising to 48 toward the light where canopy shafts expose sampling
noise.

Dust density uses a fixed 13x13 tile neighbourhood with continuous radial tree
weights, excluding stumps. Open ground has thinner air, rain suppresses dust, and
two drifting density scales remain continuous across origin rebases. The two
nearest local lights illuminate the volume too. No extra particles or shadow maps
are allocated for dust or moonbeams.

For reproducible lighting captures, the render performance fixture accepts
`YONDER_PERF_HOUR` (0–24), `YONDER_PERF_MOON_DAY` (calendar day),
`YONDER_PERF_RAIN` / `YONDER_PERF_FOG` (0–255), and `YONDER_PERF_TORCH=1`.
`YONDER_PERF_YAW` / `YONDER_PERF_PITCH` override the camera angles in radians.
Combine these with `YONDER_PERF_CAPTURE=/absolute/path.bmp`.

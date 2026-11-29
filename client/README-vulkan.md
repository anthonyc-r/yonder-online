# Custom Vulkan client

### Mine materials and lighting

Mine stone and support timbers have separate shared 1024² albedo, normal/height
and occlusion/roughness maps. Metre-scaled UVs keep tall banks from stretching;
grain follows posts and crossbeams. The reproducible procedural material source
is `scripts/bake_mine_materials.py` (NumPy/Pillow). The six maps add approximately
32 MiB of GPU texture storage including mipmaps when both materials are resident.

Walls and ceilings have up to 25 cm of geometric faceting, with an 8×8 subdivision
cap per original quad. Eight recessed rim segments per edge break up entrance cuts;
the outer seam meets the terrain exactly, without a raised border of loose stones.
Entrance posts stop below their local bank and crossbeams require cover across their
whole span. Connected openings retain their three-metre clearance even where the
terrain crosses the tunnel ceiling. Relief
is mostly recessed, with at most 5 cm protrusion so the camera's near plane stays
clear at the server's 16 cm wall inset. Floor slopes and boundary vertices remain
unchanged.
Exposed rock, limestone and slate cuts use the surrounding formation's shared
maps; soil and turf blend over the upper 80 cm of the bank. World-space texture
phase and smooth rim normals join the cut to the landscape. Mineral markings
remain visible below the lip, and underground walls keep their mine material.
Near surfaces use 8–16-step parallax occlusion, fading over 5–16 m and with texture
minification. Four height probes shade cracks against the directional source and
the primary local light. GGX highlights, variable damp-stone roughness and normal
variance filtering complement the existing filtered directional/local geometry
shadows. The stone maps use interrupted bedding, fine mineral grain and sparse
fractures instead of a regular cellular crack pattern.

The sky, water, terrain relief and scenery stay active when the camera enters a
mine. Dry entrance footprints cut the global ocean grid locally, while buried
tunnels preserve water above their roofs. Underground rock and objects have no
baseline ambient glow; approximate
bounced daylight fades to zero within 6 m of nearby open-air cells. Directional
and primary local-light shadow maps provide geometric occlusion. Deep passages
require a fuelled local light. This uses the custom Vulkan/MoltenVK renderer.

The existing compute volume pass uses 48 samples concentrated near the camera
to integrate drifting dust inside up to 32 nearby sloping mine cells, with up to
eight entrance light sources. Dust has .13/m
extinction and scatters light from the two nearest lamps, using the primary
lamp's shadow map. It emits no light in darkness. Outdoor air remains unchanged
outside these cells, including when looking through a portal. The bounded frame
arrays add 1,168 bytes; Slang reflection checks their CPU/GPU layout. Set
`YONDER_NO_ATMOSPHERE=1` to disable both outdoor atmosphere and mine dust.

`YONDER_PERF_MINE=entrance|hillside|interior|dark|exit` selects reproducible scenes in
`yonder_render_perf`; use `YONDER_PERF_CAPTURE=/absolute/path.bmp` to capture them.
`hillside` looks into a level opening in a steep rock face; `entrance` looks down
a descending approach. `YONDER_PERF_MINE_MATERIAL=rock|limestone|slate|dirt` changes
the surrounding terrain for material-join checks.
The interior uses the normal carried-light path; dark has no light, and exit
looks up the approach toward a shoreline. GPU regressions cover repeating mine
UVs, relief distance fade, underground specular response, zero-light blackness,
local-light dust and the portal daylight cutoff. World-state checks cover
materials, UV bases, bounded physical relief, picking and outdoor scene retention.

Requires CMake 3.24+, a C++17 compiler, Git, Python 3.9+, Vulkan headers/loader,
and `glslangValidator` (or `glslang`) for the upstream FSR 2 GLSL kernels.
Use a recent Vulkan SDK on macOS/Windows. On Ubuntu 24.04 run
`sudo ./client/linux/install-deps.sh`. CMake fetches GLM, VMA, Dear ImGui, stb
SDL2 (unless a local SDL2 installation is available), and checksum-verified Slang 2026.17.1.
Slang is a build dependency; packaged clients only need the generated SPIR-V.
FSR 2.2.1 is downloaded from a pinned, checksum-verified source archive. Its GLSL
kernels are compiled into the client library and require no shader compiler at
runtime. The Linux dependency script installs `glslang-tools`. Windows and macOS
Vulkan SDK installations supply the GLSL compiler; with Homebrew on macOS,
`brew install glslang` provides it. CMake searches `VULKAN_SDK/bin` and `PATH`, or
accepts `-DYONDER_GLSLANG_VALIDATOR=/absolute/path/to/glslangValidator`.

```sh
cmake -S client -B client/build -DCMAKE_BUILD_TYPE=Release
cmake --build client/build -j
./client/run.sh
```

`VULKAN_SDK` should identify your SDK installation. Set `Vulkan_LIBRARY`,
`Vulkan_INCLUDE_DIR`, or `YONDER_SLANGC` as CMake cache arguments when needed.
On macOS the loader must find the MoltenVK ICD; the SDK environment normally
sets this up. `client/run.sh` also detects this repository's ignored development
SDK under `tools/vulkan` when present. Direct macOS development launches also
use the loader and MoltenVK ICD discovered at CMake configuration time, while
respecting explicit Vulkan driver environment variables.

`client/build` is the default build directory. For a clean migration from a
previous renderer, remove the old generated build directory before configuring. `./client/run.sh` configures and rebuilds it before launching;
`./client/build/bin/yonder_client` launches the resulting executable directly.

## Slang shader library

The world/UI shaders and the standalone Vulkan lab use Slang. The upstream FSR 2
kernels retain their GLSL implementation and use glslang. See
[the shader guide](src/render/shaders/README.md) for modules, generic material/BRDF
policies, reflection checks and adding a variant. CMake compiles directly to
SPIR-V 1.5 for the Vulkan 1.2 client and SPIR-V 1.3 for the lab. An explicit
`-DYONDER_SLANGC=/path/to/slangc` uses an installed compiler for offline builds;
the default downloads the pinned native compiler into the build dependencies.
If `spirv-val` is available (including in `VULKAN_SDK/bin`), each build also
validates the emitted modules against its Vulkan target.

## Render scale and FSR 2

The **Graphics** menu beside **Sound** sets the world's render scale from 50% to
100%. Native (100%) is the default. Lower scales use AMD FidelityFX Super
Resolution 2 to reconstruct the world at the window's full framebuffer size.
Selection outlines and the ImGui interface are composed afterwards at native
resolution, so inventory
icons, text and menus are independent of render scale and retain their normal
size. Dragging the slider applies the change on release; the setting is saved in
`settings.cfg` as `render_scale`.

For repeatable captures, `--render-scale 0.666667` selects approximately 67%
rendering and `--render-scale 0.5` selects 50%. Use `YONDER_SETTINGS_DIR` to isolate
these runs from player preferences. `--render-scale 1` restores native rendering.
FSR 2 is enabled only below 100%; native rendering does not enable temporal
upscaling. Very small windows render natively when a scaled axis would fall
below FSR 2's 64-pixel minimum. The Graphics controls are disabled on devices that lack FSR 2's
required features. The ordinary native path remains available.

FSR 2 uses the Vulkan backend, including MoltenVK on macOS. The portable shaders
use FP32 and shared-memory reductions; they require no FP16, subgroup operations,
fixed subgroup size or vendor extensions. Vulkan storage-image formats and limits
are checked before enabling the option. The build applies small checked fixes to
upstream's storage-format declarations, host memory alignment and queue ownership.
Rigid and skinned objects supply previous transforms; foliage has wind motion,
and water/translucency and untracked procedural effects use reactive masks. Scale changes and
window resizing recreate the temporal targets and reset history. Reduced world
resolution trades image detail for less pixel work; it does not reduce all CPU,
shadow or geometry costs, and is not a guarantee of higher frame rates.

The `client_graphics` CTest checks persistence, bounds, invalid settings, and
independence from UI/audio preferences. The graphical fixture requires a display,
an FSR 2 capable Vulkan device and validation layers:

```sh
client/build/bin/yonder_fsr2_render_test
```

On macOS pass the Vulkan loader dylib as its first argument, with the same
`VK_DRIVER_FILES` and `VK_LAYER_PATH` setup described below. The fixture exercises
native, 67% and 50% rendering, camera/object movement, floating-origin rebasing,
odd-size window resizing and a return to native and 67%. It checks both render
and output dimensions and compares an opaque UI panel's text and one-pixel lines
byte for byte across scales. Continuous motion includes skeletal animation and
reprojection across an origin boundary. Tiny-window fallback and restoration are
also covered. Terrain history checks cover shared chunk and clutter meshes,
draw reordering, moving stones, terrain edits, and ambiguous duplicate draws.
It is built alongside the other graphical checks
and is run explicitly, outside the display-independent CTest suite.

## Device baseline

Vulkan 1.2, tessellation shaders, timeline semaphores, indirect first-instance support, a
graphics/compute/presentation queue, transfer-source swapchain images, linearly filtered sampled depth attachments,
and R32F/RGBA16F storage/sampled images. Device limits are checked before allocating scene
buffers. MoltenVK portability enumeration/subset are enabled when advertised.
Shadow comparison samplers are immutable. Tessellation is required; unsupported
GPUs are rejected at startup. Geometry/mesh shaders, sparse residency and ray
tracing are not required. The renderer uses explicit
buffer/image synchronization and VMA allocations. There is one rendering path;
material descriptors are intentionally ordinary bounded sets.

The ordinary client allows up to 2 GiB of resident mesh and texture assets,
allocated as needed. Render targets and other GPU allocations are additional.

## Checks

For repeatable HUD-free walking, town and sailing footage, run
`./client/render-trailer.sh`. It exports separate 1080p clips for editing from
an offline world with hills and distant mountains. See
[trailer capture](../docs/trailer-capture.md) for encoder setup, ProRes and shot controls.

```sh
ctest --test-dir client/build --output-on-failure
YONDER_SETTINGS_DIR=/tmp/yonder-render-check ./client/run.sh --demo --validation \
  --frames 180 --resize-test --screenshot /tmp/yonder.bmp
```

The non-graphical suite covers protocol, networking/replay, inventory drag,
movement, geometry, every YMS asset, skeletons, stream epochs, terrain edits,
bounded terrain page preparation and picking. Rendering checks require a display,
Vulkan runtime and `VK_LAYER_KHRONOS_validation`:

```sh
client/build/bin/yonder_gpu_test
client/build/bin/yonder_sky_render_test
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

The GPU fixture also checks rain/snow ordering over water, submerged effect
occlusion, and natural terrain texture variation across page seams and origin
rebases. `YONDER_GPU_WEATHER_CAPTURES` and `YONDER_GPU_BLEND_CAPTURES` save those
comparisons. The sky fixture checks gradual cloud drift, storm/snow/fog coverage,
night brightness and camera independence; its second argument selects a capture
directory (default `/tmp/yonder-sky-captures`).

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
All three package formats include the AMD FSR 2 MIT license at
`licenses/FidelityFX-FSR2.txt` (inside `Contents/Resources` on macOS).

The manually dispatched **Package Linux client** and **Package Windows client**
actions build the production client, explicitly enable the regression suite and
fail if no CTest tests are discovered. Only fetched dependency directories are
cached; executables, shader outputs and the top-level CMake cache are rebuilt.
Both actions upload the archive immediately after packaging, before regression
checks, so a later test failure does not prevent downloading it. Graphical checks
are manual. Linux builds on Ubuntu 24.04 and checks dependencies, shaders and
`--help` startup in a relocated archive on the runner and in a clean Ubuntu container.
Run `./Yonder --demo --validation --frames 180 --resize-test` for a visual check.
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
Full-cell corner interpolation combines matching materials before height weighting,
so mixed corners round off and diagonal patches blend instead of forming square
steps. The distant overview uses the same corner interpolation. GPU checks cover
corner shape, preserved tile centres, page seams and origin rebasing; set
`YONDER_GPU_BLEND_CAPTURES=/path` to retain the solid-colour corner fixture.
Edits compare page words and stage only changed spans. A coarse quadtree node
remains visible until its replacement grid and page are resident.

The active client uses SDL2, Vulkan and Dear ImGui throughout. It includes GPU
instance culling and tree LOD, separate visibility for three shadow cascades,
skinned YMS models, normal/ORM materials, procedural sky/clouds/stars, rain,
water, fuelled lights and flames. Gameplay uses the existing protocol and
networking, with terrain edits, construction, mining, picking, inventory,
menus, movement prediction and reconnect handling attached to the new renderer.

Trees and stumps appear once their meshes are ready, without loading cubes.
Felled trees reuse the standing pine's branches, needles and bark, with a separate
cut face showing growth rings. Their shared mesh comes from pine LOD1, keeping
the fallen crown around 7,600 triangles. Trunk supports seat the tree on the
terrain while preserving the server's fall direction and tree size.
`YONDER_PERF_FELLED=1` shows the fallen tree and its stump in the render benchmark;
`cut` gives a close view of the cut face, `slope` checks uphill placement, and
`legacy` shows the former imported model from the same overview camera for comparison.
Hover outlines are limited to tiles and tile borders while a shovel, mallet or
metal hammer is equipped in the main hand. Objects retain picking, labels and
context actions without an outline. The two-pixel teal boundary uses a depth-tested
selection mask and a screen-space pass; the selected tile interior stays unchanged.

## Performance path

Solid terrain uses a dedicated fragment variant with the same material and lighting
math, compiling out unreachable particle, vegetation and object branches. Every
batch member is checked before selecting it; unsupported effects retain the general
shader. Early opaque drawing submits tessellated terrain first to reject hidden
fragments in later batches. These changes preserve geometry, LOD and quality
settings. The September 28 M1 runs reduced median frame time by 10–39% across five
1440p fixtures, but still exceeded the 16.67 ms target. See the measurements below.

The [September 27 optimization investigation](../docs/client-optimization-plan.md)
records the M1 baseline and a plan to preserve current graphical fidelity.
Performance CSVs now split opaque GPU time into early culling, drawing and the
colour snapshot, and late/main time into drawing, atmosphere compute and
compositing. These subintervals are included in the existing aggregate timings;
do not add both together. GPU values describe a completed frame slot, while CPU
values describe the current call. Windowed and fullscreen reports both use the
16.67 ms (60 FPS) budget.

Rigid tree and plant batches use specialized Slang entry points with the same
wind, normal maps, bark relief, alpha coverage and lighting. Impossible terrain,
water, particle and skinning work is compiled out. Opaque batches submit nearby
LODs and solid bark first, retaining their GPU distance bins. Alpha holes and
LOD rejects exit before unnecessary shading. Authored tree triangles and LOD
ranges remain unchanged; pinned meshoptimizer 1.1 deduplicates exact packed
vertices and orders their index/fetch streams when uploading opaque pine meshes.
CPU authoring and picking meshes retain their original indices.

The current camera also rejects whole immutable scenery pages before GPU object
culling. Aligned and merged dispatch ranges avoid duplicate work on 32-slot
canopy pages; page bounds include LOD roots and transition margins. The original
current-frame visibility/history tests remain in place. Nearby terrain effects
use each tile's four heights for conservative bounds instead of the entire
chunk's elevation span, retaining their geometric displacement margins. Batches
whose pages are all outside the view or local light are also omitted from draw
submission, avoiding empty direct tessellation work on distant terrain in each
of a torch's six shadow faces.

Run `python3 client/scripts/render_perf_suite.py --label local --output /tmp/yonder-perf`
for full-quality 1440p forest, mixed ridge/coast, walking, vista, rain, night/torch,
cliff, streaming, cold-loading, near-rock, flat-rock and water fixtures. The runner
clears effect-disabling variables, validates the drawable size, saves CSV/log/JSON
results and supports `--repeat`, `--captures`, `--vsync` and `--enforce-budget`. Optional
`--pause-client PID` resumes that client after each run, including errors. Asset
loading advances no simulation time, so before/after wind and sunlight agree.
See `../docs/benchmarks/2026-09-13/mixed-1440p` for the measured limits of this pass.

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
they receive shadows and cast wind-animated shadows within 24 m, using the cheaper plant LOD in the near cascade. Ground materials blend matched colour/normal/height/roughness arrays. An eight-step parallax ray fades out from 3–8 m and with pixel footprint; normal and roughness detail remain mip-filtered at distance. Wet shoreline soil darkens and smooths. Baked height is inferred from the existing colour textures, not measured photogrammetry. Water uses a camera-centered grid with 0.25 m nearby cells, transitioning through 0.5 m to 1 m cells with GPU wave displacement, advected ripple detail, depth-aware refraction, short screen-space reflection rays, sky fallback and animated shoreline foam. It reuses the depth pyramid and an opaque color snapshot; waves flatten into the distant skirts. Small waves continue through shallow shoreline pixels, with depth-soft coverage and animated foam; the fragment normals use the same wave attenuation as the geometry. Ripple filtering uses a continuous analytic screen footprint; screen derivatives previously exposed triangle edges in reflections. Reflections cannot recover offscreen geometry.
Bark, ordinary objects, terrain and transparency use Slang material policies compiled into separate fragment modules. Near bark and canopy are separate batches so leaf pixels never pay for parallax loops.
`YONDER_NO_ATMOSPHERE=1` and `YONDER_NO_BARK_RELIEF=1` isolate their costs.

Bake the plant atlas and six terrain detail maps with `python3 client/scripts/bake_surface_detail.py` (Pillow).
All are shared mipmapped GPU textures; no per-frame CPU texture generation is involved. Height-ray work is confined to nearby materials; vegetation geometry remains shared across immutable chunk pages.

Wildflowers include daisies, buttercups, poppies, cornflowers, clover and harebells,
with distinct heads, foliage, heights and colours. Meadows favour a shared species
within each 12 m patch and scatter others through it. Tile-based seeds keep the
mix stable across clients and terrain rebuilds; both LODs retain each species'
shape. This changes decorative vegetation without changing foraging identities.

Mesh uploads pack vertex attributes into 52 bytes (formerly 80), retaining float positions/UVs, signed-normalized 16-bit normals, normalized 16-bit skin weights, and half-float colours. Static TRS normals avoid a general matrix inverse. The main view uses reversed floating-point depth, minimum-depth Hi-Z and matching water/fog reconstruction; orthographic shadow maps retain their conventional depth convention. Terrain alone enables early fragment depth tests; alpha-tested/dithered vegetation retains discard-compatible depth handling.
A device/driver-keyed Vulkan pipeline cache persists under the app preferences cache directory (or `YONDER_SETTINGS_DIR/cache`). This reuses MoltenVK shader conversion work across launches and resize pipeline rebuilds. Invalid/mismatched cache headers are ignored and persistence failures are nonfatal.

The renderer keeps compute culling/LOD, indirect multi-draw, conservative current-frame Hi-Z reveal, cached cascaded shadows, timeline retirement and specialized material pipelines. Enabling extensions by name alone does not guarantee faster rendering. A global near-to-far batch-order experiment showed no meaningful GPU improvement on the 100k-tree fixture and was removed. MoltenVK's [performance guidance](https://github.com/KhronosGroup/MoltenVK/blob/main/Docs/MoltenVK_Runtime_UserGuide.md#performance) specifically recommends pipeline caching and three swapchain images; both are used. The target remains Vulkan 1.2 portability without a mesh-shader or ray-tracing requirement.

Visual fixtures: `YONDER_PERF_PLANTS=1` shows all 12 groundcover meshes in rows of
five. Add `YONDER_PERF_PLANT_KIND=0..11` for a close-up: grass, fern, broadleaf,
mushroom, daisy, reeds, heather, buttercup, poppy, cornflower, clover, harebell.
`YONDER_PERF_ECOLOGY=wildflower_meadow` shows their natural meadow distribution.
`YONDER_PERF_GROUND=1` inspects the grass/soil/sand transition, and
`YONDER_PERF_WATER=1` the shoreline. `YONDER_PERF_TRACE=/absolute/path.csv` records
CPU frame/prepare time and completed GPU pass timings (the latter are delayed by
frame retirement).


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

Current Apple M1 / 8 GiB measurements and remaining frame-budget limits are in
[the M1 performance report](../docs/client-performance-m1.md). Older iMac results
below are hardware-specific.

On macOS, the benchmark's second argument is the Vulkan loader dylib path; use the
same `VK_DRIVER_FILES` environment as the GPU test. The fixture creates 100,000
trees and 64 terrain chunks, warms up for 80 frames, then measures 120 frames
while translating and rotating the camera. It reports actual framebuffer size,
median/p95 frame time, CPU extraction, uploads and GPU pass timing. Optional
`YONDER_PERF_CAPTURE=/absolute/path/forest.bmp` captures outside the timed interval.
`YONDER_PERF_WARMUP` and `YONDER_PERF_SAMPLES` override the frame counts (defaults
80 and 120). `YONDER_PERF_MAX_FRAME_MS` stops a run after an over-budget frame,
excluding the first two startup frames; use an external process timeout as well
to bound a stalled driver call. Escape or closing the window cancels the run.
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

Clouds have slowly drifting billows in clear weather and a faster lower layer
blended into dense cover during rain or snow. Fog also increases cloud coverage.
Cloud illumination follows the existing sun, moon, ambient light and twilight;
weather changes blend coverage without resetting cloud positions. Water uses
the same sky shading for its reflection fallback.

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

### Candle fire and bounded local shadows

Lit objects now send only physical geometry. The client also recognizes the exact
legacy doubled orange candle marker from older servers, so updating the client
fixes stacked candles without requiring an immediate server rollout. A candle's
flame follows its mesh's transformed wick; upright billboards carry animated,
advected fire tongues and three tiny rising particles each. Campfires use three
tongues. Depth fading softens intersections, and remaining fuel controls extinction.
The point emitter sits inside the flame and uses distance-squared attenuation with
a smooth radius cutoff.

The nearest of the eight forward lights casts omnidirectional shadows through six
512² depth-array faces, with overlapping projections and four bilinear comparison
samples. Trees, terrain, objects, characters and nearby plants participate, including
occluders outside the camera view. Other lights remain unshadowed to bound cost.
Shadow selection changes when another light becomes nearer. This is filtered raster
shadow mapping, not ray tracing or area-light penumbra reconstruction.

Local faces share one reusable GPU visibility/indirect buffer. CPU page bounds limit
compute dispatches to scenery near the emitter; GPU tests select per-face visibility
and a cheaper caster LOD. There is no whole-world repacking, per-particle CPU update,
or geometry/mesh shader requirement. Local maps update every frame, so moving
objects and wind cannot leave stale shadows. Nearby plant shadows likewise bypass
the static directional cache; distant cascades retain their cached tree shadows.
Local light scattering uses the same occlusion and attenuation as surface lighting.
The extra depth arrays use about 12 MiB across two frames at D32, plus the reusable
visibility/command buffers. F3 reports local shadow GPU time separately.

Grass tufts now use broader blades with varied lengths and bends; ferns have wider,
drooping fronds and more leaflets. Five tufts per grass tile replace three, with a
higher grass/fern share, smaller broadleaves and fewer ornamental flowers. Shared
meshes, immutable scenery pages, wind, culling and the existing LOD distances remain.
The existing procedural plant materials and ground textures still limit resemblance
to the photographic reference; this pass does not replace them with scanned assets.

`YONDER_PERF_FIRE=1 YONDER_PERF_HOUR=0` adds a legacy-format lit candle to the
100k-tree benchmark. `YONDER_NO_LOCAL_SHADOWS=1` provides an otherwise identical
comparison. `YONDER_PERF_PLANTS=1 YONDER_PERF_HOUR=9` displays both actual plant LODs
in the close-up fixture. The GPU regression compares receiver pixels with/without a
local occluder at an 8-million-metre origin, checks removal of a wind-deformed
vegetation caster, and runs with Vulkan synchronization validation. Client state
checks cover legacy markers, wick placement and extinguishing; server rendering
checks require one physical part for a lit campfire.

On the development Radeon Pro 5700 XT through MoltenVK at 2560×1600, an earlier
100k-tree candle run with synchronization validation measured 16.27 ms median /
17.89 ms p95; the local shadow pass averaged 0.95 ms. Earlier controlled on/off
runs measured 16.13/15.19 ms median. Timing tails varied (including a slower run),
so these fixtures establish a bounded incremental cost, not a locked 60 FPS.
All 14 CTest checks, 48 expansion server tests, the GPU pixel/validation suite and
the real-client loopback integration (including rain/night campfire captures) passed.

### Nearby grass, weather and uneven ground

Nearby grass uses a shared tile of 1,536 continuous, curved strand ribbons (96
blades/m²), arranged in irregular three-blade clumps. Heights, widths, bends and
colours vary; the shader adds central folds, fine veins, dry tips, darker roots,
wrapped leaf lighting, transmission, and wind with local flutter. Strand height
fades from 7–10 m into the existing tuft LODs. This replaces the experimental
horizontal fur shells, which showed sliced/dotted blades and excessive overdraw.
The dense layer receives directional/local shadows and uses root darkening for
approximate self-occlusion; ordinary tufts supply the nearby animated caster LOD.
Individual dense strands do not each enter six local shadow passes.

A shared tessellated terrain tile replaces coarse tiles inside 12 m, with at most
49 nearby tiles considered. Eight input triangles replace the previous fixed
512-triangle grid. Matching edge factors target 18–50 cm spacing using actual
3D surface length, with 10–20 cm targets on steep edges, capped at 32
subdivisions per edge. Two scales of deterministic height noise create small
hummocks and hollows, fading out from 2–8 m before the coarse/fine boundary. The
mathematical displacement cap is 13.5 cm, reduced for sand, soil and rock, steep
slopes and shorelines. Grass roots, dust and rain impacts sample the same height
field. Occupied tiles, paving and mine openings settle back to the authoritative
surface. The fine grid participates in shadow/depth passes and is a residency
dependency of the coarse replacement, so streaming cannot expose missing tiles.
This is visual microrelief; server terrain heights, walking collision and digging
remain authoritative. Large hills and gullies still come from world terrain data.

Nearby rock keeps fixed tessellation spacing through 8 m, easing toward distant
density over 8–16 m. Walking no longer moves the sampling vertices beneath the
rock's sharp facets. Shadow passes retain their existing minimum spacing for
features smaller than a shadow texel. The tessellation regression checks actual
camera movement with shadows, in addition to origin rebasing and tile seams.
In a controlled 2560×1440 rock fixture on Apple M1/MoltenVK (zero trees,
60 warm-up frames, 120 samples), fixed nearby spacing changed median frame time
from 28.44 to 29.53 ms and p95 from 30.70 to 31.68 ms. This is about 1.1 ms
for stable rock facets. The broader soft-ground fade retains the same geometry
and 8 m endpoint; staggered clutter fades retain the same 10 m endpoint.

Rain has a fixed 8,192-particle GPU volume and nonlinear density, streak width,
length and opacity across the weather scale. Drops move through world space with
gusts, rather than following the camera, and soften against current opaque depth
even when Hi-Z occlusion is disabled. Heavy rain adds grey storm haze, lower
visibility and up to 588 nearby ground-impact rings/crowns. Splash density and
lifetime vary independently. Surface wetness accumulates over seconds and dries
more slowly; wet soil darkens, smooths and collects small reflective patches on
nearly level ground. Scree and gravel retain rough stone detail and use subdued
rain impacts, with no standing-water contribution of their own. Reflections use the sky/sun approximation, not extra reflection
renders. Wind weather increases grass motion and dry-sand dust visibility.

Water composites before transparent weather and writes its surface depth, so
foreground rain, snow and dust remain visible while submerged effects are
hidden. Other transparent effects retain depth testing without depth writes.

The local player leaves at most 16 alternating footprint impressions, fading over
30–90 seconds depending on rain. Analytic normal/colour relief shows tread and
compressed soil/sand; grass bends down at those marks. Dry sand has drifting fine
ripple shading and a fixed small GPU dust field. Wet sand suppresses dust. This
memory is local visual state, not replicated terrain deformation or granular
physics. Shared meshes, resident height/material pages and fixed-radius effects
keep work independent of total world area.

Use `YONDER_PERF_GRASS_VOLUME=1` for a close forest fixture,
`YONDER_PERF_SURFACE=sand|dirt` for a walking surface fixture, and
`YONDER_PERF_RAIN=64|255` for light/heavy comparisons. `YONDER_NO_GRASS_VOLUME=1`
and `YONDER_NO_SURFACE_EFFECTS=1` isolate their respective costs. The latter
removes ground microrelief, impressions, wetness, sand dust and rain impacts;
airborne rain still follows the weather setting.

GPU regressions compare light/storm particle coverage, foreground rain occlusion
with Hi-Z disabled, grass material masking, displaced terrain and settled tiles,
in addition to candle and vegetation shadow checks. State checks cover bounded
footprints, stationary players, mark expiry, wetting, gradual drying, and settling/removal of structures across chunk boundaries.

Final combined fixtures on the development Radeon Pro 5700 XT via MoltenVK,
2560×1600, uncapped with synchronization validation: the 100k-tree close forest
measured 14.65 ms median / 22.91 ms p95; maximum rain measured 14.57 / 17.22 ms.
The night candle fixture measured 16.92 / 19.81 ms, including 0.96 ms average for
local shadows. The isolated sand and wet-soil fixtures measured 5.48 and 6.29 ms
median respectively (zero trees). All five runs reported zero validation errors.
These are fixture measurements, not a guarantee of locked 60 FPS on every scene
or device. The earlier shell prototype measured 22.20 ms median in the close
forest, which motivated using continuous ribbons instead.

The 13.5 cm relief bound is a maximum, not a typical bump height. Typical
displacement is a few centimetres. The initial broad waviness was tightened
to approximately 1.3 m hummocks with finer secondary detail, resolved by the
adaptive nearby tessellation. This remains small surface relief rather than large
terrain landforms. Terrain padding uses a
separate draw-hidden bit from actual mine openings: padding must not flatten
real neighbouring ground at chunk boundaries. The GPU suite compares the same
height field with and without padded page borders to guard this distinction.
Set `YONDER_GPU_RELIEF_CAPTURES=/path` to retain flat/displaced diagnostic images.

### Near rock faces

Rock material (including flat tiles) and exposed slopes receive real displacement:
intersecting facets and chips from three octaves of folded 3D triangle noise.
Relief stays at full strength within 32 m and eases out over 32–64 m horizontally;
rock replacement meshes extend to 68 m so the coarse handoff happens after the
geometry has settled. Ordinary ground and local clutter retain their short range.
The combined displacement is bounded by 51 cm (typical relief is much smaller).
The rock field adapts the folded/domain-warped triangle-noise approach in
[this Shadertoy example](https://www.shadertoy.com/view/fldSRB). Alternating octave
strengths cut facets into the surface; integer octave transforms keep the field
stable across origin rebases. Height participates alongside both horizontal axes.
Adjoining rock tiles share displaced edges: immutable terrain pages cache a normal
and rock coverage for every corner, calculated from the same four incident world
tiles on either side of a chunk seam. Interpolation gives both patches the same
displacement direction and weight. Full rock coverage bypasses the old per-tile
collar; only the edge of a rock region, occupied ground, mine openings and shorelines
ease back. Terrain edits and neighbour arrival/removal refresh this cached data.
The cache adds 17,424 bytes per page (8.5 MiB for the 512-slot GPU pool), avoiding
neighbour height/material lookups per tessellated vertex. Analytic rock normals
include the changing displacement direction, coverage and distance fades; shadows evaluate the surface once without normal
work. Gentle ground retains its existing hummock field.
Movement, picking and terrain edits continue to use the authoritative height pages.

The same tessellation evaluation runs in depth and shadow passes. Nearby tile
casters retain their camera range in cascades and local lights; shadow LOD must
not cull them while the coarse terrain is hidden. The terrain-page descriptor is
available to evaluation shaders and displaced bounds include horizontal relief.
Patch rejection also bounds the bilinear curvature, so offscreen sections of tall
faces can be culled before subdivision. Nearby 16–64 m geological colour/normal
fields are evaluated at tessellated vertices and interpolated, avoiding their
3D hash loops at every pixel; distant terrain retains footprint filtering.

The shared edge approach follows [Vulkan tessellation invariance](https://docs.vulkan.org/spec/latest/appendices/invariance.html#_tessellation_invariance)
and the edge agreement / adaptive subdivision principles in [NVIDIA's terrain tessellation paper](https://developer.nvidia.com/sites/default/files/akamai/gamedev/files/sdk/11/TerrainTessellation_WhitePaper.pdf).
The GPU still consumes eight input triangles per tile, rejects offscreen patches
before subdivision and lowers subdivision with distance while preserving nearby
rock amplitude. This retains GPU visibility selection and the bounded tessellation
draw path used to avoid excessive MoltenVK indirect-tessellation scratch buffers.

Use `YONDER_PERF_SURFACE=rock YONDER_NO_GROUND_CLUTTER=1` with
`yonder_render_perf 0` for a close rock face spanning resident chunk boundaries;
`YONDER_PERF_CAPTURE=/absolute/path.bmp` saves the view. The graphical
`yonder_tessellation_test` checks near-rock silhouettes, origin rebasing,
settlement, page seams, flat rock at 18 m and shadow casting, alongside its
distant-terrain checks. `YONDER_PERF_SURFACE=rock-flat` selects a flat rock section.
The world-state suite checks full shared corner coverage across four chunks with
different slopes and refresh after a material edit.
`YONDER_PERF_1440P=1` requests a 2560×1440 drawable, accounting for Retina scaling;
check the reported resolution. For performance runs use `YONDER_UNCAPPED=1`
without validation, with `YONDER_PERF_WARMUP=120 YONDER_PERF_SAMPLES=240`.

The initial short-range, pinned-edge iteration on the development Radeon Pro
5700 XT/MoltenVK measured
9.34 ms median / 15.45 ms p95 at 1440p (zero trees, clutter and grass strands off).
The isolated pre-change renderer with the same fixture measured 13.32 / 16.83 ms.
Average summed GPU passes were 9.16 ms revised versus 8.39 ms before; wall-time
variation includes presentation scheduling, so the median difference is not a GPU
speedup claim. The 100k-tree close-forest stress fixture measured 16.54 / 23.20 ms
versus 16.51 / 29.98 ms before: it still does not establish a locked 60 FPS.
Both use 120 warmup and 240 measured frames. Validation is checked separately.
The continuous-section revision (shared edges, full strength to 32 m, 32–64 m fade)
measured 10.12 / 16.38 ms on the cliff and 8.16 / 14.57 ms on flat rock at 1440p.
Average summed GPU passes were 9.82 and 8.24 ms respectively. The same forest
stress test measured 16.56 / 21.99 ms, so it still exceeds the 16.67 ms target at
p95. These are stationary fixture measurements, not a live-scene 60 FPS guarantee.
Raw traces and reproduction notes are in `docs/benchmarks/2026-09-13/near-rock`.

### Visible ground clumps

Nearby natural ground now also carries solid clutter meshes: irregular earth/sod
hummocks and smaller embedded stones. Three reusable tile variants each contain
five hummocks and four stones, with per-tile height variation. Hummocks generally
rise about 15–35 cm; their lower skirts sit inside the terrain. Upward-facing sod
lobes use moss/grass material while their flanks expose earth; stones use the rock
material layer. Shape normals, material detail, wetting and normal shadow passes
apply to these meshes. They do not use the grass wind deformation.

At most 49 nearby tiles participate. Geometry sinks out over 7–10 m and reuses
resident terrain pages, GPU culling and indirect batches. Occupied/paved tiles,
mine openings, submerged ground and clay are excluded. Tiles steeper than 35°
at any corner are also excluded: deformed clumps intersect the tessellated rock
visibly on those slopes. Terrain edits immediately reconsider eligibility,
including restoration after flattening. The meshes are decorative
clutter and do not add server collision or modify authoritative terrain heights.
`YONDER_NO_GROUND_CLUTTER=1` disables this layer independently for comparisons.
GPU checks require visible solid coverage and exact disappearance on a settled
tile, including removal of its shadow. The 100k-tree preview at 2560×1600 reported
zero Vulkan validation errors; the added visible geometry was roughly 35k
triangles in that view. Timing comparisons require an otherwise idle GPU.

### Distant terrain coverage and materials

The distant overview now streams before nearby object/chunk jobs. Chunk residency
retries cannot starve it, and unrelated changes to the global overview revision no
longer restart its page cursor. Each page still carries its own revision and the
client rejects stale replacements. Rendering also gives overview meshes first
claim on the existing 8 MiB frame upload budget, before forest scenery.
Ground geometry also has a 16 MiB residency reserve so retained asset textures
cannot prevent terrain replacements from uploading. Overview sectors keep their
page IDs across mesh changes, allowing the renderer to keep the previous ground
while a replacement waits for upload space. `yonder_terrain_residency_test` checks
memory pressure, upload deferral, repeated replacements and origin rebasing; pass
the Vulkan loader path on macOS, as for the tessellation check.

The quadtree retains its 2,048-leaf limit, prioritizes patches no larger than
256 m inside the 3.2 km forest range, and spends the remaining budget on the
largest view-dependent height errors. Busy coastlines elsewhere on a large map no
longer force nearby wooded hills into kilometre-wide patches beneath their trees.
Selection considers a cached height-error field as well as distance, preserving
hills/islands whose large parent node has four underwater corners. Neighbouring patches use matching edge
vertices and triangle fans, including every detailed chunk boundary corner; they
remain closed across LOD changes without skirts. The last coarse cell uses its
actual shortened width/height on non-aligned maps. Large overview bounds intersect
LOD distance limits conservatively instead of disappearing when only their centre
passes the limit.
Near water level, selection starts with a 10 cm error tolerance and gradually
relaxes it with distance. Shoreline and hill refinement compete for the same
bounded budget without reducing the accuracy of the whole map at once.

Far meshes are grouped into at most 64 spatial sectors, plus one independently
switchable fallback per detailed chunk. This avoids thousands of individual
material bindings/indirect batches. A small non-sRGB overview texture stores
material IDs independently of triangulation; the shader blends the same six
terrain materials used nearby. Mip-filtered detail normals soften over 48–320 m,
while broad 64 m colour variation survives texture minification. The existing
atmospheric distance haze supplies depth. Footprint work is limited to nearby
pixels and small puddle ripples fade out before 100 m. These paths use existing
Vulkan descriptors, textures and indirect rendering supported by MoltenVK.

Rock terrain and steep exposed slopes use world-space triplanar rock mapping,
including height on vertical faces. Two filtered geological fields add broad
mineral/weathering variation, elongated joints and warped bedding. Continuous
analytic gradients and rounded joint crests avoid the rectangular lighting breaks
of the previous unsmoothed slab field. Fine chips reuse the filtered stone maps.
Fully exposed rock skips the ground texture/parallax/colour-noise work that it
would otherwise replace; power-of-two noise periods use integer wrapping masks.
Analytic gradients supply lighting-responsive surface relief at distance; the
existing rock texture supplies the fine detail. Fracture cavities also soften
ambient light. Gentle non-rock ground and ground-clutter meshes retain their
existing materials. The same shader handles resident and overview terrain, and
all projection/noise phases repeat across the renderer's 512 m origin rebases.
The rock material adds fragment work without new textures or collision changes.
GPU checks cover vertical detail at 512 m with uniform textures, origin rebasing
and relief response to opposite grazing light directions.

Distant silhouettes use required Vulkan tessellation: the CPU uploads the coarse
stitched control mesh, while GPU control shaders choose matching edge factors
(up to 8, with at least 16 m target spacing), cull offscreen patches and generate finer triangles. Evaluation shaders
add bounded metre-scale ridges and notches with analytic normals, in both main and
shadow passes. Displacement fades out at shorelines and resident chunk boundaries;
the original terrain heights remain authoritative. Cached distant canopy roots
sample the selected ground triangles and their interpolated relief inputs when
their pages are built. A bounded support index updates canopy pages only where
the supporting terrain changes, including LOD changes. Shared control vertices
are indexed once per sector, with conservative 8 m vertical bounds.

Tessellated terrain uses direct draws with bounded input counts. Its vertex shader
consumes the existing GPU visibility counters and lists, so this does not require
CPU visibility readback. This avoids MoltenVK's large temporary allocations for
indirect tessellated draws. Ordinary scene batches retain indirect draws. There
is no CPU tessellation fallback. Triangle statistics count input/control triangles,
not the additional triangles generated by the tessellator.

Stable distant sectors are immutable scenery pages, so their instances and sun
shadows use the static cache. Only changed sectors are replaced on LOD selection;
streamed chunk fallbacks retain their residency-dependent handoff. Cache refreshes
still respond to geometry changes/removal, origin rebasing, cascade movement and
sun movement. Cached terrain is excluded from dynamic shadow overlays, and distant
terrain renders once in the early opaque pass as a current-frame occluder. This
also avoids empty direct tessellation submissions in the late pass. Vacated batch
slots are reused on LOD replacement to bound retained meshes and draw commands.
The view still rasterizes and lights terrain each frame; tessellated vertices and
final shaded pixels are not cached. Nearby editable terrain and moving casters
continue to render their dynamic shadows.

`yonder_tessellation_test` is a small graphical check using two input triangles.
It verifies real silhouette changes, pinned seams, cached versus freshly rendered
shadows, invalidation on sector replacement/removal, bounded LOD batch reuse and
Vulkan validation without launching the full performance scene. As with `yonder_gpu_test`, pass the
Vulkan loader path on macOS.

`YONDER_PERF_DISTANT=cliffs` selects a reproducible coastal plateau for visual
inspection; add `YONDER_PERF_CAPTURE=/absolute/path.bmp` to save the frame.

The September 12 cache/shading follow-up measured the same uncapped 2560×1600
cliff fixture on the Radeon Pro 5700 XT/MoltenVK, with 80 warmup + 120 samples:
15.50 ms median / 17.37 ms p95 before, 8.12 ms / 14.45 ms after. Average GPU shadow
time fell from 5.29 ms to 0.96 ms. Stationary frames repacked zero instances and
uploaded only 1,696-byte globals. The populated 100,000-tree coast measured
19.78 ms median / 33.53 ms p95 after (no controlled populated baseline was captured
in this follow-up). It still exceeds a 16.7 ms frame budget. These synthetic runs
do not establish live-world FPS; the GPU/tessellation checks separately passed
with synchronization validation enabled. Raw timings and final frame traces are
in `docs/benchmarks/2026-09-12/distant-cache` at the repository root.

After switching tessellated terrain to bounded direct draws, the Radeon Pro
5700 XT/MoltenVK at 2560×1600 completed 80 warmup + 120 measured frames uncapped:
the cliff fixture with zero resident trees measured 15.88 ms median / 18.60 ms p95,
with 0.23 ms CPU preparation. The coast fixture (`YONDER_PERF_DISTANT=1`) with
100,000 trees measured 29.06 ms median / 34.72 ms p95, with 0.57 ms CPU preparation.
Separate 8-warmup / 12-sample runs of both scenes had zero validation errors.
Every run finished within a 30-second process timeout and 250 ms frame guard.
These timings include tessellation but do not isolate its incremental cost.

`YONDER_PERF_DISTANT=1` adds a 32 km-wide, height-varying coast and offshore island
to the performance fixture. `YONDER_PERF_DISTANT=overview` deliberately omits all
detailed chunks to verify that the overview alone provides land coverage. The
fixture prints overview batch/triangle counts. These are synthetic scenes;
they do not establish the frame time of a populated live world. Client regression
checks cover preserved island relief, total overview coverage, detailed edge
heights, non-aligned map rims, material selection without a TerrainPage, and large
patch visibility. Server tests cover overview priority, chunk retries, round-robin
sessions and handoff continuation. Restart the server and client to use both the
streaming and rendering changes.

On the local Radeon Pro 5700 XT/MoltenVK validation run at 2560×1600, the final
coast fixture (zero trees, 64 detailed chunks with vegetation) measured 7.57 ms
median / 10.86 ms p95; its overview used 98 batches including detail fallbacks
and 13,276 triangles. The separate 100,000-tree grass-volume fixture measured
15.48 ms median / 17.89 ms p95. Both reported zero validation errors. These are
local fixture measurements, not controlled before/after or live-world guarantees.

Nearby object streams use stable object keys between pages, while keeping dense
wire offsets for protocol 31. Ordered animal movement deltas no longer increment
the scenery stream revision. A replica refresh waits for its object bundle without
sending another chunk-begin message, so it cannot repeatedly clear trees that the
client has already received. Genuine scenery edits still invalidate the snapshot.
Live animal updates also clear pending refresh removal on the client. Regression
checks cover an animal entering/leaving ahead of a partially sent tree list, cursor
retention during chunk reordering, and simulation/replica revision handling.
Scenery pages also continue when item cleanup is deferred. A corpse with 103
contained items exceeds the ordinary decay transaction's 64-row budget; waiting
for that cleanup previously blocked the first object page and all subsequent
chunks indefinitely. The stream now publishes committed objects and records
`stream_cleanup_deferred`; successful cleanup still publishes its ordered updates.
It does not delete or truncate oversized inventories. Run
`python3 server/scripts/scenery_stream_check.py` from the repository root for a
disposable PostgreSQL/TCP regression with this exact inventory size and 1,800
trees. It checks every nearby chunk completes and every tree arrives once,
without sending movement packets.

The distant overview's existing 64 m tree-density cells now populate a separate
forest billboard layer outside completed object chunks. Up to eight textured
canopy representatives per cell use stable jitter, varied height/tint, and wider
canopies for dense cells. This is approximate forest cover, not authoritative
tree positions or species; these visuals never enter picking or collision data.
Real chunk trees replace the overview only once their final object page arrives.
The layer uses the existing alpha-coverage mipmaps, curved billboard normals,
GPU frustum/depth culling and indirect draws, with a 320 m near fade and a broad
3 km far fade into atmospheric haze. It adds no shadow-map casters or network
messages. A hard 65,536-card budget and cached 128 m pages bound instance work;
small camera movements do not repack the forest. `YONDER_NO_DISTANT_FOREST=1`
disables the layer for comparisons. `YONDER_PERF_DISTANT=1` includes synthetic
forest occupancy for visual and performance checks.
On the Radeon Pro 5700 XT/MoltenVK, the 2560x1600 uncapped coast fixture measured
7.47 ms median / 12.99 ms p95 without this layer and 7.92 ms / 12.79 ms with it;
stationary frames uploaded only the 1,696-byte globals in both runs. These are
two local fixture samples, not a live-world frame-time guarantee.

Shoreline rejection for grass and ground clumps uses a shared root per primitive,
stored in two otherwise-unused 16-bit vertex fields. All vertices in a blade or
clump agree on the water test. Previously a partly submerged triangle could send
one vertex to the clipping corner and stretch across the water. The GPU regression
renders a sloping shore through both kinds of geometry and checks for stray pixels
outside their expected projection; asset checks enforce shared triangle roots.

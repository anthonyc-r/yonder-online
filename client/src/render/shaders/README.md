# Slang shaders

## Intermittent GPU timeouts

Run `./client/debug-gpu.sh HOST PORT USER PASSWORD` to collect a report in a unique
temporary directory, printed before launch and on exit. It enables Vulkan validation
and uses RelWithDebInfo (optimized C++ with CPU debugging symbols). A debug CPU build
alone does not diagnose a GPU hang; shader optimization stays unchanged.

The report contains console/validation output, revision and dirty-file metadata,
the built SPIR-V/reflection files and checksums, and two rotating frame journals
(roughly 4 MiB each). Journals record submissions, completed frame serials, camera,
scene counts, weather and completed GPU pass timings. They are flushed before
submission. Command-line arguments/passwords are not recorded by the launcher.

`YONDER_GPU_TRACE_DRAWS=1` additionally records CPU draw batches and labels them for
GPU captures; it increases overhead and shortens the journal's retained time span.
Default tracing labels pass boundaries. Failure reports attempt non-blocking
timestamp availability reads, but drivers may reject them after device loss or
resolve timestamps only at frame end. CPU-recorded commands and the last log line
are **not evidence of the last GPU command executed**. Pass indices are 0 begin,
1 uploads, 2/3 first two sun cascades, 8 all sun cascades, 4 shadows/mirrors,
9 early cull, 10 opaque draw, 5 opaque copy, 6 late cull, 11 late draw,
12 atmosphere, 7 composite.

On macOS, MoltenVK also dumps converted shaders when conversion occurs. Cached
pipelines may omit those dumps: opt into `YONDER_GPU_COLD_CACHE=1` to bypass cache
loading/saving without deleting the regular cache. For a **short** Metal capture,
use `YONDER_GPU_CAPTURE=1 ./client/debug-gpu.sh ... --frames 120`. This requests
whole-device capture through MoltenVK; even a few frames can occupy tens of GB,
it can slow frames to several seconds, changes timing, and needs
Metal capture support. Open a resulting `capture.gputrace` in Xcode. A timeout may
prevent finalizing it, so retain the ordinary logs as well. Capture is off by default.
Capture mode disables MoltenVK shader dumping because enabling both on the bundled
driver can substitute the dump directory for the capture filename. Built SPIR-V
files are still collected. The launcher warns if no capture file was produced.

Use `YONDER_BUILD_TYPE=Release` to retain the regular build configuration while
tracing. Standard `run.sh` still defaults to Release and enables no tracing.

For controlled isolation, `YONDER_GPU_CAMERA="x y z yaw pitch"` fixes the render
camera to values from the journal without moving the player's server position.
`YONDER_GPU_SKIP=water|transparent|flame|shadows|terrain|scenery` accepts one category
and omits its batched draws (terrain means tessellated relief; scenery means
the specialized scenery batches; flame skips batches containing flame instances).
These switches require `YONDER_GPU_TRACE`,
which the debug launcher sets. They intentionally alter the image and are
diagnostic comparisons, not fixes. Skipping draws does not skip uploads or culling.

CMake compiles this module library with pinned Slang 2026.17.1 directly to SPIR-V
1.5 (Vulkan 1.2). `client/cmake/Slang.cmake` downloads a checksum-verified native
compiler for macOS Intel/Apple Silicon, Windows x64 or Linux x64. Set
`YONDER_SLANGC` to use an installed compiler; other host architectures require
that override. The compiler and its libraries are never runtime dependencies.
The separate Vulkan lab shares the build helper, targeting SPIR-V 1.3.

## Specialization and modules

- `materials.slang`: `IMaterialPolicy` selects Object, Relief, Terrain or Transparent
  behavior. The `MaterialResources` parameter block owns descriptor set 1 and its
  five combined samplers, preserving the existing Vulkan texture uploads.
- `surface.slang`: `SurfaceShader<M>` and `shadeMaterial<M>` implement the shared
  algorithm. Four concrete entry points emit `world.frag.spv`, `bark.frag.spv`,
  `terrain-surface.frag.spv` and `water.frag.spv`. Rigid scenery also has object/bark fragment entry points
  that mask out impossible terrain, particle and water flags before specializing
  the same material code. `solid-terrain.frag.spv` also masks out impossible
  object, vegetation and particle flags for ordinary and tessellated solid terrain.
  Every batch member must match `solidTerrainShaderFlags`; unsupported flags keep
  the general terrain shader, including after static page replacement. Both
  variants use the same terrain material and lighting calculations.
  Only the solid terrain specialization uses `[earlydepthstencil]`; the general
  terrain path supports ground-clump coverage discard and retains late tests.
  `ocean-water.frag.spv` specializes the Water-only path to remove unrelated
  surface branches. Every batch member must match `waterShaderFlags`,
  including flags supplied by its material; unsupported water uses the general
  depth-writing variant. Other transparent surfaces still use `water.frag.spv`.
  This smaller program cleared nonfinite black water specks in a reproduced
  AMD/MoltenVK coastal view without replacing invalid colors at the output.
- `brdf.slang`: `IBRDF` constrains `evaluateSpecular<B>`. `GGX<specularLimit>`
  specializes the existing terrain and mine lobes with integer compile-time
  limits, while `BlinnPhong` retains the existing object highlight model.
- `vertex.slang`: `transformVertex<P : IVertexPass>` shares deformation, skinning
  and terrain placement between the main and shadow passes. Slang removes the
  main-view water/depth sampling from the shadow specialization. Scenery main/shadow
  entry points also omit skinning and non-scenery deformation. The renderer checks
  every batch member against `sceneryShaderFlags` before using them; changing a
  batch to an incompatible draw retains the general path.
- `stage_types.slang` and `terrain_stages.slang`: explicit vertex/fragment and
  tessellation contracts. `distant_vertex`, `distant_hull` and `distant_domain`
  retain the existing fractional-even, counterclockwise triangle tessellation.
- `frame`, `scene_types`, `terrain_pages`: shared CPU/GPU records and bindings.
- `ground_detail`: fixed pixel coverage for grass and ground-clump distance
  fades. Grass fades over 5–10 m. Clump roots have stable world-space onset
  distances between 2 and 5 m and retain the same 10 m endpoint and full height.
  Clump shadows use the same coverage, with no extra texture or render pass.
- `grid_outline`: a small, loop-free fragment pipeline for tool tile and fence-edge
  outlines. Every batch member must have compatible outline flags; mixed batches
  retain the general shader and share the same coverage function. This avoids
  Radeon/MoltenVK timeouts when grazing outline triangles discard most pixels
  inside the larger water/effects shader. Blending, depth tests and mirror clipping
  remain unchanged; GPU tests cover thin edges and interior occlusion.
- `rain_splash`: isolates rain impact rings from the large water/material fragment
  program. Compatible splash batches use this loop-free pipeline; mixed flags or
  mirror surfaces keep the general path. Coverage, material attenuation and
  lighting match the original branch. Vertex animation, blending and depth
  tests are unchanged. Shader contracts reject runtime loops in this pipeline;
  GPU tests check splash visibility above waves and stability on dry ground.
- `precipitation`: gives falling rain and snow their own small fragment pipeline,
  preserving the lighting and soft-particle coverage of the general path.
  Its eight-light scan is expanded at compile time, and shader contracts reject
  runtime loops. GPU tests cover weather density, sparse lights, foreground
  occlusion, and rain/snow interactions with water.
  Both weather modules intentionally retain a separate copy of the short effect
  math: refactoring the large general shader changed its compiled code enough to
  reintroduce a distant-flame timeout. Keep those formulas aligned when editing.
- `flame`: isolates flames and their unrolled sparks from the general material
  program. Merely unrolling the spark loop was insufficient on Radeon/MoltenVK
  near the spawn gates: unrelated loops in the larger shader still triggered a
  timeout. Compatible batches retain the same animation, soft depth intersection,
  selection and temporal outputs; mixed flags or mirror surfaces use the general
  path. Contracts require loop-free SPIR-V. GPU checks cover nearby and subpixel
  flames, opaque occlusion, and moving batches at native and FSR resolutions.
- `ground_dust`: isolates wind-blown sand from the general transparent shader.
  Its loop-free coverage, depth softening and sun-shadow filter preserve the
  existing effect while avoiding Radeon/MoltenVK hangs as sandy tiles enter view,
  even with zero wind. Every batch member must have compatible dust flags and no
  mirror surface. Shader contracts reject runtime loops; GPU regression checks
  calm/windy/wet coverage, foreground occlusion, and moving native/FSR views.
- `terrain_relief`: broad ground shape fades over 2–8 m, with the matching radial
  derivative applied to its lighting normal. This spreads the transition across
  plain terrain without increasing draw distance or geometry density.
- `ground_variation`: smoothly blended offsets and quarter turns for natural
  terrain textures. Albedo, packed detail and height probes share the transforms;
  normal vectors rotate back into the ground frame. The field stays continuous
  across terrain pages and floating-origin changes.
- Packed dirt, cobble, slabs, gravel and slate paving use bits 24–28 of each
  terrain tile word to select an installed texture layer (layer + 1; zero means
  natural ground). The terrain shader samples it once per tile on the existing
  ground geometry, bypassing natural blending and parallax. Paving has no raised
  overlay mesh; ecology and collision retain their original material data.
  `yonder_paving_render_test` captures slopes, low camera angles and ground edits.
- `sky`: five procedural noise samples provide independently drifting billows,
  higher wisps and storm scud. Moon phase bounds moving cloud-edge illumination.
  Weather changes coverage without resetting the layer phases. The lunar disc
  adds fixed maria and filtered crater relief, with a soft terminator turned
  toward the sun. Its illuminated fraction follows the existing 24-day calendar;
  a pole-safe basis also handles a moon directly overhead. Water can shadow the
  reflected celestial discs without removing the surrounding sky illumination.
- Natural ground reuses the broad colour field's analytic gradient for shallow
  lighting relief and filtered wind brushing across grass, meadow and moorland.
  Integer spatial phases keep both effects continuous through origin rebasing.
- `water`: filtered short waves and four broad swells keep their shading beyond
  the near mesh's displacement range. Each wave is filtered against both axes
  of the projected pixel, retaining visible cross-view crests at cliff heights.
  A drifting analytic field bends and groups the swells. Metre-scale chop breaks
  up closer reflections; finer ripple fields are skipped once unresolved.
  A bounded GGX reflection follows the existing sun or moon light, with broader
  unresolved slopes supplying a stable grazing reflection path. Foam follows
  the rendered shore depth, and wind drives offshore crest streaks. Analytic
  gradients, independent drift directions and wrapped lattices keep the waves
  continuous across 512 m origin rebases. No additional textures or passes.
- `terrain_rock` and mine stone add an eight-times denser chip normal/height
  layer from the existing texture, fading out between 3 and 9 m. This adds one
  filtered lookup on the dominant rock projection (one for mine stone) only nearby.
  Large cracks retain their original scale; texture memory and geometry are
  unchanged. Timber mine supports keep their authored wood material.
- `water`, `sky`, `surface_effects`, `local_shadow`, `terrain_relief`, `near_relief`,
  `distant_relief`, `rock_noise`, `terrain_rock`: independently checked modules for
  the renderer's procedural fields and shading algorithms.
- `cull`, `reset`, `depth_pyramid`, `atmosphere`: compute entry points. Screen
  composition and cutout shadow fragments have their own small entry points.

There are no include macros, runtime interface dispatch or Vulkan material
specialization constants. To add a material policy, implement `IMaterialPolicy`,
add a concrete entry point invoking `shadeMaterial<YourPolicy>`, register it with
`yonder_compile_shader` in `client/CMakeLists.txt`, and select its SPIR-V module
when creating the corresponding renderer pipeline. Add another `IBRDF`
implementation to change the specular algorithm independently.

## CPU/GPU contract

FSR 2 receives four scene MRT outputs: color, selection mask, unjittered
current-to-previous UV motion, and reactive coverage. `temporal.slang` shares
these outputs across every material and isolated effect. The vertex shader
reprojects previous model and bone transforms, with matching tree/plant wind;
the tessellation domain shader reprojects static terrain. Unsupported procedural
animation and translucent effects use conservative reactive coverage. Previous
transforms and the previous camera matrix are rebased into the current floating
origin before upload. `present.slang` copies the reconstructed scene to native
resolution; selection outlines and ImGui are drawn afterward. Selection-mask
lookups restore raster jitter, with outline thickness measured in native pixels.

Every compilation emits a `.json` Slang reflection file beside its `.spv`.
`scripts/reflect_shaders.py` generates `build/generated/ShaderLayout.h` containing
size/offset assertions against `Globals`, `GpuInstance` and
`VkDrawIndexedIndirectCommand`, the push-constant size, and the Vulkan material
layout bindings consumed by `Renderer.cpp`. A normal build fails if the CPU
records and reflected shader layouts diverge. JSON is build metadata and is not
installed in runtime packages. `shader_contracts` repeats these checks in CTest.

The contract check also reads the emitted SPIR-V to reject capabilities outside
the enabled renderer feature set, runtime specialization constants, accidental
early tests, and mismatched tessellation modes. When available, `spirv-val` runs
for each module during compilation. The GPU and tessellation regression
executables remain the behavioral checks, including indirect first-instance
indexing, skinning, culling, Hi-Z, alpha cutouts, page seams and origin rebasing.

Migration conventions that must stay explicit:

- Use `-matrix-layout-column-major` for GLM memory. Slang indexes matrices by row
  and uses `mul` for matrix products; `shader_math.column` and `fromColumns`
  make the original geometric column operations explicit. SPIR-V may show
  `RowMajor` because Slang represents the matrix type transposed internally.
- Use `SV_VulkanInstanceID`/`SV_VulkanVertexID` for Vulkan's absolute draw indices.
  HLSL-style IDs subtract the base index and introduce `DrawParameters`.
- Use `SampleCmpLevelZero` for shadow comparisons, especially in compute; implicit
  derivative sampling can require optional compute derivative capabilities.
- Use `floorMod` for periodic negative world coordinates; `fmod` differs from GLSL.
- Keep fractional-even spacing on both the hull and domain entry points.

This migration retains the existing rendering model and device requirements.
Ray tracing, mesh shaders, wave algorithms and automatic differentiation are
available for future algorithms, but are not enabled or inserted into these
passes. The terrain's existing analytic gradients remain in use. No performance
improvement is assumed merely from changing the frontend.

Language references: [GLSL migration](https://docs.shader-slang.org/en/latest/coming-from-glsl.html),
[SPIR-V conventions](https://docs.shader-slang.org/en/latest/external/slang/docs/user-guide/a2-01-spirv-target-specific.html),
[parameter blocks](https://docs.shader-slang.org/en/stable/parameter-blocks.html).

Water design reference: [GPU Gems, Effective Water Simulation from Physical Models](https://developer.nvidia.com/gpugems/gpugems/part-i-natural-effects/chapter-1-effective-water-simulation-physical-models).
The implementation uses its separation of geometric waves from surface detail,
independent wave motion, analytic normals and filtering of unresolved detail.

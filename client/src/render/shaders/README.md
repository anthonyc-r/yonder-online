# Slang shaders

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
  the same material code. Only opaque terrain uses
  `[earlydepthstencil]`; cutout/discard paths retain late tests.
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

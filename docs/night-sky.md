# Night sky

The Vulkan sky is procedural, implemented in
`client/src/render/shaders/world.frag`. `WorldView::extract` supplies separate
sun and moon directions, sky colours, weather and calendar phase. The sky has
day gradients, warm sunrise/sunset glow, moving clouds, a shaded lunar disc and
procedural stars. Water uses the same sky function as its offscreen reflection
fallback; there is no separate water reflection camera.

The server's 24-day calendar controls the lunar phase. Moonlight depends on
illumination, elevation and weather transmission. New-moon nights retain a
faint airglow floor; rain and fog dim that floor as well as moonlight and stars.
Local fuelled lights reveal nearby surfaces independently of the sky.
The dominant sun or moon drives the three shadow cascades and the volumetric
atmosphere pass, so forest canopy also occludes moonbeams.

The previous renderer's baked star atlas, fictional constellations, galactic
band and meteor effect are not part of the current sky. Its atlas generator and
unused texture have been removed. Historical atmosphere timings do not describe
this renderer.

## Verification

Build and run the client suite using the [Vulkan guide](../client/README-vulkan.md#checks).
`world_state` checks new, crescent, quarter and full moons, below-horizon light,
weather attenuation, dawn/dusk continuity, calendar rollover and carried-light
expiry. The graphical integration fixture captures rain and a night scene with
a burning campfire when `YONDER_TEST_CAPTURES` is set.

For reproducible visual comparisons, `yonder_render_perf` accepts
`YONDER_PERF_HOUR`, `YONDER_PERF_MOON_DAY`, `YONDER_PERF_RAIN`,
`YONDER_PERF_FOG`, `YONDER_PERF_TORCH` and `YONDER_PERF_CAPTURE`.
See [night lighting and forest air](../client/README-vulkan.md#night-lighting-and-forest-air)
for capture settings and current implementation details.

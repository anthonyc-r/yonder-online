# Local light sources

Burning candles, campfires, furnaces and brick ovens supply local lights to the
Vulkan renderer. `client/src/LightSources.h` defines placed-source colour,
intensity, radius, flicker and flame dimensions. Candle light reaches 8 metres,
campfires 14 metres, furnaces 10 metres and ovens 9 metres, with smooth falloff.
Placed sources use depth-tested procedural flame billboards.

The server's `lightSeconds` and `carriedLightSeconds` fields remain authoritative.
Client countdown removes expired sources; placed sources fade during their last
half-second. The protocol reports aggregate carried candle fuel, so carrying a
lit candle still provides light while another tool is selected. It does not
identify the particular lit candle or report other players' carried lights.

`WorldView::extract` selects nearby placed sources for the current surface or
underground view and sorts them by distance. A carried light is inserted first,
at a camera-relative position with a 10-metre radius. The renderer uploads at
most eight sources to the shared frame buffer. Surface shaders evaluate them in
the existing forward pass without point-light shadow maps. The two nearest
sources also illuminate the volumetric atmosphere.

The current Vulkan path separates outdoor and underground placed lights, but
has no per-receiver mine-connectivity weights or point-light occlusion. The
previous renderer's claims about rubble blocking and disconnected-passage light
propagation do not apply. Closely spaced underground passages can receive light
through intervening geometry within the same view.

To add another placed source, give it a profile and send positive fuel time
through the existing protocol. Unknown burning item types use a warm fallback.
New carried source types need an extension to the server's candle reporting.

## Verification

Use the [Vulkan build and checks](../client/README-vulkan.md#checks).
`world_state` checks carried-light extraction and expiry. The graphical client
integration fixture includes a burning campfire in rain and night captures;
set `YONDER_TEST_CAPTURES` to an output directory to save them.

For manual light/atmosphere comparisons, use `yonder_render_perf` with
`YONDER_PERF_TORCH=1`, `YONDER_PERF_HOUR` and `YONDER_PERF_CAPTURE`.
The retired light-gallery and mine-gallery benchmarks are no longer available;
current tests do not establish equivalent framebuffer coverage or performance.

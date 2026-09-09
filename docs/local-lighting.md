# Local light sources

A burning candle now lights nearby surfaces outdoors and in mines. Campfires,
furnaces and brick ovens use the same receiver shaders with their own colour,
intensity, radius and flame settings. The shader illuminates terrain, grass,
trees, buildings, players, imported items and water, using material normals and
roughness. Local lights add together independently of sunlight and its shadows.

`client/src/LightSources.h` defines source profiles. Candle light fades to zero
at 8 metres; campfires at 14 metres; furnaces at 10 metres; ovens at 9 metres.
Most useful illumination is nearer the source. Smooth finite falloff, small
independent flicker and emissive procedural flames avoid a hard circular edge.
Flames share one depth-tested billboard batch, with up to three tongues per fire.

The server's existing `lightSeconds` / `carriedLightSeconds` fields remain the
source of truth. Client countdown works outdoors even when no mines are loaded.
The final half-second fades out, and expired or removed sources disappear on the
next lighting update. Selecting a candle attaches its light and flame to its
mesh's wick after camera movement. Existing inventory behaviour is preserved:
a lit carried candle still provides light while another tool is selected.
The protocol supplies aggregate carried candle fuel, so it cannot distinguish
an unlit selected candle from a second lit candle in the same inventory, and
does not yet report other players' carried lights.

The CPU selects at most eight nearby sources, always reserving priority for the
local player's carried light. Shared GPU parameters update once per frame;
receivers do not need separate lighting passes, point-light shadow maps or
additional texture samples. Each fragment skips sources outside their radius.
Distant sources fade out at the selection horizon. At the eight-source budget,
selection changes can still replace a source abruptly in unusually crowded scenes.

Mine receivers have eight connectivity weights. Light travels only through
mutually open faces with matching floor heights, up to four cells. Rubble can
receive light but blocks propagation; disconnected and stacked passages cannot
receive it merely because they are geometrically close. Outdoor sources can
enter roofless entrances. Underground sources are excluded from outdoor
receivers to avoid shining through the terrain. Daylight propagation is kept
separate from artificial illumination.

The deliberate performance tradeoff is that these local lights do not cast
geometric shadows from outdoor walls, props or characters. Mine connectivity
provides coarse occlusion, not ray-traced visibility around individual rocks.
A future shadowed-light tier can be added separately if needed.

To add another placed source, give it a profile and send positive fuel time
through the existing protocol. Unknown burning item types use a warm fallback
profile. New carried source types require extending the current candle-only
inventory reporting on the server.

## Validation

Build `yonder_client` and `yonder_render_benchmark`, then run the benchmark with
its Ogre plugin directory and `--lights` or `--mining`. Both are offline tests;
they do not connect to a server or touch a saved game.

`--lights` checks framebuffer illumination from carried/placed candles,
overlapping sources, campfires and furnaces; camera tracking; burnout; the
source budget; and snapshot cleanup. It also reports CPU lighting update time
and frame timings with identical crowded geometry at zero and eight lights.
`--mining` checks darkness, carried/placed/combined light, rubble blocking,
entrance daylight, ramps, supports and picking. Screenshots are written to the
platform temporary directory as `yonder-light-*.png` and `yonder-mining-*.png`.

The OpenGL tests on the development Mac use a 1920×1080 framebuffer. An initial
80-frame crowded-scene run measured median frame times of 1.87 ms without lights
and 2.31 ms with eight lights, with a 0.006 ms median lighting update. These are
small offline scene timings, not a general FPS guarantee or GPU-only measurement.
The Windows shader checker discovers the new flame shaders and shared includes;
D3D11 validation still needs a Windows run.

# Night sky

The sky remains a single dome drawn by both the main camera and the existing
water reflection camera. Day gradients, water shading and reflection resolution
are preserved.

`client/scripts/generate_night_sky.py` deterministically bakes 4,800 background
stars, six fictional constellation patterns, a compact cluster and a tilted
galactic dust band into `client/assets/night_sky.png`. Rebuild with Python and
Pillow; players need neither. Dust uses seamless 3D noise baked offline at half
resolution and smoothly upsampled, preserving the existing star positions. RGB contains linear star light, alpha contains the
dust band. The patterns have no connecting lines. Bright points have warmer and
cooler colours, a small halo and visible atmospheric scintillation, strongest
near the horizon, with independent shimmer and brief sparkle peaks. The
Milky Way has a soft outer halo, irregular star clouds and branching dark dust
lanes, coloured silver-blue at the edges and slightly warmer in dense regions.
Its diffuse light stays steady while individual stars twinkle. The whole sphere rotates about a fixed tilted pole with game
time and gradually changes its nightly orientation through the year.

The moon has surface mottling, a smoothly shaded terminator, a dark side that
occludes stars, and a smaller disc. The tangent projection rejects the opposite
hemisphere (previously it could draw an antipodal moon). Its orbital basis stays
stable overhead. Waxing moons now follow the sun into the evening; waning moons
rise before dawn. Phase advances continuously through the 24-day month.

A short meteor occurs in a different direction once per 47 seconds, lasting at
most 1.15 seconds. Twinkling, meteors and cloud movement use a continuous client
clock so climate packets do not restart them. Stars, lunar light and meteors
are composited beneath cloud and fog extinction and are reflected in the water.

## Darkness

Moonlight depends on elevation, squared illuminated fraction, and clear-sky
transmission raised to 2.2. A crescent supplies much less light than a full moon;
a moon below the horizon supplies none. Ambient and sky-hemisphere lighting both
use this attenuation, so materials cannot bypass darkness through hemisphere
fill. New-moon ambient green is 0.0018 in clear weather, falling further under
rain/fog; a high full moon raises it to approximately 0.060. These are artistic
linear lighting values, not physical lux. Stars remain visible without providing
enough diffuse light to navigate easily. Existing carried/placed lights remain
important on moonless nights.

## Rendering cost and verification

The starfield costs one trilinear texture lookup per visible night-sky fragment,
plus coordinate rotation and two twinkle oscillations. It adds no draw calls,
render targets, particles or per-frame texture uploads. The atlas is 2048×1024
RGBA8, about 10.67 MiB with all mipmaps; the PNG is roughly 455 KiB. Galactic noise
and the star catalogue are baked offline. Lunar surface noise runs only inside
the small moon disc. The meteor branch is inactive over 97% of the time.

Build `yonder_render_benchmark`, then run it with the renderer plugin directory
and `--atmosphere`. This exercises 19 day/night/weather cases across 44 shader
materials, checks new/crescent/quarter/full-moon lighting and climate-clock
continuity, verifies visible twinkle changes in rendered pixels, and captures water reflections and close lunar views in the OS temp
directory. It reports steady frame wall times including the reflection pass;
these are not isolated GPU timings. Use `--water` for the existing reflection
boundary and water transmission checks. Lower-end GPU and Windows/D3D11 testing
still need their respective hardware.

Local validation (macOS, Radeon Pro 5700 XT, 1920×1080 framebuffer): client
build passed; all 19 atmosphere cases and 17 water transmission/reflection
checks passed. Latest atmosphere frame wall times ranged from 16.68 to 18.11 ms.
The renderer logs pre-existing compositor material-reference warnings during
startup; no sky shader compilation failure was reported.

Twinkle/Milky Way follow-up: all atmosphere and rendered scintillation checks
passed. An immediate previous/updated comparison gave median frame wall times
of 16.98/16.95 ms across the same 19 cases, so no measurable slowdown appeared
in that run. These timings include presentation and are not isolated GPU costs.
The texture dimensions, texture lookup count and draw count are unchanged.

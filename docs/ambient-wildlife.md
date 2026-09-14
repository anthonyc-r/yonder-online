# Ambient birds and insects

The client renders small inland birds, gulls near classified water, butterflies
above grass, and midge swarms above wet banks, clay, or peat. Beetles and ants
crawl on tree trunks; ladybirds and ants crawl on broad leaves and flower leaves.
These are ambient
visuals: they cannot be selected, caught, attacked, or scared away. They have no
audio, perching, or gameplay effects.

Enable or disable **Ambient birds** and **Ambient insects** independently in the
Graphics menu. Both default to enabled and are saved in client settings. Set
`YONDER_NO_AMBIENT_BIRDS=1` or `YONDER_NO_AMBIENT_INSECTS=1` to disable them for
benchmarks. `Ambient insects` includes crawlers; `YONDER_NO_CRAWLING_INSECTS=1`
disables only crawlers for comparison. These settings never send a server command.

## Shared appearance and motion

Bird cells are 32 m square; insect cells are 8 m square. A fixed coordinate hash
selects approximately one third of eligible cells. Each selected bird cell has
one or two birds, each butterfly cell has two butterflies, and each midge cell
has eight insects. Species and member indices participate in deterministic
motion seeds. Visual keys exist only on the client and are never network or
pickable entity IDs.

The existing climate packet supplies the calendar day, time of day, and day
length. The client advances this clock using double-precision real elapsed time,
including time beyond the movement update's frame-time clamp. Positions, heading,
banking, and wing angles are sampled directly from this shared time; they do not
accumulate per-creature simulation state. Periodic phases are reduced before
conversion to shader floats. Birds alternate flapping and gliding along bounded
orbits; butterflies flutter, and midges circle within their swarm. The composite
animation repeats every 240 seconds.

Two matching clients with the same loaded scenery reproduce the same creature
at the same world time. Frame rate, join order, graphics toggling, camera changes,
and chunk reloads do not reseed or restart paths. As agreed for ambient wildlife,
network delay and frame delivery can cause a small timing difference between
players. The existing five-second climate updates correct the clock directly;
normal midnight rollover is continuous. An administrative clock jump also jumps
the animation phase.

Visibility depends on graphics settings, distance, occlusion, and having complete
terrain/object data. Bird anchors render within 96 m horizontally and insect
anchors within 24 m, fading over the outer quarter of each range. The camera
never selects a different population to fit a budget. The cell bounds guarantee
fewer than the allocation ceilings of 128 birds and 512 flying insects.

Crawlers use two canonical plants and one canonical tree per 8 m cell, with two
bugs per plant and three trunk bugs. Host selection uses stable tile/tuft and tree
identities. Crawlers render within 8 m of their host, fading from 6 m. The nine
nearby cells permit at most 63 instances, below the 64-instance allocation
ceiling. Looking in another direction does not choose another population.

## Habitat and clearance

Habitat comes from existing terrain heights, grass/clay/peat materials, fishing
water classifications, and streamed scenery. No new habitat pages are required.
Gulls require actual water depth as well as classification, so dried waterways
do not produce gulls. Insects require dry ground with at most 0.6 m variation
across their cell. Unclassified water does not establish shoreline habitat;
existing clay and peat still support midges.

The client waits for assets and complete object pages in the cell's fixed
neighbourhood, including a 32 m clearance margin, before choosing a path. This
covers adjacent tree and construction footprints in the current asset set.
Terrain corner maxima bound the entire flight cell. Transformed tree, item,
roof, mine-entrance, and wall mesh bounds provide obstacle clearance. Birds fly
above these bounds; insects are suppressed if an obstacle overlaps their full
flight envelope, including overhead roofs. Moving players and existing animal
entities do not affect these ambient paths.

Nearby groups are cached, including unsuitable cells. Scenery mutations and
stream completion conservatively invalidate this bounded cache. Unloading,
leaving the nearby area, disabling a category, and world reset release cached
groups. Surface wildlife is suppressed underground. Shared meshes and the
existing GPU culling pipeline render the bodies; shader wing bounds encompass
the entire stroke. Wildlife never casts shadows.

## Crawling surfaces and Vulkan rendering

Leaf paths follow the exposed outer centre-line edges of the actual detailed
plant mesh, avoiding the crowded stems. Bodies are slightly exaggerated for
readability: roughly 3–5 cm including legs, with copper beetles contrasting against
bark. Two of the three trunk bugs are beetles; the third is an ant. Leaf loops
repeat every 20 seconds and trunk loops every 48 seconds. Bark
paths are sampled against trunk triangles once when loading the shared asset;
incomplete or discontinuous strips are rejected. Bugs follow bounded paths with
smooth reversals and a surface-aligned frame. Plant wind uses the shared world
phase, including a floating-origin correction, and the same vertex deformation
is applied to the leaf and its bugs. Groundcover placement is seeded per tile
and tuft, so unrelated terrain edits do not shuffle the plants.

Host caches wait for complete scenery and the current terrain page. Terrain
changes, tree removal, stream completion, chunk unload and reset invalidate them.
Stumps are excluded. Bugs on broad leaves are a close-range detail; grass blades
and fern fronds do not host crawlers. Trunks use their actual rendered scale.

Three shared procedural crawler meshes join the existing instanced Vulkan draws,
GPU visibility culling and indirect rendering. A single rigid attachment matrix
positions each instance; legs animate in the vertex shader. There are no per-bug
mesh uploads, surface raycasts per frame, physics bodies, shadow passes, or draw
calls. Culling bounds include attachment transforms, leg motion and plant sway.
The shared vegetation phase adds one 16-byte vector to the existing frame uniform.
The CPU samples only nearby cached paths; no new compute pass or GPU/CPU readback
is required.

## Updating an existing world

Build and distribute the updated client and shaders. Protocol 33 is unchanged;
there are no server changes, SQL migrations, editor changes, or world backfills.
Existing fish placement, animation, settings, and fishing gameplay are unchanged.

Birds and insects create **zero server entities, AI ticks, messages, database
queries, or writes**. Their population, visual settings, and trajectories never
enter the server simulation.

## Verification

`ctest --test-dir client/build --output-on-failure` passes all 21 registered
client tests. `ambient_wildlife` covers four habitats, independent client clocks,
30/60 Hz updates, stalled frames, join/chunk order, camera overlap, midnight,
clock corrections, long-running phases, reload/reconnect, incomplete object
pages, graphics toggles, terrain edits, tall structures, walls, canopy, animated
mesh bounds, population ceilings, underground suppression, and world reset.
`crawling_wildlife` checks actual leaf tracks, surface frames, independent client
poses and wind, frame rates, camera changes, stable hosts, toggles, removal,
incomplete streams, stumps, midnight, clock corrections, reconnects, unloads
and population bounds. The existing ambient fish
suite also passes.

The standalone `yonder_gpu_test` passes with Vulkan validation enabled. Wildlife
pixel comparisons verify that changing renderer-local time has no effect,
changing the shared wing angle changes the rendered wings, and complete fading
matches an empty scene. Crawlers verify attachment-aware GPU bounds, shared leaf
wind, leg animation, visible bodies and complete fading. The existing culling,
occlusion, and cached-shadow
regressions also pass with no validation errors.

### Local rendering measurements

Flying-only baseline measured before the crawler addition on 2026-09-14, AMD Radeon Pro 5700 XT, MoltenVK, 2560×1600, vsync,
60 warmup frames and 120 sampled frames per run, with identical scene and time
steps for disabled/enabled pairs:

- **Inland:** 19 bird and 12 insect instances. Median frame time was 16.515 ms
  disabled and 16.519 ms enabled. Mean CPU extraction was 0.145 → 0.156 ms;
  GPU opaque pass 4.045 → 3.979 ms; GPU main pass 0.686 → 0.683 ms.
- **Shore:** 13 bird and 50 insect instances. Median frame time was 16.530 ms
  disabled and 16.507 ms enabled. Mean CPU extraction was 0.147 → 0.175 ms;
  GPU opaque pass 3.604 → 3.625 ms; GPU main pass 0.980 → 0.995 ms.

These short local runs remain display-limited. Small positive and negative GPU
and frame-time differences include measurement noise; they are not a claim of a
speedup or a hardware-wide guarantee. Zero server overhead follows from the
client-only implementation, not from a server load extrapolation.

Reproduce the enabled fixtures with:

```sh
YONDER_PERF_WILDLIFE=inland YONDER_PERF_WARMUP=60 YONDER_PERF_SAMPLES=120 \
  client/build/bin/yonder_render_perf 0
YONDER_PERF_WILDLIFE=shore YONDER_PERF_WARMUP=60 YONDER_PERF_SAMPLES=120 \
  client/build/bin/yonder_render_perf 0
```

Repeat with both `YONDER_NO_AMBIENT_BIRDS=1` and
`YONDER_NO_AMBIENT_INSECTS=1` for the baseline. The fixture retains existing fish
and terrain effects in both runs. On macOS, supply the Vulkan loader as the
second argument and set `VK_ICD_FILENAMES` if the SDK is not already configured.

For close-up inspection, add `YONDER_PERF_WILDLIFE_FOCUS=0|1|2|3` for inland bird,
gull, butterfly, or midge respectively. Use inland for birds/butterflies and shore
for gulls/midges. Set `YONDER_PERF_CAPTURE=/absolute/path.bmp` to save the final
frame. The focus camera follows an actual generated creature; it does not inject
an extra test population.

Initial crawler implementation (before the visibility tuning below):
crawler-only disabled/enabled pairs on the same machine and settings (60 warmup,
120 sample frames), retaining flying wildlife in both runs:

- **Trunk:** 9 additional crawler instances. Median frame time 16.500 → 16.494 ms;
  mean CPU extraction 0.163 → 0.171 ms; GPU opaque 4.564 → 4.602 ms; GPU main
  0.685 → 0.688 ms. Dynamic uploads increased by 1,872 bytes per frame.
- **Plants:** 7 additional crawler instances. Median frame time 16.494 → 16.528 ms;
  mean CPU extraction 0.170 → 0.163 ms; GPU opaque 5.302 → 5.317 ms; GPU main
  0.665 → 0.663 ms. Dynamic uploads increased by 1,456 bytes per frame.

The CPU differences are within roughly 0.01 ms and these runs remain vsync-limited;
the tiny negative differences are measurement noise. Captures were inspected at
normal and close range: ladybird spots, beetle silhouettes, ants, and contact with
leaves and bark are visible. Bugs may naturally be hidden behind leaves or trunks.

Use `YONDER_PERF_CRAWLERS=trunk` or `YONDER_PERF_CRAWLERS=plants` with the same
warmup/sample variables above; compare with `YONDER_NO_CRAWLING_INSECTS=1`.
Add `YONDER_PERF_CRAWLER_FOCUS=1` and `YONDER_PERF_CAPTURE=/absolute/path.bmp`
for a close-up camera following a generated crawler.

### Standing-distance visibility tuning

The initial crawlers were too sparse and camouflaged during ordinary play. The
revised population uses two plant hosts per cell, exposed leaf paths, larger
bodies, copper beetles and faster motion. The normal fixtures now use a 1.65 m
standing camera, without the focus override. Maximum population remains 63 of
64 allocated crawlers; no server work is added.

Updated disabled/enabled comparisons on the same hardware at 2560×1600:

- **Trunk:** 13 crawlers, 120 warmup / 240 sample frames. Median frame time
  16.568 → 16.504 ms; mean CPU extraction 0.131 → 0.157 ms; GPU opaque
  5.076 → 5.103 ms; GPU main 0.657 → 0.670 ms.
- **Plants:** 11 crawlers, 60 warmup / 120 sample frames. Median frame time
  16.494 → 16.517 ms; mean CPU extraction 0.156 → 0.164 ms; GPU opaque
  6.741 → 6.819 ms; GPU main 0.651 → 0.667 ms.

A short initial trunk run had a noisy GPU-main result (0.659 → 1.798 ms);
the longer isolated repeat above did not reproduce it. Frame timings remain
vsync-limited and are not a hardware-wide performance guarantee. Standing-height
captures show leaf bodies and legs; trunk occlusion can still hide individual bugs.
The client suites (21 tests), including the two-host population regression, and
the Vulkan visibility, leg-animation, shared-wind and fade checks all pass.

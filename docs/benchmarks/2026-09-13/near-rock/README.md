# Near rock / 1440p validation

Baseline: `31bb789`, isolated checkout with only the same `RenderPerf.cpp`
fixture and drawable-size option copied in. The `optimized` traces describe the
initial short-range, pinned-edge iteration, before the continuous-section revision.
That iteration adds
near tessellation, folded 3D rock displacement, analytic normals and interpolated
geological fields. Both ran on the Radeon Pro 5700 XT through MoltenVK.

Each run used `YONDER_PERF_1440P=1 YONDER_UNCAPPED=1
YONDER_PERF_WARMUP=120 YONDER_PERF_SAMPLES=240`, with validation off. Rock used
`YONDER_PERF_SURFACE=rock YONDER_NO_GROUND_CLUTTER=1
YONDER_NO_GRASS_VOLUME=1` and zero trees. Forest used
`YONDER_PERF_GRASS_VOLUME=1` and 100,000 trees. The CSVs contain warmup frames too;
reported percentiles exclude the first 120. GPU counters are delayed by frame
retirement, as in the existing benchmark.

The rock fixture stays below the 16.67 ms frame budget at p95. The forest stress
fixture still exceeds it; these results do not guarantee a locked 60 FPS across
live scenes. Wall time includes presentation scheduling. Average summed GPU
passes for rock are about 8.39 ms baseline and 9.16 ms optimized, so the lower
wall-time median should not be presented as a GPU speedup over the old renderer.
Triangle counters describe input geometry, not tessellator output.

Graphical GPU/tessellation checks use synchronization validation separately.

## Continuous rock sections

The `section` traces supersede the initial appearance: shared cached corner
normals/coverage displace internal tile edges together, including across chunk
boundaries. Flat rock is eligible; amplitude stays full to 32 m and fades over
32–64 m. Subdivision decreases with distance and replacement extends to 68 m.
The same run settings and hardware were used. Flat rock selects
`YONDER_PERF_SURFACE=rock-flat`; the other settings match the cliff fixture.

- Cliff: median 10.1201 ms, p95 16.3834 ms; average summed GPU passes 9.82 ms.
- Flat rock: median 8.16209 ms, p95 14.5709 ms; average summed GPU passes 8.24 ms.
- Forest: median 16.5571 ms, p95 21.9863 ms; average summed GPU passes 17.25 ms.

The two rock fixtures fit the 16.67 ms target at p95; the forest still does not.
Stationary timings do not establish a locked 60 FPS during traversal/streaming.
The 14 CTest cases and graphical GPU/tessellation checks passed; graphical checks
used synchronization validation with no reported errors. Coverage includes flat
rock at 18 m, shared chunk corners with differing slopes, material edits, origin
rebasing, silhouette geometry, page seams, settlement and real shadow casting.

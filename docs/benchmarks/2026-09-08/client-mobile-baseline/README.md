# Client baseline — 8 September 2026

> Historical renderer results: the commands and coverage below predate Vulkan.
> See the [benchmark archive notes](../../README.md) for current test instructions.

Nine sequential offline benchmark runs completed successfully: three default forest walks, three steep-terrain walks, and three streaming tests. Raw output is in the adjacent per-run logs; commit and full metrics are in results.json. scene.png is a visually inspected steep-terrain capture.

Hardware: iMac20,2, 10-core Intel Core i9 3.6 GHz, 64 GB RAM, AMD Radeon Pro 5700 XT 16 GB. Release build. OpenGL 3+, VSync off, 4× MSAA. Requested window 960×540; Ogre confirms a 1920×1080 Retina backing buffer.

Forest: mean frame time 11.76–12.00 ms, per-run p95 33.77–38.27 ms, worst frame 60.41 ms. Steep terrain: mean 11.51–11.82 ms, per-run p95 32.17–34.81 ms, worst frame 68.99 ms. Each walking run uses 45 warmup frames and 240 measured frames with 324 trees.

Streaming: applying a 256-tree chunk takes 25.16–34.59 ms across 12 passes. Worst frame per run: 134.82, 188.50, 182.81 ms. All streaming correctness assertions passed. The streaming scene has a 512×512 map with a loaded 3×3 forest; each run repeats four load/unload passes. Application timing includes a correctness assertion.

Picking averages 0.059–0.066 ms. Walking world updates average 2.32–2.71 ms but have individual peaks up to 59.72 ms. Profile update work and GPU upload/driver stalls before assuming lower rendering resolution will remove the hitches.

## Reproduce

From the repository root:

```sh
cmake --build client/build --target yonder_render_benchmark -j 8
./client/build/bin/yonder_render_benchmark ./client/build/_deps/ogre-build/lib/macosx
./client/build/bin/yonder_render_benchmark ./client/build/_deps/ogre-build/lib/macosx --slopes
./client/build/bin/yonder_render_benchmark ./client/build/_deps/ogre-build/lib/macosx --streaming
```

Repeat each mode three times sequentially. No server or saved account is involved.

## Interpretation limits

These are desktop wall-clock measurements around picking, world tick and renderOneFrame, not GPU timestamp measurements or phone FPS predictions. No sustained thermal, battery, memory or network measurement was performed. HUD and live multiplayer load are excluded. The screenshot at walking frame 120 is outside that frame's timer but may perturb subsequent work. These are short runs on a normal desktop session, not an isolated lab machine.

Post-processing is disabled in the current production client and benchmark. Logs report unused post-compositor material-reference errors and shader validation warnings. All nine runs exit zero, streaming checks pass, and the saved rendered scene was inspected. This does not certify every rendering effect.

A matching benchmark on real phone hardware remains necessary to assess mobile viability.

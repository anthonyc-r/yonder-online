# Meshy T2 asset completion — 20 September 2026

All 87 requested item IDs now resolve to imported static models and 64 px inventory icons. The 80 existing imported models, including the completed animal feeder, are unchanged. Gameplay IDs, protocol messages, growth mechanics, procedural terrain/paving, boundary frames, mine sections and procedural preview roofs are retained.

Generation used `meshy-t2`, `smart-topology`, triangle topology, textured GLB, 2K PBR maps and each approved triangle target. No paid remeshing or adaptive decimation was requested. Each submission used one independently generated and visually checked isolated reference. Organizational batches overlapped; remote generation ran concurrently while references and downloads were prepared. Repository imports were serialized.

## Inventory and credit ledger

- Batch 1: 20 tools/materials, **10,047 runtime triangles**, **300 credits**.
- Batch 2: 24 farming assets, **7,667 runtime triangles**, **540 credits**.
- Batch 3: 25 fish/legacy assets, **11,905 runtime triangles**, **420 credits**.
- Batch 4: 18 structures/inhabitants, **40,112 runtime triangles**, **270 credits**.
- Total: **69,731 triangles**, **102 generations**, **1,530 consumed credits**. This includes 15 replacement generations; **75 credits remain unused** against the 1,605 ceiling.

Twelve farming assets needed simpler volumetric references. Peat needed one replacement; blackberry needed its two allowed replacements and now uses a deliberately coarse, solid lobed silhouette. No unresolved generation failures remain. No final output exceeds its requested triangle count by more than 25%.

[Full generation manifest](manifest.json) contains task IDs, explicit settings, exact reference prompts, attempt history, consumed credits, checksums, QA and import records. [Compact inventory](inventory.json) contains every stable item ID, actual triangle count, texture size and measured bounds. [Runtime validation](runtime-validation.json) records all mesh/icon/texture checksums. [Renderer captures](renderer-validation.json) record the exact commands and validation summaries.

The reference images are in `references/`. Rejected references, task records and four-angle renders remain in `history/<key>/<attempt>/`. Every accepted asset has `review/front_<key>.png`, `rear_`, `side_` and `bottom_` views. Batch contact sheets are [tools/materials](review/batch-1.png), [farming](review/batch-2.png), [fish/legacy](review/batch-3.png) and [structures/inhabitants](review/batch-4.png).

Original GLBs remain intact under the existing ignored convention: `tools/meshy-batch/source/`, with superseded originals under `tools/meshy-batch/history/<key>/<attempt>/source.glb`. Texture-optimized GLBs are in `tools/meshy-batch/optimized/`. Normalization and geometry repairs happen in derived YMS imports; they do not modify originals. Raw downloads are local rather than committed. Archived attempt records identify the corresponding source archive even though the service's original download path was reused for later attempts.

## Import and art decisions

Runtime PBR maps are capped at 512 px for small items/crops, 1,024 px for large props/characters/carcasses, and 2,048 px for the watchtower. All returned models already met the one-primitive/one-material contract, so no atlas bake was necessary. Disconnected functional geometry is retained.

The importer now maps all 16 legacy IDs explicitly. Roofs are authored at **4 × 0.1 × 4 metres** and the renderer translates the server's existing wall-derived roof scale factors without changing the protocol. Thin backing surfaces close gaps in the generated shingles/slates. The separate complete-house preview roofs remain procedural. The watchtower is fitted to **8 × 12 × 8 metres**; the guard is **1.85 metres to the helmet**, excluding the projecting spear. The feeder is unchanged.

Local, geometry-signature-guarded repairs close the hammer peen and station undersides. The fishing rod's duplicate perpendicular shaft was removed; its fine cord is retained as a separate disconnected component, with no modern reel. The wooden spear's diagonal authoring axis is aligned to the held-tool axis. Zero-length seam normals in generated meshes are recovered from adjacent faces. Original source geometry remains available for every repair.

The crop models use the existing four uniform growth scales. Planting material uses small seed groups and a sprouting seed potato. Crop meshes have no soil tile, pot or exposed root vegetable. Stew and water use the approved earthenware presentation. Characters are static; guard/corpse clothing matches and the trader retains a counter.

## Validation and review

The client builds. `construction_geometry`, `vulkan_assets`, `world_state` and `asset_preview` pass. A new world-state regression checks the actual imported roof dimensions under server scale factors and downward coverage at panel edges. The independent batch audit passes **87/87** models: finite positions/normals/UVs, unit normals, valid indices, static YMS structure, non-degenerate bounds, ground-centred pivots, matching metadata, decodable size-limited PBR maps, source checksums and valid inventory icons.

The real Vulkan preview includes held/dropped tools, both adjoining roof materials, lit/unlit campfire/furnace/oven, characters and the watchtower. All captured runs report **zero Vulkan validation errors**. The driver reports existing non-fatal shader-interface warnings about unused outputs. Each four-angle model review was inspected; technical repairs were rendered again.

The dense farming fixture contains **288 plants**: nine plants in each of eight crop rows at four growth scales. Its 600-frame validation capture took **30.46 seconds** on the local Radeon Pro 5700 XT/MoltenVK at 2560 × 1600 (about 19.7 frames/s including loading), with 350 final indirect draws. Ordinary focused prop captures take about 10.2 seconds for 600 frames. This is a bounded visual-validation run, not a warmed GPU benchmark; the dense crop scene remains a performance limitation worth profiling separately. No renderer-wide optimization or new LOD/gameplay system was introduced in this asset task.

## Reproduce locally

Run from the repository root with Python plus NumPy/Pillow and Blender available. On this machine the Python executable is `/Users/tony/.cache/codex-runtimes/codex-primary-runtime/dependencies/python/bin/python3`. `promote_meshy_batch.py` uses `/Applications/Blender.app/Contents/MacOS/Blender`.

```sh
python3 client/scripts/stage_meshy_batch.py
python3 client/scripts/promote_meshy_batch.py
python3 client/scripts/validate_meshy_batch.py
cmake --build client/build --target yonder_client yonder_vulkan_assets_test yonder_world_state_test yonder_asset_preview_test -j 4
ctest --test-dir client/build --output-on-failure -R 'construction_geometry|vulkan_assets|world_state|asset_preview'
python3 client/scripts/capture_meshy_batch.py
python3 client/scripts/sync_meshy_manifest.py
python3 client/scripts/build_meshy_review.py
```

Staging and promotion submit no paid jobs. Promotion requires a passed QA decision tied to the exact source checksum. Regenerate four-angle renders with Blender and `render_item_icons.py --assets tools/meshy-batch/staging --output docs/art/meshy-batch/review --size 256 --views front rear side bottom`. `capture_meshy_batch.py --only ...` can repeat individual renderer checks. To rebuild the interactive review, pass its managed `.canvas.tsx` path to `build_meshy_review.py --canvas PATH`.

Every recorded Meshy task is terminal. Resume a recorded task ID before considering any new generation; do not resubmit successful jobs. Any future regeneration must account for the 75-credit remainder and blackberry's exhausted per-asset replacement allowance.

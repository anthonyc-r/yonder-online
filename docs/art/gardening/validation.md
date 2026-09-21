# Gardening local validation — 21 September 2026

Implemented locally for coordinated protocol 38. No deployment or SQL migration was performed.

## Gameplay and compatibility

- Server EUnit: **521 tests passed** (`cd server && rebar3 eunit`). Gardening coverage includes exact growth, drying and death boundaries, resilience, recovery, no-op care, level unlocks, split resource stacks, propagation, immutable inherited traits, compatible stacking, persistent offspring, flower/seed cycles, compost, arrangements, relocation and legacy flower clearing.
- PostgreSQL/TCP integrations: **7 tests passed** across Gardening, expansion, civic law, command replay, asynchronous transfers and forage/consume. The dedicated Gardening integration also passed after the final server changes. It checks concurrent harvest conflicts, replay without duplicate rewards/penalties, public care, membership changes at commit, theft/destruction alignment, guard alarms, dissolved claims, persisted genetics and offline hedge establishment.
- Client build passed. **All 22 CTest suites passed**, with `asset_preview` rerun after fixing its scene-selection assertion for the new garden fixtures. Protocol, movement/collision, asset loading, shader contracts and ambient wildlife are covered.
- The catalogue retains existing item IDs, appends Gardening as skill 24, uses 48 skill bytes and remains below the 8-bit item ceiling at 242 types. The generator is repeatable; existing data uses the existing payload and lifecycle tables.

These are local automated and rendered-fixture checks. They do not replace live multi-player playtesting or long-running production soak testing.

## Art and rendering

**36 models integrated; 600 of 675 Meshy credits used.** There were 40 successful generation jobs at 15 credits each: the 36-model kit and four rejected/replacement hedge attempts. Five replacement attempts remain within the original ceiling. No paid remeshing or 8K textures were used.

Each model has an independently generated image reference, Meshy T2 smart-topology generation, triangle topology, textured GLB, 2K PBR source textures and bottom origin. The manifest retains prompts, task IDs, attempts, credits, source/reference hashes and selected generations. Original and rejected source GLBs remain in the local `tools/gardening/source` directory, following the existing ignored-source convention; runtime assets and review records are in the repository.

`validate_meshy_batch.py --kit gardening`: **36/36 passed**. This checks static YMS geometry, finite UVs/normals, valid indices, nondegenerate bounds, grounded pivots, source/import hashes, 64-pixel icons, selective petal masks and exact four-metre hedge widths. Runtime textures are capped at 512 pixels for small assets and 1,024 for large assets. Every generated mesh is within 25% of its requested triangle target; no paid topology correction was needed.

Four-angle reviews are recorded in `qa.json`, with contact sheets and individual renders in `review`. Box and privet were each replaced twice to remove crossed/slatted geometry. The selected versions use continuous solid foliage volumes. Complete scenes verify joined hedge runs and corners, separate containers/plants, inherited tints, seedling/dead geometry and furnishings. The held watering can is visible and correctly textured.

Three 240-frame Vulkan-validation captures completed with **zero validation errors** each:

- [Complete garden](review/complete-garden.png)
- [All 36 models, plant variants and joined hedges](review/garden-kit.png)
- [Held watering can](review/held-watering-can.png)

Commands and renderer summaries are retained in `renderer-validation.json`. Run `client/scripts/capture_gardening.py` with the asset Python runtime to reproduce them on this Mac/Vulkan toolchain.

## Dense garden performance

Paired warmed captures use 288 plants in the existing farming layout and the same camera, terrain, display resolution and imported renderer. Each run uses 120 warmup frames followed by 240 samples at 2560×1440, uncapped, on the local MoltenVK renderer.

- Existing farming baseline: median **7.62449 ms**, p95 **14.7865 ms**.
- Gardening: median **6.81605 ms**, p95 **15.1469 ms**.
- Observed changes: median **−10.6%**, p95 **+2.4%**. Neither measure shows a regression above 10% in this paired sample. This is a local comparison, not a general performance guarantee.

Full traces remain in `tools/gardening/baseline.csv` and `tools/gardening/gardening.csv`; renderer summaries are also preserved in `performance.json`. Use `YONDER_PERF_GARDEN=baseline` or `gardening` with `YONDER_PERF_1440P=1`, `YONDER_UNCAPPED=1`, `YONDER_PERF_WARMUP=120` and `YONDER_PERF_SAMPLES=240` to repeat the comparison. The local Vulkan driver and loader paths match the capture script.

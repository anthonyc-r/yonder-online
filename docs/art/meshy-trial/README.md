# Animal feeder Meshy trial

Item: `animal_feeder` (type 154). Runtime dimensions: X 1.2 m, Y 0.6 m, Z 0.8 m; ground-centred pivot.

Reference image generated with the built-in imagegen tool. The exact prompt is in `animal-feeder-prompt.txt`. The image depicts an empty wooden trough so feed does not become permanent geometry.

Meshy request approved and submitted on 2026-09-20:

Task ID: `01a0bf53-5316-73be-b556-c82983838f3e` (`image-to-3d`).

- Model: `meshy-t2`, `model_type: smart-topology`.
- Single-image input: `animal-feeder-reference.png`.
- Output: GLB, textured, 2K textures with PBR maps.
- Target: 1,000 triangles, bottom origin.
- Confirmed consumed credits: 15 (5 mesh + 10 texture).

Generation succeeded. The model has one primitive, one material, 1,870 vertices and 1,060 triangles. Source GLB: `tools/meshy-trial/source/animal_feeder.glb`; optimized GLB: `tools/meshy-trial/optimized/animal_feeder.glb`. These source folders are locally retained under the ignored tools directory.

Texture optimization reduced the GLB from 7,522,700 to 2,274,496 bytes with a 1024-pixel limit, preserving geometry. Checksums and texture details are recorded in `optimization-manifest.json`.

Imported as type 154, replacing the runtime placeholder, with a regenerated inventory icon. The importer preserves proportions and grounds the feet: actual bounds are 1.2 m wide × 0.442 m high × 0.609 m deep. The generated shape is lower than the nominal placeholder.

Visual inspection of the imported asset render and in-game preview confirms an open trough and wooden supports. `animal-feeder-preview.png` shows the imported mesh; the full in-game capture is at `tools/meshy-trial/preview/in-game.png`.

Validation: client build succeeded; `construction_geometry`, `vulkan_assets`, and `world_state` all passed. A 120-frame item preview completed with zero reported validation errors.

To inspect interactively:

```sh
./client/preview.sh items --preview-focus 'animal feeder'
```

# Writing item models

Five Meshy T2 Smart Topology models and matching 64 px inventory icons replace
the procedural printing press, bookcase, book, fountain pen and ink bottle.
Generation used exactly **75 approved credits**, with no replacements or paid
remeshing. The five models contain **7,353 triangles** in total.

[Four-angle model review](review/contact-sheet.jpg) · [Generation ledger](manifest.json)

## Scope and budgets

- Printing press (317): 4,000 target / **3,440 actual** triangles, 1,024 px runtime textures.
- Empty bookcase (316): 2,000 target / **1,920 actual**, 1,024 px runtime textures.
- Closed leather-bound book (313): 800 target / **821 actual**, 512 px runtime textures.
- Fountain pen (312): 600 target / **624 actual**, 512 px runtime textures.
- Ceramic ink bottle (309): 500 target / **548 actual**, 512 px runtime textures.

Targets allocate geometry to silhouette and visible mechanical detail. Paper,
coins, pulp, the mould and unfinished pen components retain procedural models.
The bookcase has no permanently modelled contents; player storage is independent.

Generation used `meshy-t2`, `model_type: smart-topology`, triangle topology,
textured GLB, 2K PBR source textures and bottom origin. Each model consumed
15 credits (5 mesh + 10 texturing). All five tasks succeeded on their first
attempt. No adaptive decimation override or subsequent paid remeshing was used.

## References and import

References were generated with the built-in imagegen tool. `manifest.json`
records the complete prompts, reference paths, checksums, item identifiers,
dimensions and generation settings. Sources are in `references/`.

Original GLBs remain in `tools/writing/source` under the existing ignored-source
convention. Texture-optimized copies are in `tools/writing/optimized`. Shipped
YMS meshes, PBR maps and icons are in `client/assets`; build and runtime do not
require Meshy or the source downloads. Existing 222 model records are preserved.

All models passed four-angle review before promotion. Imports preserve source
proportions, scale to the catalogue's longest dimension and use ground-centred
pivots. Actual bounds are in `runtime-validation.json`; catalogue dimensions
remain nominal. The HUD uses rendered icons for these imported items and keeps
procedural icons for the other writing items.

## Reproduce validation and imports

Use Python with NumPy/Pillow and Blender. These commands submit no paid jobs:

```sh
python3 client/scripts/stage_meshy_batch.py --kit writing
python3 client/scripts/promote_meshy_batch.py --kit writing
python3 client/scripts/validate_meshy_batch.py --kit writing
cmake --build client/build -j 4
ctest --test-dir client/build --output-on-failure -R 'construction_geometry|vulkan_assets|world_state|asset_preview|inventory_drag'
python3 client/scripts/capture_writing.py
```

Promotion requires source-checksum-matched visual approval in `qa.json`. The
independent runtime audit checks indices, finite positions/UVs/normals, unit
normals, complete YMS files, grounded pivots, texture limits, icons and hashes.
`renderer-validation.json` records exact Vulkan capture commands and results.

Validation on 22 September 2026: the complete client build succeeded; all five
selected CTest targets passed; the independent asset audit passed 5/5; all five
120-frame in-game captures completed with zero Vulkan validation errors and were
visually inspected. The four-angle renders show complete surfaces and readable
silhouettes. No deployment was performed.

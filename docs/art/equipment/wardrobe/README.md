# Complete fitted wardrobe

All 50 planned wearable variants are shipped for the grey-suit avatar: clothing,
padded cloth, leather, chainmail and plate, each with ten independent slots.
The previous four-piece prototype is superseded by these complete sets.

![Five complete sets and mixed equipment in the client](families.jpg)

![All 50 inventory icons](icons.jpg)

[Walking and attack motion](motion.webp), [mirrors](mirrors.jpg), and
[plate back/side motion review](plate-motion.jpg).

The source-weighted garment surfaces include rim returns to the shared body
seams. This closes neck, shoulder, wrist, waist and ankle edges when pieces of
different thickness are mixed. Left and right limbs use their own measured
surfaces. Headwear uses a measured open shell, hides the supplied hair and keeps
the face and beard visible. Unequipping it restores the original hairstyle.

Cloth has woven surface detail; padded pieces have quilting and additional ease;
leather has fine pebble grain, warm dye variation and burnished edges; mail has ring relief. Plate uses raised
breast/back fields, shoulder caps, knee shaping, a helmet crest, dark edge trim
and flexible joint bands. All pieces use the same player rig and pose. These are
skinned game meshes; there is no cloth simulation or separate rigid-body armour
simulation.

The leather material was refined across all ten pieces after the initial
wardrobe review: the repeating dark bands were removed, grain is finer, and
roughness varies gently across the hide. [Before and after](leather-refinement.jpg)
shows the same in-game pose and lighting. The family and icon sheets above show
this revision; the earlier motion and mirror montages retain the original
leather appearance. Geometry, skin weights and body coverage are unchanged.

Every piece has a worn mesh, body coverage, albedo/normal/ORM maps, a grounded
dropped mesh and an inventory icon. The catalogue, production recipes, worn
slots, armour calculations and persistence already existed and remain in use.
No paid generation was used. The first-person camera and held-item rendering
remain as before.

## Source and rebuild

- `../fitted/designs.json` owns all 50 designs, independently of body topology.
- `../../avatar/grey-body.json` owns the body's measured surfaces and coverage.
- `client/scripts/wardrobe_shapes.py` builds the open head shells, shaped plate
  fields and exact seam returns. Profile budgets reserve triangles for rims.
- `client/scripts/build_fitted_equipment.py` fits, bakes, exports and saves one
  editable Blender file per piece, including all eight player actions.
- Albedo baking uses the shader's base colour through emission so metal colour
  is not incorrectly darkened by the diffuse-only share of its shader.

From the repository root, with Blender 4.5 and Python with NumPy/Pillow:

```sh
blender -b --factory-startup --python client/scripts/build_fitted_equipment.py -- \
  --avatar client/assets/player.yms --profile docs/art/avatar/grey-body.json \
  --designs docs/art/equipment/fitted/designs.json --output tools/wardrobe/runtime
blender -b --factory-startup --python client/scripts/render_item_icons.py -- \
  --assets tools/wardrobe/runtime --output tools/wardrobe/runtime
blender -b --factory-startup --python client/scripts/test_fitted_equipment.py -- \
  --avatar client/assets/player.yms --profile docs/art/avatar/grey-body.json \
  --designs docs/art/equipment/fitted/designs.json --assets tools/wardrobe/runtime \
  --complete --report tools/wardrobe/verification.json
blender -b --factory-startup --python client/scripts/test_wardrobe_materials.py
```

Review the staged exports before copying the seven runtime files per piece to
`client/assets`. Keep `.blend` files and build reports in the art workspace.
The current editable files are in `tools/wardrobe/runtime/worn_ID.blend`.
[Asset hashes](assets.json) identify the shipped revision. The scripts and
profile are the versioned reconstruction source; the art workspace is local.

The client preview's Clothing, Padded, Leather, Chainmail and Plate choices show
complete outfits. Mixed Equipment combines different families on the same body,
including different left/right pieces. All eight clips remain available.

```sh
client/build/bin/yonder_client --asset-preview equipment-fit --avatar-outfit plate
python client/scripts/capture_equipment.py --full --motion-fps 6 \
  --output tools/wardrobe/runtime-captures-new
```

The full capture includes complete motion in all five families and a mixed set,
mirrors for every family/action, and the 50-avatar scene. The separate renderer
benchmark accepts `YONDER_PERF_EQUIPMENT=1` and checks that 50 avatars with all
500 worn pieces are present before reporting frame and GPU timings. Set it to
`bare` for the matching unequipped baseline. The density camera faces all 50
avatars; mirror review uses its separate scene.

## Verification scope

See `verification.json`, `review.json` and `runtime-captures.json` for the final
checks and sampled visual review. Tests cover all 50 bundles, texture/triangle
budgets, exact animated seam attachments, a reshaped/reordered replacement body,
headwear face preservation, and complete independent coverage. Runtime tests
require all 50 pieces and icons and verify shared poses, picking identities and
reflection flags on full outfits.

All 50 pieces passed 977 poses each; maximum measured seam error was below
0.000001 metres. The client captured 1,285 cases with zero Vulkan validation
errors. Visual review sampled the family views, icons, motion and mirrors; it
did not inspect every frame. The six-clip Blender batch contains 54 back/side
views. Five relevant client tests, 25 equipment/combat server tests, the fitting
pipeline and metal-colour regression passed.

The corrected [50-avatar benchmark](fifty-equipped.jpg) ran at 2560×1440 on an
AMD Radeon Pro 5700 XT, with 120 warm-up and 300 measured frames per case. Fully
equipped median/p95 frame times were 16.49/16.93 ms; the bare baseline measured
16.53/16.91 ms. CPU preparation increased from 2.36 to 6.05 ms. This was a local,
vsync-paced comparison with zero validation errors, not a universal hardware
guarantee. Raw timing records are in [performance.json](performance.json).

This delivers the planned wardrobe. Final artistic preference remains subject
to in-game review. Dyes, body morphs, alternate hairstyles, cloth physics and
third-person held-tool attachments are outside this delivery. The broader
server movement-latency release gate is tracked separately in the equipment
plan; adding art assets does not resolve that performance issue.

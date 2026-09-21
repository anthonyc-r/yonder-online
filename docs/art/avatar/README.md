# Grey-suit avatar

The supplied Meshy character replaces the old player and corpse meshes. Its eight
clips are imported as `idle`, `walk`, `run`, `attack`, `swim_idle`, `swim`, `die`
and `craft`. The user identified `01a0c4b8-e7d4…` as attack and
`01a0c49d-e6b3…` as craft. Craft is retained in the asset and inspection controls;
this change does not add a new networked crafting-animation state.

Player attack playback uses the loaded clip's duration (currently 2.542 seconds)
instead of the old 0.7-second timer, so the swing and recovery can finish. The
world-state regression checks both action-triggered and network-triggered
attacks through their late poses, then verifies return to idle or walking.

![Replacement avatar in the client](base.jpg)

[Fitted padded torso and gloves](padded.jpg), [linen alternative](linen.jpg),
and [mirror](mirror.jpg). [Verification record](review.json).

The initial four-piece prototype has now been expanded into the
[complete 50-piece wardrobe](../equipment/wardrobe/README.md). Its current images,
asset hashes and full-outfit checks supersede the prototype equipment images.

## Editable source

Open [avatar-master.blend](avatar-master.blend). Textures and all eight actions
are packed into the file. `Body`, `Head` and `Hair` share the same rig. `Skin`,
`Base suit` and `Hair` materials can be edited independently. `Neck seam` vertex
groups preserve the head connection; `region_*` face attributes identify the
ten worn-equipment regions, including independent left and right limbs.

The generated hair includes some crown geometry. A hidden `Scalp fitting guide`
provides an inner crown for future hairstyle work; its hairline, ear and neck
transitions are **not a finished bald option**. The default hairstyle remains
unchanged in the shipped mesh. New hairstyles/heads need a local art pass, not a
new body or full character. Facial features and beard remain in the source face
texture; they are not supplied as independent facial-hair meshes.

The grey suit is the body surface. There is no hidden bare body or removable
underlying skin layer. Body/facial shape keys and player-facing customisation
controls are not part of this change. Future body variants need corresponding
garment fitting and review. The runtime currently combines the source parts in
one body draw; independent runtime head/hair selection is future work.

## Rig and fitting

The original has 6,799 vertices and 8,469 triangles. Adding shared neck, wrist,
waist and region seams produces 7,924 vertices and 10,411 triangles, keeping the
source silhouette and UVs. Texture maps are capped at 1024 pixels.

The 28-joint source is converted to the established 24 semantic bone indices,
using **this body's bind pose**, not the old body's bone positions. Four leaf
joints (hand tips and toe ends) have the same skin transform as their parents.
The importer checks this over every clip before combining their weights. It
retains all authored animation key times as well as 30 Hz samples, preserving
fast motion between regularly sampled frames.

The supplied walking clip depresses both collarbones roughly 8–10 cm relative
to idle, causing the shoulders to collapse when movement starts. The importer
applies the source-hash-guarded correction in
[animation-corrections.json](animation-corrections.json): raise each clavicle's
inclination to the idle baseline and counter-rotate the upper arm. This retains
the walking shoulder variation, arm swing, bone lengths and lower-body motion.
The other seven clips, bind skeleton, body geometry and clothing are unchanged.
The packed Blender master includes the corrected walk.

![Idle, original walk and corrected walk](walk-shoulders.jpg)

[grey-body.json](grey-body.json) owns the new geometry selections and is guarded
by the avatar hash. The wardrobe designs resolve these named surfaces. Fitting
surfaces use topology-preserving simplification with locked source boundaries;
the dense new body does not need the old body's extra subdivision. The complete
wardrobe reserves triangles for returns to the exact shared body seams; each
ten-piece outfit totals 5,325 triangles. Sleeve ownership excludes torso-weighted
waist patches. Open head shells use the head's measured bounds and preserve the
face while hiding the hairstyle.

The four obsolete Meshy sleeve/boot trials (264, 265, 290, 291) used the old bind
pose and coverage masks and have been replaced with fitted versions. Their history is
retained in git and the local `tools/avatar-replacement/original-assets` backup.
All 50 planned pieces now have fitted versions for this body.

## Rebuild

Use Python with NumPy and Pillow for import and source comparison; use Blender
4.5 LTS for the master, fitting, baking and garment checks. Originals stay in
`/Users/tony/Downloads/Meshy_AI_Man_in_Grey_Bodysuit_biped` and are not modified.

```sh
python client/scripts/import_player_avatar.py \
  --source '/path/to/Meshy_AI_Man_in_Grey_Bodysuit_biped' \
  --output tools/avatar-replacement/runtime

blender -b --factory-startup --python client/scripts/prepare_player_avatar.py -- \
  --assets tools/avatar-replacement/runtime --profile docs/art/avatar/grey-body.json

blender -b --factory-startup --python client/scripts/build_fitted_equipment.py -- \
  --avatar tools/avatar-replacement/runtime/player.yms \
  --profile docs/art/avatar/grey-body.json \
  --designs docs/art/equipment/fitted/designs.json \
  --output tools/avatar-replacement/runtime

python client/scripts/test_player_avatar.py \
  --source '/path/to/Meshy_AI_Man_in_Grey_Bodysuit_biped' \
  --assets tools/avatar-replacement/runtime

blender -b --factory-startup --python client/scripts/test_fitted_equipment.py -- \
  --avatar tools/avatar-replacement/runtime/player.yms \
  --profile docs/art/avatar/grey-body.json \
  --designs docs/art/equipment/fitted/designs.json \
  --assets tools/avatar-replacement/runtime --complete

blender -b --factory-startup --python client/scripts/render_item_icons.py -- \
  --assets tools/avatar-replacement/runtime --output tools/avatar-replacement/runtime
```

After reviewing staged output, copy `player.yms`, `player_dead.yms`, player PBR
maps and all 50 complete worn/dropped/icon bundles into `client/assets`.
Keep the packed master and source manifest with this document. Source Blender
edits should be exported and reviewed as a new source revision; rerunning the
original-GLB importer deliberately rebuilds the original source revision.
It also reapplies the checked-in animation corrections. A changed walking GLB
requires reviewing its correction against the new source hash.

```sh
cmake --build client/build --target yonder_client yonder_vulkan_assets_test yonder_asset_preview_test -j 4
ctest --test-dir client/build --output-on-failure -R 'vulkan_assets|asset_preview|world_state|inventory_drag|protocol'
client/build/bin/yonder_client --asset-preview equipment-fit --avatar-outfit base --avatar-clip idle
python client/scripts/capture_equipment.py --fitted --motion-fps 10 --output tools/avatar-review-new
```

## Verification and remaining art work

The source-comparison check samples every supplied clip, including times between
exported keys, and checks modular face coverage and the grounded corpse. The
walk is intentionally different from the GLB: 65 sampled poses check shoulder
inclination against idle, unchanged arm orientations and unchanged gait. The
garment check verifies every boundary at 977 poses per piece, slot budgets,
weight ownership of hand coverage, and changed/reordered-body regression cases.
The client asset test checks the actual shipped garment skeletons and coverage.

The initial resident Vulkan capture session completed 365 fitted/mirror captures
with zero validation errors; a separate session captured the bare base in all
eight actions, also with zero errors. Five relevant CTest targets and the
synthetic wearable-pipeline regression passed. Visual review sampled close-ups
and the eight-clip contact sheet; it did not inspect every captured frame.

After the shoulder correction, a targeted client session captured 38 walking
poses/outfits including the mirror, with zero validation errors. Eight separate
base captures compare idle and three walking poses before/after. Sampled base,
padded, linen and mirror views confirm the corrected silhouette. The attachment
check passed again for all four pieces at 977 poses each; `vulkan_assets` and
`asset_preview` also passed. [Walking capture record](walk-runtime-captures.json).

The checks above record the initial avatar/prototype delivery. Current full-outfit
motion and 50-avatar evidence live in the wardrobe guide. A bald avatar, body
morphs and facial animation remain outside this implementation.
See [the equipment plan](../../equipment-plan.md).

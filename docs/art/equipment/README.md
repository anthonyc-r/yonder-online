# Wearable asset production

> **Current delivery:** All 50 fitted pieces are complete. Use the [wardrobe guide](wardrobe/README.md) for current sources, rebuild commands and evidence. The Meshy workflow below is historical.

> **Plan update:** The Meshy garment trial was rejected in close-up review.
> Previous visual acceptance is superseded. Follow [the current plan](../../equipment-plan.md); no further Meshy garment generation is planned.

The runtime and offline pipeline retain `client/assets/player.yms`: its 24-bone
hierarchy and seven clips are the canonical contract. Generated rigs are not
accepted. Meshy does not accept an existing skeleton through its rigging API;
bind each reviewed garment locally instead.

## Paid generation gate

`trial.json` contains the four references, SHA-256 hashes, exact generation
settings and a **60-credit ceiling**: four textured T2 Smart Topology GLBs at
15 credits each, with **zero paid replacements**. The user approved this ceiling;
all four jobs succeeded and consumed exactly **60 credits**. Their task IDs,
charges, source URLs and hashes are recorded in the ledger. Local fitting and
sampled-pose review have passed for all four sources and three opposite limbs;
see [review evidence and limits](reviews/README.md). No additional Meshy spending
is authorised.

Trial pieces: clothing torso (243), leather left arm (264), chainmail left hand
(276), plate left foot (290). Each request uses its corresponding PNG reference,
Meshy T2, single-image Smart Topology, triangle topology, textured GLB and 2K PBR
source textures. Do not use Meshy's automatic rigging as an existing-rig fit.

After all four pass fitting, inspect every animation and a mixed outfit at the
neck, shoulders, wrists, waist, knees and ankles. Only then prepare references
and a separate exact credit ceiling for the remaining 26 source shapes. A full
batch has six source shapes per family (head, torso, left arm, hand, leg, foot).
Derive the four right limbs offline. Paid retries require a separate ceiling.

The remaining 26 references and exact settings are prepared in `bulk.json` and
illustrated in `bulk-references.md`: **390 additional credits**, with no paid
replacements. No bulk generation request has been submitted.

## Fitting and import

Use Blender's bundled Python/NumPy. Source GLBs and review `.blend` files belong
in the art workspace; ship only runtime meshes, coverage and textures.

1. Inspect the generated GLB against the canonical body. Fit and clean the source
   in Blender; remove unwanted skin, duplicate surfaces, caps and intersecting
   parts. Preserve openings and thickness where their silhouettes require it.
2. Write an explicit fit JSON with `rotation_degrees`, three-component `scale`,
   `translation` in game metres, and `maximum_skin_distance` (default 0.2 m).
   The importer fails on distant surfaces; it does not claim automatic fitting.
3. Run:
   ```sh
   blender -b --python client/scripts/fit_wearable.py -- \
     --source /absolute/path/source.glb --type 243 \
   --transform /absolute/path/fit.json --output /absolute/path/output
   ```
   For a rebuild, use `--batch manifest.json --output /absolute/path/output`.
   The JSON array contains `source`, `type` and `transform` for each garment;
   one Blender process performs all fits and bakes.
4. Review the saved scene. Its canonical armature contains all seven actions.
   Review deformation through each entire action and combinations with the
   other trial pieces. Correct source geometry or weighting and reimport as
   needed. Record each correction; never approve from a bind-pose image alone.
5. Derive opposite limbs, for example:
   ```sh
   blender -b --python client/scripts/wearable_assets.py -- \
     --mirror /absolute/path/worn_264.yms /absolute/path/worn_265.yms
   ```
   This reflects geometry and normals, aligns opposite bind origins and bone
   axes, reverses winding, remaps Left/Right joints, recomputes coverage, copies
   PBR atlases and makes a dropped mesh. The canonical bind pose is asymmetric;
   a global X reflection alone is insufficient. Supply `--fit opposite.json`
   for reviewed opposite-side `hide_body_triangles` coverage corrections.
6. Validate and render icons:
   ```sh
   blender -b --python client/scripts/wearable_assets.py -- \
     --validate /absolute/path/worn_243.yms --slot torso
   blender -b --python client/scripts/render_item_icons.py -- \
     --assets /absolute/path/output --output /absolute/path/output --only worn_243
   ```
7. Copy approved runtime outputs into `client/assets`. Keep source/review files
   and reports with the ledger. Capture the equipped avatar using the client's
   `--asset-preview equipment` scene and the 50-player `equipment-density`
   scene, including Vulkan validation and timing output.
   `capture_equipment.py --output /absolute/path/empty-review-directory` captures
   the mixed trial and paired trial limbs at three poses in each clip. Add `--full` for every family
   and the 50-player run. It refuses missing bundles or failed Vulkan validation;
   review its captures before marking seams/deformation approved.

The capture script starts **one client process** for the entire manifest. Assets
and renderer remain resident while outfits and poses change. Each case waits
for assets, at least six successful frames and 150 ms for mirror refreshes. The
manifest format is `scene outfit clip seconds frames "output.bmp"`, accepted by
`--avatar-captures`. PNG export uses four workers after the renderer exits.
A 42-pose trial took 14.14 seconds rendering and 21.57 seconds including export
with zero Vulkan validation errors. The final geometry capture, run alongside
Blender, took 17.35 seconds rendering and 30.97 seconds including export.
Use one Blender process for all requested review clips as well.
`review_wearables.py --rig /art/worn_243.blend --assets /art/runtime
--types 243 264 265 276 277 290 291 --output /art/review` captures all seven clips
at three poses from four sides in one session. It uses the exported normals and
tracks the animated bounds, keeping attacks, swimming and death inside the frame.

Fitting supports explicit `allowed_joints`, a cross-section `cage`, and ordered
`weight_slices` (`at`, `joint`, optional `weight_axis`, default Y). Continuous
torso slices prevent its inner and outer cloth surfaces receiving inconsistent
nearest-body weights. Imported split normals are recalculated after fitting;
atlas alpha is opaque because garment openings are geometry. The Blender review
rig checks sampled world matrices against all seven canonical clips.
`remove_inner_shell` removes redundant inward-facing surfaces from an explicitly
reviewed cloth source. The renderer is two-sided; retaining a duplicate inner
shell can cause it to cross the outer surface during animation.
Explicit `joint_caps` add small opaque lining surfaces where the original body
has no closed skin beneath its authored clothing. `hem_blend` binds the bottom
of a torso garment toward the corresponding thighs, preserving coverage during
raised-leg poses. These additions count against the same triangle budget.

Runtime bundles use `worn_ID.yms`, `worn_ID.coverage`, three
`worn_ID_{albedo,normal,orm}.png` atlases, `dropped_ID.yms`, and
`icon_worn_ID.png`. The albedo is also embedded in YMS. Coverage has one byte per
original body triangle; only reviewed covered surfaces are hidden. Face, hands,
uncovered skin and base modesty coverage must remain. The existing avatar has
an authored hat and cloak: these require explicit coverage/fitting review,
particularly when a generated torso sits inside its existing cloak silhouette.

Per-piece triangle ceilings are 600 head, 1,000 torso, 600 each arm, 400 each
hand, 600 each leg and 500 each foot: 5,800 for a complete outfit. Atlases are at
most 1,024 square for torsos and 512 for all other pieces. Original Meshy 2K
textures are source material only. Report hashes cover runtime mesh, coverage,
PBR atlases and dropped mesh; visual review remains pending until captures pass.

## Pipeline checks

`test_wearable_pipeline.py` creates a temporary synthetic sleeve from the
canonical body, exports/imports a GLB, fits and binds it, bakes textures, checks
all seven review actions, and validates the opposite-limb output. It never
ships test geometry. This checks the machinery; it does not approve Meshy art.

Runtime regression tests check that every garment shares one pose with the
body, equipment swaps preserve animation time, coverage does not remove
uncovered triangles, invalid skeletons are rejected, and limb compatibility
and picking identities survive assembly.

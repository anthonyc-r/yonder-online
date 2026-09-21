# Fitted garment prototype (historical)

> The current [complete 50-piece wardrobe](../wardrobe/README.md) supersedes these prototype images and commands. `designs.json` now contains the complete current designs; use the wardrobe guide and grey-suit profile to rebuild them.

> The shipped avatar and these four prototypes now use the [grey-suit replacement](../../avatar/README.md). The images and original-body commands below record the earlier prototype; use the new avatar guide for current rebuilds.

This replaces the Meshy garment experiment. No paid generation is used. The
current prototype contains a linen torso (243), padded torso (253), and mail
gloves (276/277), authored from reviewed surfaces of the existing avatar.
It demonstrates attachment and a reusable production method, not final character
art. The current character still has its low-poly hands, face and proportions.

![Fitted padded torso and gloves on the current avatar](padded.png)

[Linen alternative](linen.png), [walking and attack motion](motion.webp),
[mirror](mirror.png), and [icons](icons.png). Blender reviews:
[front](front.png), [back](back.png), [left](left.png), [right](right.png).

## Separate designs from bodies

`designs.json` contains named garment regions, material, ease, trim and surface
refinement. It contains no original-avatar triangle IDs or skeleton offsets.
`original-body.json` contains the old avatar's source regions, coverage and
anatomical exceptions. Its SHA-256 guard rejects an accidentally changed avatar.
The two hands are built independently from their actual surfaces and weights.

For a replacement avatar:

1. Author/import a clean, modest base body, preferably on the existing 24-bone
   skeleton so the seven clips remain usable. A different skeleton needs a
   deliberate animation retargeting and runtime-contract change.
2. Create a body profile defining the same named regions, real wrist/neck/waist
   seams and removable base layers. A Blender source with named face groups is
   preferable to inferring anatomy from imperfect skin weights. Record its hash.
3. Rebuild the same garment designs with `--avatar` and `--profile` pointing to
   that body. Refine the silhouettes against it and regenerate coverage, UVs,
   texture bakes, dropped models and icons. Dense source regions will need an
   optimised fitting surface to stay within the existing triangle budgets.
4. Run attachment verification and close-up visual review again. The prototype
   test covers altered proportions and reordered triangles; it does not certify
   automatic fitting to an arbitrary future character or differently rigged body.

The old profile reuses the authored shirt surface and removes its cloak, belt,
pack and related accessories when a torso is equipped. It is not a reconstructed
anatomical base body. Avoid spending further art-polish effort on this body before
the planned avatar replacement. Future plate shapes and distinctive garment cuts
need explicit modelling in addition to these surface templates.

## Construction and seam correction

Skin weights come directly from the source surface. Interior triangles can be
refined and gently relaxed. Original boundary edges and their endpoint weights
remain intact: subdividing a skinned edge with varying weights changes its motion
and can open a gap against the original coarse body. The regression check caught
that issue; the corrected exports follow their source seams with only the
intended material offset (3 mm gloves; 6 mm linen; 12 mm padded cloth).

The original right-hand skinning includes two long forearm triangles. The body
profile excludes them from the glove, preventing a strip of mail extending up
the arm. This exception belongs to that avatar, not to the glove design.

Surface materials are Blender node materials baked into the existing PBR atlas
format. Details use rest-space metres rather than depending on UV packing. Atlas
sizes and full-outfit triangle budgets remain those in the original plan.

## Rebuild and inspect

Run from the repository root (use the installed Blender executable):

```sh
blender -b --python client/scripts/build_fitted_equipment.py -- \
  --avatar client/assets/player.yms \
  --profile docs/art/equipment/fitted/original-body.json \
  --designs docs/art/equipment/fitted/designs.json \
  --output tools/equipment-fitted/runtime

blender -b --python client/scripts/test_fitted_equipment.py -- \
  --avatar client/assets/player.yms \
  --profile docs/art/equipment/fitted/original-body.json \
  --designs docs/art/equipment/fitted/designs.json \
  --assets tools/equipment-fitted/runtime \
  --report tools/equipment-fitted/verification.json

blender -b --python client/scripts/render_item_icons.py -- \
  --assets tools/equipment-fitted/runtime --output tools/equipment-fitted/runtime \
  --only worn_243 worn_253 worn_276 worn_277

client/build/bin/yonder_client --asset-preview equipment-fit \
  --avatar-outfit fitted --avatar-clip walk
```

Copy the reviewed `.yms`, `.coverage`, PBR and icon bundles into `client/assets`
before running the client. Keep source `.blend` files and construction reports
in the art workspace. `fitted-linen` selects the alternative torso. The direct
scene shows the avatar close enough to inspect wrists; scene `equipment` also
supports these outfits for mirror review. No first-person camera change is made
to normal gameplay.

The direct preview frames posed vertices automatically, including root motion.
Free flight temporarily overrides framing. This inspection-only work does not
add vertex traversal to ordinary gameplay movement. A regression checks that
swimming at several points in the clip keeps every equipped vertex on screen.

`capture_equipment.py --fitted --motion-fps 30 --output <empty-directory>` records
complete canonical motion, sampled linen poses and mirrors in one resident
client session. Capture batches omit the inspection UI. The ordinary interactive
preview retains outfit controls, animation controls and free flight.

## Acceptance scope

Attachment verification examines exported geometry through all seven clips at
30 Hz (704 poses per piece), plus a synthetic body with changed proportions and
reordered triangles. This is a structural check, not visual art approval.
Final evidence and remaining limitations are recorded in `review.json` alongside
the review images. Full outfits, new body topology and held-tool visual overlap
remain outside this prototype's acceptance. Inventory coexistence is covered by
the existing held/worn slot tests.

The client build and relevant protocol, inventory drag, Vulkan asset and preview
tests passed. The 732-capture Vulkan session reported zero validation errors.
Its fixed-camera swimming view was superseded by a targeted 142-capture run with
automatic framing, also with zero validation errors. Raw captures remain under
`tools/equipment-fitted`; their hashes and session manifests are retained here.
Icon rendering now gives each embedded atlas a distinct temporary filename,
avoiding texture reuse between different assets in one batch.

Follow [the current implementation plan](../../../equipment-plan.md) for the
replacement body, wardrobe expansion and remaining release validation.

# Visible equipment implementation plan

Updated 2026-09-21 after completion of the grey-suit avatar's wardrobe.

## Delivered

The detailed avatar, all eight supplied animations, editable Blender master and
fitting profile are implemented. Walking shoulder posture and attack playback
have been corrected and accepted by the user. See [the avatar guide](art/avatar/README.md).

All **50 planned wearable variants** now ship: ten independent slots for each of
clothing, padded cloth, leather, chainmail and plate. Each has a fitted worn mesh,
coverage mask, PBR maps, grounded dropped model and inventory icon. These replace
the four-piece prototype and obsolete Meshy trial assets. No further paid
Meshy generation was used or is planned.

[The wardrobe guide](art/equipment/wardrobe/README.md) contains the current images,
source/rebuild instructions and verification records. Designs remain separate
from body-specific geometry. A replacement body needs a reviewed profile and
fitting pass; the pipeline does not claim automatic fitting to arbitrary bodies.

The pieces use source weights and seam returns at shared boundaries. Independent
left/right geometry follows the actual asymmetric bind pose. Open head shells
hide hair and retain the face. Plate fields are shaped around flexible joints;
cloth, quilting, leather grain and mail rings use baked surface detail. The
complete outfits remain within the 5,800-triangle allocation and 1,024-pixel torso /
512-pixel smaller-piece texture ceilings.

## Verification

The wardrobe test requires all 50 pieces. It checks complete independent body
coverage, preserved faces, anatomical sleeve/hand ownership, connected garment
surfaces, source-weighted seams through all eight clips at 30 Hz, texture and
triangle budgets, grounded dropped models, and a reshaped/reordered body fixture.
Runtime regressions require all 50 assets and icons and check full-outfit pose
sharing, picking, reflection flags and animation continuity.

Client captures cover all five families, mixed left/right equipment, all eight
clips and mirrors. Blender views supplement the front-facing client captures.
The 50-avatar renderer benchmark has an explicit fixture containing all 500
worn pieces. The wardrobe review record records actual results and the limits of
sampled visual review; generated output alone is not treated as art acceptance.

Equipment and combat server regressions are retained. Protocol 40, existing
crafting/production, ten worn slots separate from held items, appearance fencing,
quality, struck-part armour, wear, mirrors, Strength and encumbrance remain in
place. See [equipment and Strength](equipment-and-strength.md).

## Remaining release work

The planned wardrobe assets are delivered. Final artistic preferences can be
refined from in-game feedback. This is not a declaration that every broader
release gate has passed:

- Restart/reconnect/transfer/death and complete production-chain acceptance must
  stay part of coordinated release validation.
- Earlier representative 500/2,000-player server workloads missed strict movement
  latency targets. The wardrobe asset work does not change server scheduling;
  those performance issues and reruns remain a separate release gate.
- Head/hair variants, body/facial sliders, dyes, jewellery, cloth physics,
  quality-specific meshes and third-person held-tool attachments are deferred.

The first-person camera and held-item rendering remain unchanged. The shared
seams and modest grey base suit remain available under unequipped regions.

## Historical work

The original Meshy trial consumed 60 credits; its fit was rejected in close-up
review. The proposed additional 390-credit batch was cancelled. The subsequent
four-piece fitted prototype proved the local production method and migration
to the detailed avatar. Historical prototype images and reports remain in
`art/equipment/fitted`; current wardrobe evidence is in `art/equipment/wardrobe`.

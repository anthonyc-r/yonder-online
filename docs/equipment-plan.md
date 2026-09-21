# Visible equipment implementation plan

This is the current plan, updated on 2026-09-21 after the user rejected the
Meshy trial's glove alignment and torso fit. The original gameplay scope is
unchanged; the garment production method below supersedes the Meshy batch plan.

## Current decision

Build garments against the existing avatar in Blender, preserving its 24-bone
skeleton and seven animation clips. Establish explicit body surfaces and shared
slot boundaries; derive close-fitting pieces from those surfaces and their skin
weights, then author each material family's silhouette and details. Reconstruct
missing body surfaces where the existing outfit provides no underlying body.
Do not generate or purchase the remaining Meshy garments. The 60-credit experiment
is historical; the proposed additional 390-credit batch is superseded.

The user also intends to replace the low-poly avatar. Garment designs must be
separate from avatar-specific surface regions and fitting measurements. A new
body receives a reviewed profile, then the same designs are regenerated/rebound.
Retain the existing skeleton if practical; changing it requires explicit
animation retargeting. Do not hard-code the old avatar's triangle indices in
garment designs or assume that arbitrary topology changes can fit automatically.
Use the current avatar to prove the workflow, not as a permanent art constraint.

## Stages and acceptance

1. **Fitted prototype — complete.** Inspect the original body topology and
   authored outfit. Build a torso and left/right gloves directly against it,
   retaining exact weights where geometry corresponds. Define wrist, neck, waist
   and shoulder boundaries, coverage and modesty. Export worn models, dropped
   models and icons using the existing runtime format. Keep the original avatar
   recoverable and unchanged during the prototype.
2. **Prototype fit review — complete with limits.** Show close-up hands and torso in the actual
   client and Blender. Check complete motion through all seven clips, visible
   wrist attachment, mixed-piece seams, uncovered skin, held-tool compatibility,
   shadows and mirrors. Use a resident preview and batch offline rendering.
   Passing codecs, skeleton checks or distant screenshots is not art acceptance.
   Fix visible failures before expanding; record remaining limitations honestly.
   Attachment tests passed at 704 poses per piece, with 84 Blender views and
   complete runtime motion captured. Visual review sampled close-ups and contact
   sheets; held-tool overlap and final art remain pending. Evidence is in
   `art/equipment/fitted/README.md` and its `review.json`.
3. **Replacement avatar and modular kit — next.** Establish
   the higher-detail base avatar before polishing a full wardrobe on the old
   model. Prefer its existing skeleton and animations; create a new reviewed body
   profile and refit the unchanged designs to prove migration on the actual new
   topology. Establish clean base coverage
   and reusable templates for all ten slots, with independent left/right limbs.
   Author everyday cloth, padded cloth, leather, mail and articulated plate.
   Use textures for weave, quilting, rings and surface detail; use geometry for
   silhouettes, cuffs, hems, straps and plates. Fit each side to its actual bind
   geometry rather than assuming a symmetric pose. Keep 6,000 triangles per full
   outfit, torso textures <=1024 and smaller textures <=512. Review and polish
   the shapes; procedural output alone is not a quality guarantee.
4. **Gameplay and persistence — implemented, regression verification retained.**
   Protocol 40/u16 item IDs; ten worn slots separate from held items; appearance
   fencing; atomic equipment commands; cloth/leather/metal production; offline
   tanning and drying; quality, struck-part armour and wear; craftable mirrors;
   Strength training/decay and cached encumbrance. See equipment-and-strength.md
   and protocol/messages.md. Preserve existing tests and resolve new regressions.
5. **Release validation — incomplete.** Full outfit and mixed-piece motion
   reviews, reconnect/transfer/death checks, complete production chains, strength
   edge cases, Vulkan mirrors and 50-equipped-avatar GPU benchmark. Repeat the
   representative 500/2,000-player workloads after any relevant changes. Earlier
   runs had bounded queues but missed strict movement latency targets; this is
   an open performance acceptance issue, not a passed benchmark.

## Progress record

- Existing runtime, crafting and Strength implementation retained.
- Meshy trial visual acceptance superseded by the user's close-up evidence.
- Fitted prototype complete; no further paid generation authorised or planned.
- Linen/padded torso and both mail gloves built with avatar-specific profiles
  separated from reusable designs. Original seam edges are retained after a
  motion regression exposed gaps from boundary subdivision.
- Exported attachments verified across 704 poses per piece; synthetic body
  proportion and triangle-order migration verified. Actual replacement-body art
  and fitting remain pending.

The first-person camera remains. Dyes, jewellery, extra body shapes, cloth
physics and quality-specific meshes remain deferred.

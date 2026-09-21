# Trial fitting review

> **Plan update:** The Meshy garment trial was rejected in close-up review.
> Previous visual acceptance is superseded. Follow [the current plan](../../../equipment-plan.md); no further Meshy garment generation is planned.

The four paid sources and three locally derived opposite limbs are accepted at
the sampled poses below. Exactly 60 Meshy credits were consumed, with no paid
replacements. The original 24-bone avatar and its seven clips remain unchanged.
This closes the initial sampled fitting trial; it does not mark all 50 pieces or
the overall feature complete.

![Equipped avatar in the runtime mirror](mirror.png)

## Visual evidence

Blender captures cover idle, walk, run, attack, swim_idle, swim and die at 10%,
50% and 90% of each clip, from four sides (84 images). The contact sheets were
inspected for connected limbs, coverage, deformation and mixed-piece seams:
[front](front.png), [back](back.png), [left](left.png), [right](right.png).

Vulkan captures cover the same 21 poses with the four source pieces and with
all seven trial pieces (42 images): [independent left limbs](mixed.png) and
[paired limbs](trial-paired.png). The equipped avatar, surroundings and shadows
appear in the mirror. These captures reported zero Vulkan validation errors.
[All seven icons](icons.png) were separately inspected after the final export.

No major clipping, disconnected limbs or unintended coverage holes were visible
in these sampled views. Sampling cannot establish that every interpolated frame
is intersection-free. Full outfits and their additional seams remain untested.
The glove's fine mail detail is subdued at icon distance; geometry acceptance
does not imply that all material families are equally readable at every scale.

## Fitting corrections

- Rebound all pieces to the canonical hierarchical skeleton; kept glove and boot
  weights rigid to their matching hand and foot joints.
- Used a sleeve cage and continuous joint weights to fit shoulders and elbows.
- Aligned mirrored limbs to the avatar's asymmetric bind pose, remapping joints,
  normals and winding. Corrected coverage separately on each side.
- Removed covered authored accessories and redundant inner cloth surfaces;
  retained uncovered skin and modesty coverage.
- Added budgeted lining at open joints and blended the torso hem toward the
  thighs to retain coverage during raised-leg poses.
- Recalculated normals, baked opaque PBR atlases and corrected normal-map
  handedness. Tracked animated camera bounds for complete review framing.

Final triangle counts: torso 774; sleeves 592 each; gloves 400 each; boots 500
each. Torso atlases are 1024 pixels; smaller pieces are 512. Each source and fit
is recorded in [the trial ledger](../trial.json). Final runtime, coverage,
dropped-model and icon hashes are in [assets.json](assets.json). Capture hashes
and source hashes are in [blender.json](blender.json) and [vulkan.json](vulkan.json).
The torso icon was regenerated after the Vulkan session; its final hash is in
the asset report, with the historical capture hashes preserved.

## Verification and efficiency

One resident client process renders the whole queue, retaining its renderer and
asset cache. Four workers export lossless PNGs after rendering. A 42-pose run
took 14.14 seconds rendering / 21.57 seconds total. The final geometry run,
concurrent with Blender, took 17.35 / 30.97 seconds. Both had zero Vulkan errors.
Blender also fits and reviews multiple variations in one process.

The client build, 550 server EUnit tests, PostgreSQL integration (including
offline processing and restoration), and synthetic fitting pipeline passed.
All 22 client tests passed across the suite and one isolated rerun: world_state
hit its 10-second asset-loading timeout during concurrent rendering, then passed
alone in 7.60 seconds. The real torso exercised the final inner-shell correction
and was visually reviewed after rebuilding.

## Remaining release work

The remaining [26 references](../bulk-references.md) and exact generation settings
are prepared in [bulk.json](../bulk.json): **390 additional credits**, zero paid
replacements, approval pending. These sources provide the remaining 43 runtime
pieces after opposite limbs are derived. Full-outfit captures and the 50-equipped
nearby-player GPU benchmark require those assets.

The representative 500/2,000-player server runs completed with bounded queues,
no checkpoint failures and Strength training for every player. Same-host movement
latencies still missed the existing strict acceptance thresholds: p95/p99 were
53.7/58.5 ms at 500 players and 103.1/119.4 ms at 2,000, against 50/100 ms targets.
These are diagnostic local results, not a completed capacity qualification.

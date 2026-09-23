# Underground mining

Mining extends the existing four-metre surface grid with persistent underground
sections. Select a metal pickaxe and right-click exposed rock to **Open mine**.
A flat approach descends one metre per tile; a slope with sufficient cover opens
horizontally. Completed entrances cut the rendered terrain and are entered by
walking. Surface ore foraging and existing smelting remain the starting route.

Inside, right-click a wall to mine forward, upward or downward. Ramps change
height by one metre; every section has three metres of headroom and at least a
metre of separating rock. Start side branches from level sections. Compatible
passages join; vertically separated passages remain separate floors. The server
resolves movement, wall clearance, interactions and object elevation.

## Extraction and geology

Ordinary rock takes 40 completed swings, each yielding 20 kg. At full stamina a
swing takes 15 seconds for a novice using a sound 10 QL iron pickaxe, rising to
30 seconds at zero stamina. Higher Mining skill and effective pickaxe quality
reduce the base time towards 7.5 seconds. Flavoured log messages mark each fifth
of the excavation and the final breakthrough. Unfinished excavations remain
hidden; continue working the same surface tile or tunnel wall. The selected tool
wears and Mining improves. Queued actions use the existing queue limits.

Iron, copper, tin, silver, gold, lead and limestone occur in deterministic,
connected veins. A world has an immutable seed, generation version and captured
bedrock reference. Version 1 generation parameters live in
`server/src/yonder_mining_config.erl`: 64×64-tile neighbourhoods, 32-metre depth
bands, 4–12 cells near the surface increasing to 8–24 at 128m, and 800–1,600 kg
per shallow cell increasing to 1,600–3,200 kg. Quality uses `1 + 99 × U^p`, with
`p` falling from 3 to 1 over the same depth range.

The quality of each output rolls at 70–100% of the lower of Mining skill and the
vein's fixed quality, clamped to the usual quality range. A 12 QL vein cannot
produce more than 12 QL even for a master miner. Tool quality affects time/wear.
Ore sections become passable only after exhaustion. Interruption, restart,
collapse and clearance never replenish a reserve.

Surface **Prospect** reports mineral types and rough depth within 32m.
Underground mineral searches report the nearest remaining signal, broad bearing,
above/below and a distance band. Skill 30 adds eight-way bearings and quality
bands; skill 70 narrows distance to four-metre bands and estimates quality within
±5. Results use deterministic bands, so repetition cannot average away noise.
Examine exposed faces for mineral, reserve and quality bands. Exact reserves and
undiscovered geology remain server-side.

## Working and maintaining a mine

Carry a lit candle while selecting the pickaxe, or place candles, campfires and
furnaces. Existing fuel lifetimes apply. Light spreads through connected open
sections, and solid rock separates floors. Daylight fades below the entrance
banks; enclosed shafts have dark, damp rock with warm local illumination from
carried and placed lights. Chipped stone lips, retaining posts and fractured
rubble replace the plain excavation boxes. Drops, storage containers, furnaces,
anvils and death spills retain their floor identity. Surface terrain, swimming,
weather and surface interactions do not apply through the rock.

Install a support using an active mallet or metal hammer, two logs (40 kg) and four
large nails (0.2 kg in iron-equivalent mass). The action remains visible on an open,
unsupported section even without materials, naming the first missing ingredient
(logs before nails). Repair likewise shows its missing logs. Support frames span
across the shaft in every excavation direction.
It protects its section and directly connected neighbours for 90 real-world days.
The final 30 days show deterioration. Repair with a mallet and one log (20 kg) to
restore the full lifetime. Installed supports use this lifecycle instead of
ordinary item decay.

Unsupported passages warn with cracks and a ten-minute deadline. Sufficient
support cancels that warning; expiry or removal starts the same period. Collapse
blocks the section with rubble, leaves a standing pocket, injures nobody and
preserves stored items. Clear from either side using a pickaxe (two minutes) or
bare hands (ten minutes). Clearance yields no resources and gives a fresh warning
period. Deadlines are real timestamps and overdue collapse applies after offline
periods, before movement into the section is allowed.

## Storage and rollout

SQL migration `015_mining.sql` is additive. It captures existing bedrock including
terrain overlays; newly imported chunks are captured once by a trigger. Existing
players and items default to surface floor zero. Protocol **24** must be deployed
on server and client together.

Mining is enabled by default. Set `{mining, #{enabled => false}}` in the `yonder`
application configuration to disable it. Apply the migration when upgrading a
world. Do not change version 1 generation
parameters for a world that has already discovered geology.

Mine sections reuse revisioned durable object storage and the economy command
journal. A swing commits tool wear, reward, skill, remaining reserve and geometry
as one transaction. Canonical geological-cell and occupied-height claims prevent
competing excavation directions from claiming the same reserve. Source/neighbour
revisions participate in the transaction, including across horizontal regions.

Only discovered sections are stored and streamed. Existing bounded object pages,
chunk revision invalidation and region ownership apply. Object activation retains
the existing 4 MiB-per-chunk budget; immutable bedrock reference pages use a
bounded 81-page halo, shared accounting and eviction with their last owner.
Movement uses a per-tile section index instead of scanning the network. Very dense
vertical construction is still subject to the existing object-chunk admission
budget; this implementation does not introduce independently streamed vertical
pages.

## Verification

From the repository root:

```sh
(cd server && rebar3 eunit)
cmake --build client/build -j 4
ctest --test-dir client/build --output-on-failure
python3 server/scripts/test_mining_integration.py
python3 server/scripts/test_mining_tcp_integration.py
python3 server/scripts/test_expansion_integration.py
```

The SQL fixture uses two miners on a region seam, retries the winning command,
injects a transaction failure, checks reserve/inventory rollback and verifies
frozen bedrock. The TCP fixture walks two sessions into and down a mine, validates
prospecting/context isolation, crosses a regional ownership boundary, reconnects
and walks back out. The client suite includes mine geometry and picking checks.
See the [Vulkan guide](../client/README-vulkan.md#checks) for current graphical
checks. The old mine-gallery framebuffer checks were retired with the previous
renderer; the geometry checks do not certify equivalent visual coverage.

Unit coverage includes deterministic mineral fixtures, connected veins, quality
ceilings, sloped entrances, separated floors, joining, collapse/clearance,
support repair and expiry, stable/depleted prospecting, protocol privacy,
checkpoint/death/spill floor identity, shared reference eviction and indexed movement in a
10,000-section network. The network and geometry tests are automated checks;
a two-person interactive client walkthrough remains a rollout check.

Underground settlements, flooding and ventilation are deferred.

## Goldsmithing integration

See [Goldsmithing](goldsmithing.md) for rare mining rewards, permanent gemstone settings,
independent cosmetic accessory lists, protocol 46 and the end-to-end database fixture.

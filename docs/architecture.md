# Yonder architecture

Read this before changing the world, terrain, protocol, or client map rendering.
The binary protocol lives in [`protocol/messages.md`](../protocol/messages.md) — do not duplicate it here.

## Authority

The Erlang server is authoritative. The Ogre client is a dumb renderer and input sender: it predicts surface movement against loaded walls and trees, then reconciles sequenced server poses continuously by replaying recent input. All digging, filling, crafting, inventory, and visibility are decided on the server.

## Coordinate system

- World X increases east, Y increases north. Positions are in **tile units**.
- Each tile edge is **2 m**. Corner `(cx, cy)` is at world `(cx, cy)`. Tile `(tx, ty)` occupies `[tx, tx+1) × [ty, ty+1)`.
- Heights are **50 cm steps** on the wire and in server state; the client converts to metres for Ogre (`Y` up, north is `-Z`) with `metres = height * 0.5`.
- Map size comes from the crafted `.ymap` (`u16` width and height, independent). The shipped default is 512×512 tiles. Corner grid is `(W+1) × (H+1)`.

## Terrain

Each corner is `{Height, Material, RockHeight}` on the server (50 cm steps).

- Height range: −2000 … 20000 steps (−1 km … 10 km). Dig and dump change height by **one step (50 cm)** (or snap to the rock layer).
- Digging always hits the nearest corner of the target tile; it never skips to another corner.
- A shovel cannot dig a corner already on the rock layer. Filling does not raise the rock floor.
- Face material is the majority of the four corners (tie → north-west).
- Base terrain is a crafted [`.ymap`](map-format.md), authored in the native map editor. The editor can fill from parametric noise, then paint. Dig/fill at runtime still change height by 50 cm over that base.

The client never receives rock height. It stores `{height, material}` only.

## Regional simulation

`yonder_world` runs once per active 256 × 256 tile region (8 × 8 chunks).
`yonder_region_sup` supervises independent workers; the spawn region retains the
registered `yonder_world` name for administrative compatibility. Each worker owns
its players, intent table, condition/action timers, checkpoints, local indexes,
resident terrain and object replicas. Sessions address that worker directly.

`yonder_router` loads the world/runtime once, activates regions and routes bounded
login requests. It also owns the shared public-player grid, chunk subscriptions,
climate and capped stride-16 distant overview. A regional restart changes that
region's incarnation and affected players' life fences; it does not advance the
VM runtime or replace other workers. Router/shared-infrastructure failure follows
the supervised whole-runtime recovery path.

Player AOI uses a shared **25-tile occupancy grid**. Each region publishes only
to its own observers, querying the 3 × 3 grid neighbourhood. Replicas contain
public poses and names; inventories and condition state stay with the owner.
Publication is 10 Hz within 25 m and 5 Hz out to 50 m. Each observer remembers its
last delivered pose so a stopped player remains correct across visibility tiers.
Subscriptions and replica removals include the owning PID, fencing old cleanup.

Crossing a region boundary pauses that session's existing bounded command FIFO
and coalesces movement. The source drains commands, cancels timed work, saves the
player and detaches it. Destination recovery atomically advances the player life
epoch/revision and installs its owner token while preserving inventory identities
and the saved condition/pose. The same TCP session binds the new PID and intent
ETS table, refreshes chunk streams, and resumes its queue. Queued durable commands retain their original revision
checks; stale commands use the normal rejection/retry protocol. Movement retains its
original receipt time, so transfer cannot revive expired input. A failure during
transfer closes only the affected session; reconnect recovers durable state.

PostgreSQL guards the initiating region and actor token plus every affected
region. Cross-boundary actions hold neighbouring authority stable and use the
existing entity/chunk revision checks: simultaneous pickups have one winner.
Committed edits mark coalesced dirty chunk keys for other resident readers.
Workers refresh bounded batches from committed storage, discard obsolete read
responses and restart affected streams. A failed owner's read/write footprint
invalidates affected replicas. Replacement waits for old writes, then invalidates
its shared cached region/halo before loading players. See
[regional storage authority](postgresql-foundation.md#regional-storage-authority).

World-wide admission bounds are shared: 4,096 terrain pages, 256 MiB of object
residency/read/growth reservations (both configurable), and 64 MiB of retained
commit work. A failed worker releases its reservations. Existing local limits
remain in force. The router admits at most 64 pending logins and eight region
activations; destination streaming remains bounded per session. Coarse terrain
and occupancy have one shared copy, refreshed by at most four asynchronous
chunk-overview reads. Metrics aggregate region heaps/queues and retain a maximum
region queue metric; probes rotate across owners without per-player labels.

Movement uses a server-owned 50 ms timer. Each authenticated TCP session retains one latest sequenced intent in an ETS table owned by the current regional process. The timer visits only these active slots; packet arrival does not add simulation steps. Input expires after 250 ms and elapsed-time catch-up is capped at 100 ms under overload. Sequence acknowledgements identify applied inputs; replaced inputs may be skipped. Timed actions (forage, dig, craft, eat, drink, chop) use `erlang:send_after`. Eat and drink apply hunger/thirst over that timer and stop if the player moves. Strenuous timed actions (forage, dig, bury, craft, chop) drain stamina while they run and take longer when stamina is low; instant knap/wall still take a lump of stamina. New characters spawn at the point imported from the `.ymap` into the published world; returning players keep their saved position (clamped into the current map).

Sessions bind actions to a concrete region PID and movement to its ETS identifier. They monitor that PID and close on its death; a replacement region cannot receive an old session's commands through the registered name. The TCP path decodes at most 64 commands per turn, limits its input buffer to 128 KiB, admits at most 2,000 movement packets and 40 other requests per one-second window, and requires login within ten seconds. The normal movement rate remains 20 Hz.

`yonder_outbox` maintains session-owned output tables. Producers reserve a maximum of 2 MiB per session, charging encoded bytes plus 1 KiB per entry, before inserting output. Reliable events keep FIFO order; each entity has one replaceable pending pose, with one pending input acknowledgement. A removal or respawn discards affected old poses. A bounded drain sends up to 64 frames in one transport call. Socket sends time out at one second, allowing brief WAN stalls during initial terrain streaming, and pending transport output is checked against 256 KiB. Outbox overflow or failed sends close the affected session. Staged nearby streaming uses epoch-tagged terrain begins and bounded object pages; movement, unload and committed revision changes cancel obsolete work.

Container viewers have a reverse index maintained when player state changes. Forage cooldowns have an ordered expiry index; a one-second job removes at most 128 expired entries. Condition pushes contain condition values, rather than internal player maps. Enclosure searches stop after 4,096 visited tiles and return `{error, budget_exceeded}` if they cannot determine the answer within that budget.

`yonder_metrics` exports fixed-cardinality counters/histograms and optional one-second JSONL samples via the `metrics_file` application setting. It samples VM/scheduler/world/session state, records motion processing and input-to-authority time, and sends at most one outstanding world queue probe. See [TCP benchmark instructions](server-benchmarks.md). Regional simulation is implemented; hosting capacity and soak qualification remain milestone 7 work.

**Do not add a full-map per-tick scan on this process.** Neighbor iteration over every Erlang-map corner will hitch movement and actions. Work must stay event-driven and local to the edit. Do not fold every online player on each `move_intent`.

## Persistence

PostgreSQL is the sole durable backend. The supervisor starts the bounded
`epgsql` pool before loading the published world selected by `world_name`.
Runtime settings use `PGHOST`, `PGPORT`, `PGUSER`, `PGDATABASE` and `PGPASSWORD`,
with explicit application connection settings taking precedence. Schema migration,
[`.ymap`](map-format.md) import, world publication and archived resets are explicit
administrative commands; startup never performs them. Editing the source `.ymap`
does not change an already imported world. Mnesia code and dependencies have been
removed, without deleting or migrating existing data directories.

The loader reads packed canonical terrain and indexed objects from PostgreSQL on
demand. Terrain and object working sets have explicit retention budgets, bounded
asynchronous reads and inactive-chunk eviction. Contained items are reconstructed
on pool workers under row, byte and depth limits. Only the capped coarse terrain
and tree occupancy overview describes the whole map.

Ordinary item drops, ground pickups and withdrawals from containers now go
through pure `yonder_transfer` plans. The live PostgreSQL adapter checks source
state, revisions, ownership and containment and commits the writes together.
Only then does the world update caches and publish item/container messages.
Applying a player transfer changes inventory and selection without restoring
older pose or condition values. `yonder_economy` plans extend the boundary to
wall crafting, knapping, recipe success/failure, combining, terrain fill and
digging. Dig transactions include tool wear, inventory/skills, the corner edit,
and any buried corpse removal, skeleton creation and released contents. Effects
and successful timed-action completion follow the commit. Skeleton spills have
an explicit 60-child limit. Wall placement commits the wall and inventory
removal together. Burial commits corpse/contents and tool wear before removing
the ground item and closing all viewers. Tree damage, felling, logs and stump
removal now use the same boundary. Forage reservations and rewards commit before
publication. Consumption couples saved item mass with its condition benefit.
Lazy ground/inventory decay commits against its source before changing visible
state. Death commits corpse contents and cleared inventory before respawn;
storage failure blocks further actions and paces retries at one second.

`yonder_transfer_pg`, `yonder_economy_pg`, `yonder_burial_pg` and
`yonder_death_pg` project these plans onto typed entity rows and canonical terrain
chunks. Container children are separate rows; their immediate order is stored in
the parent payload and updated atomically on withdrawal. Moving an unchanged
container does not rewrite its descendants. Player action snapshots include
condition and pose; recovery accepts only a checkpoint matching the world
generation, player life/ownership epoch and economic revision.

Session authentication uses asynchronous continuations. `yonder_live_checkpoints`
wires five-second staggered writes into the live world, with bounded batches and
one pending checkpoint per entity. A separate durable runtime epoch fences old
world-process writes after restart while preserving valid earlier checkpoints.
Failed recovery writes reject a join before publishing the settled inventory.

Player calls and timed completions wait for earlier writes to that player,
including inventory settlement, transfers and checkpoints. Waiting calls retain
the original session and command identity; the existing session request deadline
closes stalled connections without inventing a terminal result for a replay. Command admission holds off background inventory writes until its
revision check completes. Committed aging updates that change only damage and
decay timestamps may advance an incoming command to the current revision;
changes to slots, selection, types, mass, nested contents or skills still fence
old commands. This allowance is local to one joined player life and never
changes the wire payload or its replay hash.

Economic calls submit through the live `yonder_commits` gate and return to the
world mailbox. Materialized outcomes and reply contexts remain fenced until
commit completes. Condition deltas merge into current state, preserving newer
motion. Decay, consumption, timed actions, death, logout and join settlement use
the same contract. Protocol 20 journals client command identities and expected
revisions, allowing exact reconnect replay after a lost acknowledgement. Hosting
outage/soak qualification remains separate from these implementation checks.
See the [storage contract](postgresql-foundation.md) and
[implementation status](implementation-programme.md).

## Streaming

Two independent radii plus a login-only backdrop:

| Concern | Radius | Messages |
|---------|--------|----------|
| Terrain chunks | 4 chunks (~9×9 window, 32-tile chunks) | `chunk_begin`, `object_page`, `chunk_unload` |
| Local AOI | 25 tiles (50 m) Euclidean | players and chat |
| Distant terrain | capped coarse overview, paged at join | `distant_page` (heights + tree occupancy) |

AOI membership is an occupancy grid of 25-tile cells. Player visibility and chat inspect the 3×3 cells around the event, then apply the Euclidean range. Player owners reconcile at 20 Hz; observers receive changed poses at 10 Hz within 12.5 tiles (25 m), and 5 Hz within the remaining visibility radius. Final poses remain pending for the outer tier after movement stops. Publication runs in slices of at most 16 entities, preparing a pose once and grouping it for each observer before waking the session. Unchanged visibility avoids rewriting player records.

Terrain, wall, tree and dropped-item deltas use a chunk-to-viewer index, including
all referencing seam chunks and deduplicating subscribers. Committed edits
invalidate the shared database read cache and affected packed wire corners.
TCP joins send identity and player state first. Round-robin continuations then
send a terrain page, object pages of at most 64 records, and overview pages of
at most 1,024 samples. Chunk descriptors carry an epoch, object revision and
cursor. Changed revisions restart a snapshot; movement and disconnect cancel
obsolete descriptors and queued snapshot frames.

Under memory pressure, object eviction protects gameplay neighbours and the
next or partially delivered chunks of active streams. Completed distant chunks
can leave server residency while their client meshes remain visible. Pinning
the entire visible window can exhaust the headroom reserved for new reads and
stall streaming indefinitely. Terrain seams for unfinished streams are also
protected until their object pages finish. The `stream_waiting_for_residency`
and `movement_waiting_for_residency` counters distinguish these waits from slow
database execution.

Distant terrain is a stride-16 lattice sampled directly from packed PostgreSQL
terrain and overlays, plus tree occupancy counted in bounded read batches.
Committed sampled-corner edits update the overview; tree removal updates its
occupancy. The client receives independently revisioned pages and publishes its
first overview after every page arrives. The backdrop remains separate from
collision, picking and AOI. A relog receives the current overview.

Trees are **entities** (`id`, type, stage, pose) imported from the `.ymap` TREES section into PostgreSQL and loaded from its entity rows at runtime. Quality and damage live on the server and are not shown on Examine. Chopping to 100 damage sets stage to stump and drops a felled-tree ground item that keeps the tree's wood type; logs chopped from it are the same wood (a pine log from a pine). Destroying the stump tombstones its entity row. **At most one tree occupies a tile.** Pose (`ox`, `oy`, yaw, scale) is jittered on that tile so a grove is not a grid. Digging does not delete them. Planting (later) uses the same `tree_at` occupancy map — `{Tx, Ty} => id`, O(1) — never a fold of all trees. Future growth is `stage = f(now - planted_ms)` evaluated when someone looks — never a per-tree timer or full-map scan on `yonder_world`.

## Collision

Walls, completed closed construction sections and tree trunks are enforced by
the server. Surface prediction mirrors the server's wall sweep/axis sliding and
canonical trunk circles against loaded data. It sends the actual held intent even
when locally blocked, so incomplete scenery cannot override server decisions.
Mining floors, links and transitions remain server-driven. Prediction never
advances into unloaded terrain, and authoritative corrections remain bounded.

## Client rendering

Socket servicing and held-input refreshes run on a dedicated worker. The worker
refreshes moving intents at 20 Hz, sends changes on its next wakeup, and stops
stale held input after one second without an application update. Disconnects
and reconnects clear held input and join the old worker. The client retains
128 sequence/send-time pairs and up to 256 local input changes. Surface movement
replays at most 250 ms beyond an acknowledged position, smooths small corrections
while walking, and snaps corrections over one tile. Starts/stops respond locally;
stale acknowledgements cannot rewind the replay anchor, including sequence wrap.
Chat/focus loss clears keys; login and respawn reset prediction. Server movement
cadence, authority and the wire format are unchanged.

The client paces scenery decoding to one terrain/object page per frame. A
separate bounded scan extracts movement acknowledgements and poses from the
received byte buffer so a scenery backlog cannot freeze walking while the
camera remains responsive. Other messages retain FIFO order, and login,
snapshot, respawn and player membership events stop the scan to preserve pose
lifecycle ordering. Socket intake and retained bytes remain bounded.

[`client/src/WorldView.cpp`](../client/src/WorldView.cpp) keeps canonical 32-corner resident pages (at most 256) and one `Ogre::ManualObject` per loaded chunk. Shared corner references survive until the last adjacent chunk unloads; reset allocates no world-area-sized nearby array. The coarse sample array is capped at 1,048,576 points; distant geometry uses a bounded quadtree. Each tile is two triangles from the four corner heights. A dig calls `setCorner` and rebuilds the adjacent chunk meshes.

The distant lattice is a separate coarse array and a single backdrop `ManualObject`.
The quadtree selects at most 2,048 leaves, refining along loaded chunk boundaries
and near the camera. Shared edge samples stitch different leaf sizes. Distant
forest cards are capped at 4,096 and planted on the adaptive mesh surface. Faces whose world rectangle intersects a loaded chunk are omitted (hole rebuilt at most once per tick) so nearby detail is not z-fought. Faces that share an edge with that hole are tessellated to tile resolution and height-morphed from the loaded boundary corners to the coarse lattice, so the seam stays closed on slopes. Nearby trees are GPU-instanced from `chunk_data`; farther loaded trees and the distant occupancy lattice are billboard batches. `pick` and `terrainY` stay on loaded chunks. Tree picking uses the pine mesh on loaded instances; movement collision uses the trunk circle on those same loaded trees.

## Water

Water is a **global sea level**, not per-corner state and not a simulation.

- Constant: `yonder_map:water_height/0` (0 = mean sea level). Sent once in `zone_snapshot` as `i16 water_height`.
- A corner is **wet** iff `Height < water_height`. Equal height is dry.
- The client derives water from heights it already has: a horizontal quad at sea level on any tile whose minimum corner is wet. Depth test against the opaque terrain mesh hides water where the ground is higher.
- Digging already broadcasts the new height; no extra water payload.
- Players wade on the sea floor until water is about abdominal height (~1 m, two 50 cm steps), then float at sea level (`yonder_map:surface_z/5`, `yonder_map:swimming/5`). Swimming drains stamina on that player's condition timer; at 0 stamina, water damage accumulates on the torso (drowning). Immersion saturates wetness (cold water ambient); on land wetness dries over about 90 s and evaporatively cools.

Worldgen that puts valleys below sea level gives ponds, inlets, and island-like high ground. Generated shelf water is typically 100–200 m deep, with a few hundred metres at the map rim — not kilometre trenches. A global table cannot do hanging mountain lakes, highland streams, or draining one basin into another.

### Future hydrology (not v1)

If flowing water is needed later, use **event-driven basins**: recompute a depression when a corner is dug or dumped, refill springs on a timer, and spill along a drainage graph of hundreds of edges. Do not run a per-tile cellular automaton on `yonder_world`. Do not broadcast per-cell water deltas every tick.

Wall enclosure (`yonder_map:is_enclosed/5`) is a flood-fill from a tile blocked by walls. It is a precedent for basin detection, not water.

## Climate

Time of day is **global**. Weather is a small set of moving fronts, not a per-tile field and not a simulation on the corner map.

- Clock: wall-clock milliseconds plus an offset, modulo `day_length_ms` (6 real hours). There is no world tick for time; the client interpolates between `climate` messages.
- Calendar: the same clock counted in whole game days from 2025-01-01 UTC. 24 days make a lunar month (new moon on the 1st, full on the 13th); 8 months make a year. Moon phase is that day-of-month, not a separate simulation. Sent as `calendar_day` on `climate`.
- Weather: at most 16 blobs (`rain`, `fog`, `wind`). A 5 s timer on `yonder_world` advances those blobs and broadcasts `climate` to every session. That is O(systems + players), not a map scan. Do not store weather per corner or fold the terrain grid.
- The Ogre client samples rain/fog/wind at the camera and draws a procedural skydome, sun and moon, distance fog, rain, and wind-blown dust. Night lighting follows the moon (a new moon or overcast night is nearly black). Clear air still has a mild atmospheric haze. v1 is visual.

## Protocol

Handshake version is **24**. Change the protocol document first, then `yonder_proto`, the client `Protocol.*`, and any hardcoded handshake in session, bot, and smoke tests.

Player condition (stamina, hunger, thirst, malnutrition, temperature, typed wounds per body part) is simulated with elapsed time on that player's events. Each online player has their own follow-up timer: ~400 ms while recovering stamina, wounds, or eating/drinking, and ~1 s while idle so the HUD does not jump on the next move. That is O(people currently online), staggered per player — never a fold of all online players on one tick, and never a terrain scan. Condition snapshots are owner-only values; rates stay on the server. Eating inventory food pulls malnutrition toward `100 − quality` on the server (diet quality 30 → malnutrition 70). Wet-tile drinks do not. Hunger has a background drain; it speeds up while stamina is blocked or below max, and malnutrition scales that whole rate (50 mal: ~2 h idle / ~30 min active; 0 mal doubles those times, 100 mal halves them). Thirst uses the same split, scaled by player temperature instead of malnutrition. Temperature tends toward air temperature at the player (day/night plus local rain/wind/fog, sampled from the climate systems already on `yonder_world` — never a terrain scan) over about 12 seconds, and rises further while stamina is in use. Stamina regenerates only while standing still; walking does not refill it. Strenuous timed actions drain stamina over the timer (forage / dig / bury / craft / chop) and last up to twice as long at 0 stamina. Instant knap and wall-craft still take a lump. While swimming (water about abdominal depth), stamina drains (~4/s) and temperature targets cold water (~22) instead of air plus activity; after leaving, wetness (0–100, persisted, not on the wire) dries over ~90 s and cools evaporatively. Swimming at 0 stamina applies accumulating `water` damage to the torso. Debug hour/weather jumps soak online players toward the new air temperature once; the 5 s climate tick still only broadcasts `climate`.

Live session world requests are asynchronous and bounded to one dispatched call
plus sixteen queued commands (16 KiB). Movement intents and outbox delivery stay
responsive while a call waits. Join completion publishes initial state before
queued updates. Chunk subscriptions, separate from interaction/player visibility,
route terrain and object changes to every resident observer. Nearby terrain wire
corners are cached under a 16 MiB charge budget and invalidated after committed
edits, including all chunks sharing a seam. Detailed terrain and objects use
bounded database-backed resident chunks with asynchronous activation and
incremental eviction; coarse terrain and tree occupancy have independent bounds.

## Persistent animals

Protocol 27 uses the reserved kind-5 identity for persistent animals. Genetics,
conception, taming, commands and lifecycle settlement live in the
`yonder_animal*` modules, independently of ground-item decay. Active simulation
uses a bounded resident index and local player queries; PostgreSQL due-event
workers settle dormant animals without starting a region. Habitat maintenance
is a separate bounded work class. Commit notices, revision checks and regional
fences protect lifecycle publication and handoffs. See [animals and husbandry](animals.md)
for gameplay, migration, configuration, test commands and outstanding release
gates.

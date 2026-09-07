# Server scalability review — 7 September 2026

Code baseline: `f90973d`. This is an investigation, not a capacity certification.
“16 km square” is interpreted as **16 km × 16 km (256 km²)**, not 16 km².
No production service or existing player database was accessed or changed.

**Historical baseline review.** The findings, measurements and code descriptions
below refer to `f90973d`, before the scalability implementation. They are not a
description of the current server. Mnesia has since been removed; PostgreSQL is
now the sole backend, with fixed-cadence movement, bounded session queues and
staged nearby streaming. Whole-world residency, distant LOD and regions remain
unfinished. Use the [current architecture](architecture.md),
[active implementation plan](implementation-programme.md) and
[latest verification](benchmarks/2026-09-07/postgresql-live-verification.md)
for current behaviour and status.

Wildlife, animal combat/taming/riding and breeding/genetics have been removed
from the current programme. Animal analysis and acceptance suggestions below
are retained solely as historical design context.

## Assessment

**Hundreds of players are a credible target for the current simulation, provided
players are reasonably dispersed. Hundreds in one town are a different workload,
and the current implementation does not handle that case well.** The spatial
index added to the server is already doing useful work. Older assessments that
assume every movement scans all online players no longer describe this revision.

**A 16 km × 16 km world with about 2,000 players should be treated as a design
target requiring changes, not a larger-machine deployment of the current code.**
The main work is compact terrain storage, bounded streaming and replication,
client distant terrain, and eventually independent world regions if profiling
still shows the single world process saturating. Erlang itself need not be
replaced, and a multi-machine cluster is not the first prerequisite.

Planned animal NPCs add a new workload that these measurements do not cover.
Simple roaming behaviour can be inexpensive individually, but animal movement,
local perception, navigation, combat and replication scale with the active
population. Taming, mounts and breeding also require durable individual identity.
Regional simulation ownership should be designed before these systems are
expanded, rather than adding all animal updates to the existing world queue.

## What was measured

Host: Intel Core i9-10910 at nominal 3.60 GHz, 64 GiB RAM, 20 logical CPUs;
Erlang/OTP 29 / ERTS 17.0.5, 64-bit. Probes used **two normal BEAM schedulers**,
plus an eight-scheduler repeat of the 2,000-player case.
This constrains scheduler parallelism; it does not emulate a two-vCPU VPS, limit
RAM to a modest machine, or eliminate other runtime threads and host activity.

`server/scripts/scalability_check.escript` boots the production `yonder_world`
and a new Mnesia database in a unique `/tmp/yonder-scale-*` directory. It never
opens a listener. The shipped 512 × 512 map contains 51,565 trees. Players join
sequentially, have empty inventories, then move at 20 Hz for ten seconds while
ordinary condition and climate timers run. They oscillate north/south; some
spread positions cross chunk boundaries. Spread positions form a grid across
the default map; dense positions all remain within one AOI.

Message sinks run the real protocol encoder. The load generator and sinks share
the VM with the world. Measurements exclude Ranch, TCP, socket backpressure,
authentication, real client rendering, sustained travel, concurrent reconnect
storms, crafting/digging, populated inventories, old persisted worlds, and long
soak behaviour. A queue probe is an ordinary `gen_server:call` that exercises the
unknown-request reply; its latency is **not** client RTT or movement-to-screen
latency. Queue/memory sampling is periodic and can miss short peaks.

Observed ten-second runs, one run per case:

- **100 spread:** 20,000/20,000 inputs offered; queue probe p95 9.845 ms,
  max 55.684 ms, sampled queue maximum 38. Sequential joins took 3.803 s;
  individual world join p95 48.668 ms.
- **500 spread:** 100,000/100,000 inputs offered; queue probe p95 0.789 ms,
  max 3.197 ms, sampled queue maximum 21. Sequential joins took 17.107 s;
  world join p95 44.477 ms. Encoded 482,000 movement deliveries.
- **100 dense:** 20,000/20,000 inputs offered; queue probe p95 0.346 ms,
  max 0.469 ms, sampled queue maximum 5. Encoded 2,000,000 movement deliveries.
- **500 dense:** overloaded. After the input phase, the drain marker timed out
  after 30 seconds. This failed run did not produce complete throughput or
  latency statistics; it must not be reported as having sustained its target rate.
- **2,000 spread, two schedulers:** the overload guard aborted at 176,243 queued
  world messages. Sequential joins had taken 71.909 s, with join p95 50.685 ms.
- **2,000 spread, eight schedulers:** also aborted, at 316,124 queued world
  messages; joins took 71.367 s, with join p95 49.760 ms. Adding schedulers did
  not make this workload viable. These failed short runs cannot establish a
  comparative throughput figure or prove that eight schedulers are slower.

The 2,000-player cases use the current roughly 1 km map: they are not a direct
measurement of population density or movement performance on a 16 km map.

The lower latency in the 500-spread run than the 100-spread run is not evidence
that more players improve performance: these are short runs with different
positions, chunk crossings, timer phases, heap/GC behaviour, and host noise.

Probe VM allocation was about 0.996 GB for 100 spread, 4.304 GB for 500 spread,
and 1.256 GB for 100 dense at the final sample. These are **not server RAM sizing
figures**: the synthetic sink heaps retain allocations from initial chunk/tree
encoding, and the driver retains benchmark state. The script also reports sink
memory before/after explicit post-run GC to expose this effect. A supplementary
100-spread, two-second run delivered all 4,000 requested inputs and showed
828.76 MB in sink processes before GC versus 0.298 MB after GC; total VM
allocation fell from about 975.11 MB to 133.25 MB. This confirms large retained
synthetic sink heaps, not a per-player live-state requirement. Real TCP sessions
also retain real player/session state absent from these sinks. Measure real
session and OS RSS peaks before choosing a RAM budget.

## Why population distribution matters

The client sends movement at up to 20 Hz (`client/src/ClientApp.cpp:46,1144`).
`yonder_world` handles every movement, condition event, action and join in one
`gen_server` (`server/src/yonder_world.erl:65,181,348,395`). Per-player timers
are individual timer messages, **not independent player simulation processes**.
Extra cores help session encoders and runtime work; they do not execute this
world's callbacks concurrently.

The 25-tile AOI grid examines nine neighbouring cells and applies a 25-tile
(50 m) distance check (`yonder_aoi.erl:35`, `yonder_world.erl:1496`). Walls,
items and trees have chunk indices. There is no map-wide simulation tick;
weather is a bounded set of fronts and a five-second player broadcast.
These are good foundations for sparse worlds.

However, every movement rebuilds the mover's visibility set and pushes an
individual movement message to every remaining neighbour, plus the mover
(`yonder_world.erl:1518`). For N moving players, mean K visible other players,
and movement rate R, the steady movement delivery count is:

    deliveries/second = N × R × (K + 1)
    movement application bytes/second = deliveries × 26

The 26-byte frame includes its four-byte length and two-byte opcode. It excludes
TCP/IP/Ethernet overhead, TLS if added, retransmissions, other game messages and
join/terrain traffic. A spread world costs approximately O(N × R × local density);
one all-visible crowd costs O(N² × R). AOI candidate cells can contain more
people than the final visible set, so bytes alone do not model CPU.

At 20 Hz, 500 mutually visible movers demand **5 million deliveries/s and
1.04 Gbit/s of movement frames alone**. At 2,000, that is 80 million/s and
16.64 Gbit/s. Those are arithmetic demands, not measured achieved throughput.
By contrast, 2,000 players averaging 25 neighbours demand 1.04 million/s and
216.32 Mbit/s. A uniform 2,000-player population over 256 km² has only about
0.061 expected other players within 50 m away from boundaries; real settlements,
spawn points and events are much denser. Design around actual hotspots.

## Why map area matters

Each tile is two metres. At 8,000 tiles per side there are **64,016,001 corners**
and 62,500 terrain chunks. The file format permits this size, but permission in
the format is not a memory/performance guarantee.

The real map loader was measured on terrain-only files with varied heights:

- 512² tiles: 263,169 corners; 22,559,456 bytes in the corner term;
  467.534 ms load; 23,879,960 bytes in the loader process after GC.
- 1,024² tiles: 1,050,625 corners; 90,155,904 bytes in the corner term;
  2,648.594 ms load; 102,676,304 bytes in the process after GC.
- 2,048² tiles: 4,198,401 corners; 359,915,552 bytes in the corner term;
  12,551.247 ms load; 367,905,304 bytes in the process after GC.

Term sizes use `erts_debug:flat_size × wordsize`; process bytes include allocated
heap space. They are not peak OS RSS. Measured corner representation is about
85.7–85.8 bytes/corner. **Extrapolating** 85.8 bytes to 8,000² gives about
5.49 GB / 5.12 GiB for corners alone. The same base terrain at the existing
five-byte packed format is 320.08 MB / 305.25 MiB, about 17 times smaller.
No 8,000² map was allocated in this investigation.

Additional costs include GC/temporary heaps during loading and edits, the map
file binary, trees and their indices, overlays, players, queues and Mnesia RAM
copies. Keeping today's whole-map mean tree density would imply about
**12.59 million trees** at 16 km, with several further gigabytes of potential
entity/index state. That is a density scenario, not a requirement to fill water
or every biome with trees.

Initial joins synchronously materialise up to 81 terrain chunks (88,209 corner
samples at full chunk size) plus nearby objects and the distant grid on the
world process (`yonder_world.erl:195–221,1403`). Moving across a chunk edge
materialises a new strip. Identical neighbouring clients repeat this work;
there is no shared pre-encoded chunk cache or paced join job. The 16 km distant
grid alone entails 251,001 lookups for every login. Larger heaps also make
unrelated world work more exposed to GC latency.

`adjust_tree_occupancy` is described as touching one cell, but its list
implementation calls `length`, `lists:split` and `++`; it traverses/copies up to
O(distant samples) on each relevant edit (`yonder_map.erl:812`). At large map
sizes this should become indexed storage. The enclosure flood-fill is also
unbounded (`yonder_map.erl:685`), although no normal client command currently
calls it; bound or offload it before making it a common gameplay operation.

## Large worlds must remain efficient after extensive terraforming

The proposed storage design must support a late-game world where **most or all
terrain has been edited**. Sparse edits are an optimisation for lightly changed
chunks, not a permanent assumption about the landscape. This is a proposed
design; the current server does not yet implement chunk snapshot consolidation.

Making area cheap means that world size primarily determines stored data, while
active players, visible chunks and simultaneous edits determine most ongoing
work. A distant valley should not require simulation merely because it exists
or was extensively reshaped years earlier. Memory should have an explicit budget
for cached terrain and objects. With enough dispersed players, most chunks may
be needed, so caching alone is insufficient: compact storage must also make a
large active area affordable.

A chunk would progress through the following lifecycle:

1. **Unedited:** read its packed terrain from the authored map.
2. **Lightly edited:** retain a small set of changed corners against its current
   snapshot, with edits persisted according to the chosen durability policy.
3. **Heavily edited:** consolidate its current values into a new packed snapshot
   when the overlay becomes large or expensive to read. Future edits apply to
   this new snapshot. Choose thresholds by measurement rather than letting
   overlays or replay time grow without bound.
4. **Inactive:** evict cached copies once changes are safely persisted. Reload
   the latest snapshot and subsequent edits when needed.

**Consolidation preserves the terraformed landscape.** If players reshape every
corner of a mountain, the replacement snapshots contain the reshaped mountain.
This changes its storage representation, not the world itself. Publish snapshots
atomically with a version identifying the edits they include; retire covered
edit records only after the snapshot is durable, preserving concurrent edits
and recoverability after a crash. Run consolidation in bounded background work
outside the movement callback, with clear ownership of edits and shared chunk
boundary corners. Invalidate affected terrain and distant-data caches locally.

Under the existing five-byte corner format, a complete packed snapshot of a
16 km × 16 km landscape still contains roughly **320 MB of terrain values even
if every corner has changed**. This is the current-state payload, not a total
disk or RAM budget: chunk boundaries/metadata, retained original terrain,
journals, temporary snapshots, backups and optional history add storage. Trees,
buildings and items are separate data. Full historical rollback would need its
own retention policy rather than an indefinitely growing live edit overlay.

The key distinction is **accumulated edits versus concurrent editing activity**.
Accumulated edits can be consolidated into bounded current-state snapshots.
Thousands of simultaneous digs still require validation, persistence, local
cache invalidation and nearby-client updates. The design must budget for those
rates independently of how much of the map was changed in the past.

## Dropped items, structures and populated late-game worlds

Terrain edits and accumulated objects need separate capacity budgets. Packed
terrain has a fixed number of corner values for a given map size; distinct items,
container contents and built structures add persistent data as players accumulate
them. Snapshot consolidation can remove redundant history, but cannot discard
distinct possessions or buildings. The 320 MB terrain estimate does not include
these entities.

Currently, `yonder_world` loads all walls, ground items and trees into memory,
including their chunk indices (`yonder_world.erl:149–176`). Indexing makes local
queries efficient; it does not evict distant entities. Ground item records can
also contain nested inventories. Mnesia's local `disc_copies` tables keep RAM
copies of persisted records, so evicting an entity from the world process alone
would not establish a bounded server-wide memory footprint. A proposed object
cache must be paired with storage that can read current records by chunk or ID
without retaining the entire dataset in RAM.

The proposed design should distinguish these object classes:

- **Dropped items:** persist stable IDs, positions, properties and contents;
  load the data needed for observation or interaction. Evict cached records only
  after changes are safely persisted. Unattended inert items generally need no
  continuous simulation. The current decay system already evaluates elapsed
  time during relevant access, chunk and player processing
  (`yonder_world.erl:2178,2224`), rather than running a timer for every ground item.
- **Passive structures:** persist walls and, for future building systems,
  geometry, ownership/access rules and condition. Load nearby visual and
  interaction data; an inactive building should not incur continuous simulation
  merely because it exists. These richer building properties are proposed
  extensions, not features of today's simple wall records.
- **Containers:** separate an object's visible description from its inventory.
  Fetch contents when an authorised interaction or simulation needs them, and
  bound or page large inventories. Passing a warehouse should not load and
  replicate every possession inside it. Container nesting and total item counts
  need explicit budgets, independent of the number of visible container objects.
- **Active objects:** future furnaces, crops or machines need defined offline
  behaviour. Calculate from elapsed time where results can be recovered correctly;
  schedule bounded processing where effects depend on other entities or must
  occur at a particular time. Being far from a player must not silently stop a
  consequential simulation. Budget this work separately from visible entities.

A structure spanning several chunks should have one authoritative owner and
references from intersecting chunks. Eviction of a reference must not delete
the structure or its inventory. Transfers between ground, player and container
storage must preserve stable item identity and atomic ownership across crashes
and region boundaries, preventing lost or duplicated items. Cache eviction is
not despawning; decay and removal remain explicit gameplay rules.

**Total stored population and local object density are different limits.** A
million inactive objects spread across the world can mostly remain in storage.
Thousands in one busy town still cost database reads, decoding, interactions,
network delivery and client rendering. Use local object indices, cached visual
descriptions, bounded/paced delivery and appropriate client detail levels. Any
stacking, decay or accumulation limits should be deliberate gameplay choices,
not an implicit promise that persistence or compaction makes density free.

## Animal NPCs: wildlife, combat, taming, mounts and breeding

Scope: mostly animals such as wolves, foxes, rabbits, snakes, bears and horses,
with basic roaming, encounters, taming, riding and potentially inherited traits.
The inspected server has no animal entity, AI, navigation, taming, mounting or
breeding implementation. Player condition/damage support is not a complete
combat system. **All animal architecture and rates below are proposals; none
of the player probes measures NPC capacity.**

### Simulation activity matters more than intelligence

Animals generate work without player input. Use a shared, species-configured
state machine such as idle, graze, roam, flee, pursue and attack, with bounded
local queries. Shared species rules and individual traits should drive this
logic rather than a separate behaviour implementation per animal. Complex
genetics need not imply expensive reasoning on every movement step.

Distinguish stored population, actively simulated population and animals visible
to each player. They need not have the same radius or update rate. As starting
points for profiling, not fixed gameplay rules or proven capacities:

- **Inactive wildlife:** no continuous fine-grained movement. Retain individual
  state where required, or represent never-materialised wildlife through regional
  population records. Advance coarse age or ecology only when needed. Continuous
  detailed migration, predation and territorial interaction across an empty
  world would be an additional simulation requirement, not free offline progress.
- **Nearby roaming wildlife:** initially trial 1–2 behaviour decisions/s,
  approximately 5 movement steps/s and 2–5 pose publications/s. Use client
  interpolation; increase movement/collision resolution for fast animals rather
  than allowing them to pass through narrow obstacles between coarse steps.
- **Engaged animals:** initially trial 10–20 authoritative movement/combat
  steps/s, with separately scheduled perception and replication. Reaction time,
  attack range and movement speed determine the required resolution. Combat
  events are authoritative even when cosmetic animation or distant updates slow.
- **Ridden animals:** start from the player's 20 Hz input cadence, with appropriate
  server movement/collision checks and client prediction/reconciliation. Treat
  rider and mount motion as one coupled movement authority, avoiding two
  independent movement streams fighting over the same position.

Activate animals before they can be observed or interact. Include perception,
weapon range, speed and a margin for approaching mounts; do not equate the full
terrain streaming window with the AI activation radius. Use different activation
and deactivation thresholds plus a grace period to avoid repeatedly loading and
unloading an animal at a boundary. Combat, a rider, an active tame interaction or
another consequential task keeps the relevant simulation active even if its
usual visibility test changes. Nearby farms may need finer simulation too.

### Regional scheduling and local navigation

Give each active region one authoritative owner for its players and animals,
with local spatial indices and a bounded queue of due updates. Regions can
process staggered batches on a local cadence; the recommendation against a
full-world tick still stands. Avoid a global animal scan or one new central NPC
server that forwards every animal step into `yonder_world`. Do not assume that
one Erlang process per animal would parallelise a shared world bottleneck. It
is an implementation option to benchmark, not a capacity strategy by itself.

Separate behaviour decisions, collision/movement, path requests, attacks and
network publication. A wolf need not choose a new target or compute a new path
every time its position advances. Use species/relevance filters and spatial
queries for perception; never compare every animal against every player or
every other animal. Predator/prey interactions can introduce substantial
animal-to-animal work even when network traffic is low.

For basic roaming, start with short validated destinations, local steering and
bounded path searches. Cache traversability by navigation tile/chunk, using
compact read-only inputs for worker jobs. Limit search distance, nodes expanded,
concurrent jobs and retry rate, including unreachable prey. Workers return
proposals; the authoritative region validates them before applying movement.

Terraforming and construction change routes. Version affected navigation data
when corners, walls, gates or relevant obstacles change; include adjacent seams,
batch rebuilds and reject stale path results. Validate the next movement segment
against current authoritative geometry while a route is being refreshed. Handle
animals enclosed or stranded by edits with explicit rules instead of endless
searches or silently teleporting them. The current client-only tree collision
and absent authoritative wall collision (`docs/architecture.md`, Collision)
are insufficient for secure animal combat, enclosures and mounts.

### Identity, spawning and offline state

Use a regional population director with species/biome rules, local and global
wildlife budgets, respawn delays and bounded spawn attempts. Habitat checks must
use current terrain and structures so edits do not create invalid spawns. Reserve
population slots across region handoffs and persist relevant kills/cooldowns;
unloading a chunk must not duplicate animals or reset a hunting area's population.
Appearance and disappearance should respect observation and interaction ranges.

Unmaterialised wildlife can be represented as population potential if that fits
the desired ecology. Once an animal has meaningful individual state, preserve
its identity and traits through deactivation. In particular, **tamed, named, bred,
pregnant, ridden or otherwise player-invested animals must not be discarded to
satisfy an ambient spawn budget**. Deactivation is a change in simulation detail,
not death, release or despawning. Keep a stable ID independent of the owning
region or process, plus durable species, location, owner/taming state, health,
age, genome, relevant needs and breeding state.

Define offline rules for feeding, healing, ageing, pregnancy, escape and death.
Use timestamps and scheduled events where elapsed-time calculation preserves
the intended result. Resource-dependent outcomes require correct ordering:
an unloaded stable cannot consume the same last feed twice or grow offspring
without accounting for required resources. Bound catch-up work when a farm
loads after a long absence. Save meaningful transitions promptly and checkpoint
ordinary motion according to an explicit loss window; do not write every pose
to durable storage at movement frequency.

### Combat, taming and mounts share authority with players

The server validates attack eligibility, position/range, line of sight where
applicable, cooldowns, damage, ownership and interaction state. Treat attacks,
taming completion, death and resulting corpses/loot as ordered state transitions
with retry-safe identities. Reuse the player condition model where appropriate,
but do not require every rabbit to copy the full player inventory/condition
representation. Animal deaths must connect consistently to the dropped-item
system, producing each corpse or reward once.

Persist taming progress and completion rules, including contested attempts and
owner permissions. Mount/dismount, rider disconnect/death, mount death and
transfer across a region boundary need explicit transitions. Move the rider/mount
relationship together, transferring authoritative ownership without losing the
animal or allowing both regions to accept movement. Cross-boundary combat needs
boundary replicas and sequenced, validated commands to the entity's current owner;
two regions must not independently apply damage or taming to the same animal.

### Genetics and breeding are mostly state and lifecycle work

Use a bounded, versioned genome representation and shared species definitions.
Derive traits such as speed, size, stamina, temperament, aggression, senses,
fertility and appearance at birth/load or when an applicable modifier changes.
Keep inherited values separate from acquired training, hunger, injury and tame
status. Behaviour reads cached effective traits rather than reconstructing the
whole genome every decision. Clamp resulting traits to supported movement and
behaviour limits; breeding extreme speed must not bypass collision assumptions.

At conception, validate eligibility, parentage, permissions and resources; record
a unique breeding event and the resulting inheritance/seed once. At birth,
create offspring and complete the event atomically or through an idempotent
recovery protocol. Retry, crash, load or region migration must not reroll genes,
duplicate offspring or change the parents. Store schema/rules versions so future
balancing or migrations do not silently reinterpret valuable bloodlines. Keep
optional full pedigrees/history separate from the hot simulation record.

Transmit public appearance and relevant movement/combat state nearby; supply
detailed animal attributes or breeding information when an authorised interaction
needs them. The genome is not part of every movement packet. Gene complexity
primarily adds persisted bytes and trait/inheritance evaluation; **large herds,
active navigation and many simultaneous encounters are the more direct recurring
load risks**. Unlimited breeding can still grow both stored and active populations.
Any fertility, space, feed, welfare or herd-size constraints are explicit gameplay
decisions; do not silently remove owned animals when the server gets busy.

### Budget and validate NPC load separately

For active classes i, estimate movement work as `sum(A_i × step_rate_i)` and
replication as `sum(A_i × publish_rate_i × visible_player_count_i)`. Add behaviour
decisions, local perception candidates, path searches, combat, lifecycle events
and persistence separately. Animals do not require the player-only self-echo.
Shared visibility should reuse simulation and encoded data, not run an animal
once per observing player. Account for rider/mount motion without double-counting
the player stream it replaces.

For illustration only, **5,000 active roaming animals** at two decisions/s,
five movement steps/s and five pose publications/s generate 10,000 decisions,
25,000 movement steps and, with eight observing players each, 200,000 pose
deliveries per second. At an assumed future 32-byte pose record this is
6.4 MB/s (51.2 Mbit/s), excluding batch headers, network overhead, lifecycle
messages and existing player traffic. The wire format is not implemented and
these counts are arithmetic demand, not a supported animal count. Fifty thousand
stored animals with only a thousand active would be a different workload from
fifty thousand active animals in one area; a packed stable is a hotspot.

Instrument stored/active/engaged/mounted counts, activation churn, due-update
lateness, perception candidates, path queue/expansions/retries, navigation rebuild
work, state bytes, bytes per observer and per-region CPU/queues. Under load,
defer ambient spawning, unnecessary path replans and low-priority publications
before compromising combat/mount validation or durable ownership. Establish
admission limits rather than claiming that all meaningful work can be deferred.

Extend the load suite with mixed species and player/animal interactions: prototype
100, 1,000 and 5,000 active animals as test points, not promises, across dispersed
encounters, a crowded stable and concentrated predator combat. Include many
inactive persistent animals to isolate storage/loading cost. Test faster bred
mounts, unreachable targets, repeated fence/dig changes, spawn/despawn boundaries,
competing tamers, rider disconnects, cross-region pursuit/mount transfers, large
breeding farms, long offline catch-up and crashes during taming, birth and death.
Verify bounded path work, unchanged genomes across reloads, conserved ownership,
single births/corpses and preserved player latency under the combined load. Add
client animal animation/rendering and network interpolation tests as well.

## The client also needs a large-map path

`WorldView::loadSnapshot` allocates a corner and coverage entry for the entire
map (`client/src/WorldView.cpp:2467`). With a typical four-byte `Corner` and
one-byte coverage entry, this is roughly **320 MB** for 16 km, regardless of
how few detailed chunks are loaded. This is an ABI-based estimate, not a
measured client allocation in a 16 km run.

The larger issue is `kDistantSubdiv = 8` and the whole-map distant caches and
mesh (`WorldView.cpp:103,2770,3050`). A 501 × 501 distant lattice expands to a
4,001 × 4,001 cache: about 16 million samples. Before subtracting the small
local terrain hole, land geometry reaches about **20.25 million vertices and
32 million triangles**, with water and seams adding more work. The cache
arrays alone are about 512 MB assuming 4-byte floats, 12-byte vectors and
16-byte colours. Rebuilding the distant mesh when the loaded window changes
revisits the whole lattice. Use tiled/adaptive LOD or clipmaps and restrict
high subdivision to the nearby seam.

There is also a near-term wire boundary: the exact 8,000² map's distant frame
is **1,004,016 bytes** (payload 1,004,012), still under the client's 1,048,576-byte
payload cap. An 8,192²-tile map (16.384 km) produces a **1,052,688-byte frame**
(payload 1,052,684), which exceeds that cap (`Protocol.cpp:478`,
`yonder_proto.erl:303`). Split/version distant data; raising the cap alone
does not solve generation, copying or rendering cost.

## Operational limits that must accompany scaling

- **No movement admission control or bounded output queues.** `active, once`
  limits socket delivery into a session, but sessions immediately cast decoded
  movement into the world. There is no server-enforced 20 Hz limit, stale-input
  coalescing, mailbox budget or slow-consumer policy (`yonder_session.erl:30–68,103`).
  Default action/join calls time out after five seconds. Under backlog, movement
  integrates processing time with a 0.1-second cap, so overload affects movement
  correctness as well as latency (`yonder_world.erl:476`).
- **Persistence is lightweight but incomplete as a recovery design.** Mnesia
  tables use local `disc_copies`; gameplay writes are `dirty_write`, often
  multiple separate records per action. This is not an fsync per movement,
  nor an atomic multi-record action. Inventory decay can save whole inventories
  during condition ticks. There is no periodic movement checkpoint, and
  `terminate/2` does not flush players. Plan periodic batched checkpoints and
  atomic durable economic actions, with an explicit acceptable loss window.
- **World restart does not reset sessions.** The supervisor restarts only the
  world worker; Ranch sessions remain authenticated with old player IDs, while
  the world resets its player map and ID sequence (`yonder_sup.erl:9`,
  `yonder_world.erl:60,405`). Require disconnect/rejoin or a session/world epoch
  on restart; stale IDs must never attach to a new player's identity.
- **Several smaller operations still scan all online players**, including
  container viewer refresh/removal (`yonder_world.erl:2562,2583`). Add a
  container-to-viewers index if these become hot. Owner condition pushes carry
  the full internal Player term across processes, despite encoding only
  condition fields; project to a small wire-facing value before sending.
- **Ranch is not obviously a 1,024-player global ceiling.** The pinned Ranch
  2.2.0 defaults to 1,024 connections per connection supervisor, and its count
  of connection supervisors defaults to the eight configured acceptors.
  Make limits explicit and check OS file descriptors, backlog and send buffers
  in a real deployment test; these were not inspected on production.

## Recommended order of work

1. **Establish a repeatable TCP load test and telemetry before promising a
   player cap.** Track input-to-authoritative-echo p50/p95/p99, offered/accepted/
   acknowledged rates, world and session queue bytes, world scheduling/GC,
   VM and OS RSS, join completion and timeout rates, socket egress and Mnesia
   logging latency. Exercise slow readers, disconnects and restart recovery.
2. **Make hundreds robust on the existing map.** Bound/coalesce movement input,
   batch outgoing updates at a fixed replication cadence with distance-aware
   rates, and retain high-rate owner reconciliation where needed. Cache encoded
   chunks with local edit invalidation; pace login/chunk delivery off the world
   queue. Avoid carrying the full internal player state in condition messages.
   Fix restart session identity and periodic checkpoints before public scale.
3. **Keep large, heavily terraformed and populated worlds affordable.** Store current terrain
   in packed chunks with a bounded cache. Use sparse overlays for lightly edited
   chunks and consolidate heavily edited chunks into new durable snapshots that
   preserve the current landscape. Do not assume most of the world stays untouched
   or replay its entire edit history on load. Keep edit ownership and chunk seams
   consistent; support concurrent reads without copying the entire world term
   to workers. Persist and stream trees, dropped items and structures by chunk
   or stable ID, with a bounded cache and backing storage that does not require
   every entity in RAM. Load container contents on demand and separately budget
   active objects and dense settlements. Use indexed distant occupancy. Redesign
   the client's dense map and distant LOD alongside paged distant data in the
   protocol. See the terrain and object lifecycles above.
4. **Design regional player/animal ownership before scaling wildlife.** Keep
   session/auth/directory separate from region simulation. Establish single
   ownership and transfer rules for players, animals, rider/mount pairs, edits,
   items, combat and lifecycle events, with AOI boundary replicas. A small animal
   prototype can begin with one region owner; grow to several regions on one
   BEAM VM as combined-load measurements require. Keep due animal updates and
   bounded navigation jobs local rather than forwarding each step through one
   global world process. Balance regions by active work. A crowded stable or
   town inside one region still needs replication and local-work budgets.
   Distribute regions across machines only when one capable host is demonstrably
   insufficient or availability requires it.
5. **Roll out animals in measurable stages.** First add stable animal identity,
   habitat-aware spawning, regional scheduling, basic roaming and authoritative
   collision. Then validate combat, taming and coupled mount movement, including
   recovery and boundary transfers. Add versioned genomes, cached traits and
   retry-safe breeding/birth events using that identity model. Define activation,
   offline behaviour and owned-animal persistence from the outset. Extend entity
   snapshots/deltas and interaction messages in the protocol, then implement
   client interpolation, prediction for mounts and animal rendering. Run the
   combined player/animal suite before revising any population claim.

For hardware testing, define “modest” as a **2–4 vCPU / 4–8 GiB** candidate and
“capable” as an **8–16 core / 32–64 GiB** candidate with adequate network egress.
These are benchmark tiers, not purchase recommendations or proven requirements.
Prefer evidence on the actual target CPU, disk and uplink over generic core
counts. Extra RAM can mask today's large map representation; it cannot remove
the serial world queue or quadratic crowded-player replication.

Suggested acceptance targets (proposed, not current guarantees): sustain the
configured input rate with no growing queues; p95 authoritative response under
50 ms and p99 under 100 ms; no five-second action timeouts; memory plateaus on
hour-long runs; and at least 30% measured CPU/RAM/network headroom. Test 100,
250, 500, 1,000 and 2,000 players, separately spread out, in several towns and
in one crowd. Add join bursts while people play, heavy inventories, crafting,
terrain edits, chunk travel and a mature persisted map. Include worlds with
lightly edited, mostly edited and fully rewritten terrain, plus concentrated
simultaneous digging. Verify terrain survives cache eviction, consolidation and
restart exactly; exercise edits arriving during consolidation and crashes during
snapshot publication. Add abandoned settlements, dense active cities, large
numbers of dropped items, full and nested containers, and structures spanning
chunk/region boundaries. Exercise simultaneous pickup/drop/container transfers,
decay on reactivation, and future active-object catch-up. Verify eviction and
restart preserve item identities, inventories, ownership and structures, except
for changes explicitly required by gameplay; test transfers interrupted by a
crash for loss or duplication. Measure both server storage/cache behaviour and
client loading/rendering as local object density rises. Measure load/recovery
time, peak memory and storage growth as well as live edit latency. Derive the advertised
limit from the worst supported scenario, not from the largest idle connection
count or this short callback probe. The animal suite and instrumentation above
are additional acceptance requirements: passing the existing player-only probe
does not establish capacity for a populated wildlife world.

## Reproducing the historical baseline

The commands below describe the original `f90973d` checkout and its Mnesia probe.
They do not reproduce these measurements from today's source. For current code,
compile in `server/` and use `python3 server/scripts/scalability_check.py load
spread 2 2` from the repository root, or the [TCP harness](server-benchmarks.md).
The current wrapper starts isolated PostgreSQL; current results must be recorded
separately from this baseline.

Original commands, valid for the historical checkout:

```sh
escript server/scripts/scalability_check.escript memory 512
escript server/scripts/scalability_check.escript memory 1024
escript server/scripts/scalability_check.escript memory 2048
escript server/scripts/scalability_check.escript load spread 500 10
escript server/scripts/scalability_check.escript load dense 100 10
```

Run probes sequentially. Dense 500 is a known overload case: expect a timeout,
not a passing check. Temporary Mnesia directories are retained for inspection;
the terrain-only probe removes its generated file/directory. No server runtime
configuration or production modules were changed by this review.

Runtime references: Erlang's [process/message copying guide](https://www.erlang.org/doc/system/eff_guide_processes.html)
explains why large terms sent to sessions are expensive and why reference-counted
binaries are useful for chunk caches. Mnesia's [access-context documentation](https://www.erlang.org/doc/apps/mnesia/mnesia_chap4.html)
distinguishes dirty operations from transactional and synchronously committed
work. All project-specific behaviour and calculations above come from the local
code and the measurements described here.

Saved probe outputs: [scalability-probe-results-2026-09-07.txt](scalability-probe-results-2026-09-07.txt).

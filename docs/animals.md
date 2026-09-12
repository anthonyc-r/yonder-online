> Protocol 30 simplifies combat to target-based auto-attacks, automatic defence,
> Weaponry/Defence skills and named combat chat. See [combat](combat.md).

# Animals and husbandry

Persistent kind-5 animals include rabbits, deer, horses, dogs, wolves and bears.
Every species retaliates when attacked; none flee attackers. Wild wolves and
bears also hunt animals and players. Other species do not attack merely because
a player approaches. Tamed predators stop hunting. Riding and combat companion
orders are not implemented.

## Playing

Activate suitable food and use **Feed / tame** repeatedly. Herbivores accept
blackberries, wheat, barley, carrots, onions, and potatoes; dogs and predators
accept raw or cooked meat. Each feeding consumes 0.2 kg, with a two-minute wait
between feedings. An owner can order **Follow me** or **Stay here**. Equip a weapon in your right hand and choose Attack; attacks repeat in reach
and spend stamina and weapon condition. Other
players and predators can kill owned animals. Attacked tame animals fight back.
Predator wounds revalidate the current player position, mine status and obstacles.
Death leaves a carcass that can be
butchered on the ground or in your inventory with an active crafting knife; the
action appears only with that tool selected. Success consumes the carcass and
adds the meat and pelt to your inventory.
Butchering has its own skill, starting at 1 and gaining on successful and failed
attempts. Success uses the average of Butchering skill and effective knife quality
(including damage), at difficulty 20. A novice with an undamaged 40 QL knife has
a 50.6% chance, displayed as 51%. Better skill or knife quality improves the odds.
Failures leave the carcass available for another attempt; product quality uses
Butchering skill and carcass quality.

Animal Husbandry starts at 1 and uses the normal diminishing skill gain, capped
at 100. Each completed manual feeding grants one skill gain, including feeds
while taming; successfully taming an animal grants one additional gain. Successful
breeding grants one gain. Gains persist with the animal action and update the
Skills panel. Failed actions, naming, follow/stay commands, attacking, grazing,
and automatic feeder consumption do not grant Animal Husbandry.

Inspection reveals information according to the inspecting player's Animal Husbandry:

- All levels: name, species, owner identity, sex, and young/adult life stage.
- 10: qualitative health and hunger (including grazing).
- 20: breeding readiness and whether the animal is pregnant.
- 30: exact age, health, food endurance, and time until birth.
- 40: parent identities.
- 50: all expressed traits and their effects. Hidden carrier genes stay hidden.

The server filters the description and shows the next information unlock.
The inspection panel lets the owner name it and select a nearby mate. Below
20, the picker lists potential same-species, opposite-sex owned mates without
revealing readiness; at 20 it filters to ready mates. Breeding can be attempted
at any skill level and the server always checks both parents. Names use
1–48 printable ASCII characters. Both parents must belong to the initiating
player, be fed adults of the same species and opposite sex, and be within two
tiles of each other without a barrier. Wolves and dogs cannot interbreed.

Craft an animal feeder using a mallet, planks and large nails (recipe 316).
Use the existing container controls to stock suitable food. Herbivores standing
on grass graze. A feeder must be within one tile with an unobstructed path.
Food admission times, container order, food weight, and animal feeding updates
are persisted together. All food admitted in one transaction shares one effective
time, and queued arrivals are considered before later starvation or death.
A container change waits for overdue animal consumption to settle before food can be removed or reused. Entering feeder range while
hungry schedules an immediate ration; leaving cannot overtake a queued food
arrival. Indexed local discovery also works while dormant, before an animal
has selected a feeder, and skips empty feeders and spoiled foods.

## Genetics and time

Seven paired loci control health, speed, attack, food consumption, taming difficulty,
fertility, and lifespan. Alleles are -1, 0, or +1. Matching nonzero pairs express
an effect of -20% or +20%; mixed pairs remain hidden carriers. Each parent
contributes one allele per locus. Each inherited allele has a 1% chance to
mutate to a different allele. Offspring identity, sex and inherited genes are
stored in the mother's pregnancy at conception; retries do not reroll them.

Pregnancy/maturity are 2/4 hours for rabbits, 6/12 for dogs and wolves, 12/24
for deer, and 24/48 for horses and bears. Mothers have another pregnancy-duration
cooldown after delivery. There is one offspring per pregnancy. Maternal death
ends pregnancy, including a death coinciding with delivery. Offspring appear at
the mother's delivery position and inherit her feeding environment.

Lifespans are 90 days for rabbits, 180 for dogs, wolves and deer, and 365 for
horses and bears. Full food endurance is 72 hours; an otherwise healthy animal
dies after another 24 hours without food. Genetic modifiers affect food
consumption, health, fertility and lifespan. Lifecycle settlement uses effective
transition times, including while the server was offline. Missed movement or
combat ticks are never replayed.

## Simulation and persistence

The regional world process owns only resident animals. A local player spatial
index delegates simulation to the closest observer's region, including across
region boundaries. Activation defaults to 128 metres, beyond the 100-metre local
interaction radius. Each tick takes a bounded slice of an ETS animal index.
Local obstacle search expands at most 32 nodes and keeps at most 128 frontier
entries. Movement uses short collision substeps against terrain, tree trunks,
fences, and closed gates. Idle wandering is deferred under residency pressure.

Dormant lifecycle work uses an indexed due queue, transaction-scoped advisory
leases, canonical entity revision checks, and regional/runtime fencing. It
never starts a region or loads terrain payloads. Bounded terrain metadata
locks and event rechecks fence concurrent pasture edits. Nearby feeder rows
are locked even when settling a death, so an earlier food arrival cannot be
overtaken by that death. Habitat preparation and replenishment
run as a separate work class. Terrain transactions record timed grazing facts;
dormant workers use these facts instead of terrain loads. Feeder wakeups fan out
in bounded pages. Foreground writes cannot overtake queued habitat transitions
or overdue feeder consumption.

Background changes create durable publication notices in the same transaction.
Notices survive a worker crash or uncertain commit result. The worker first
waits for read-cache invalidation, publishes the affected resources, and then
acknowledges notices by revision. An older acknowledgement cannot erase a newer
notice. Nearby animal poses coalesce in the bounded session outbox, with
removal and chunk lifecycle barriers. An object-only regional refresh retains
collision terrain and in-flight terrain reads; movement still requires its
object data before checking obstacles. Replica loads replace the previous
chunk membership of moved animals before adding their new positions. The client interpolates movement while
reusing its render node. Inspection is requested separately; raw genes are not
sent in snapshots or inspection text.

Regional/species population counters include owned animals and juveniles.
Births, deaths and region transfers update them transactionally. Aggregates
cover blocks of 16×16 regions, avoiding a world-wide counter lock on every
animal mutation. New imports finish habitat preparation before publication.
Existing worlds backfill in bounded batches of four chunks: up to three from
one online player's surrounding 3×3 chunk area, with the remaining slots
advancing the global queue. Workers rotate through online poses without loading
a player list. With no players, all four slots advance the global queue.
Local suitable habitat receives one of the default two spawn attempts; the
other advances global replenishment. Empty habitat does not consume attempts.
Terrain edits continue to invalidate affected summaries. No region is activated
by this maintenance. This prioritizes exploration without promising an animal
on every visit: density, terrain, occupancy and visibility checks still apply.
Replenishment uses 80 animals/km² of suitable habitat, with target proportions
30% rabbits, 25% deer, 15% horses, 15% dogs, 10% wolves and 5% bears. Below 90%
of target, bounded spawn attempts avoid occupied tiles, building claims, nearby
players and predators near the world spawn. Breeding may exceed the target;
there is no culling.

Non-primary regions retire after the configured idle interval only when players,
subscriptions, joins, reads, checkpoints and writes have drained. The router
serializes retirement against a new join. Background jobs do not retain these
workers. Population repair is available as transactional, paged
`yonder_animal_pg:reconcile/4`; it repairs existing regional/species counters.

## Configuration

The `animals` application environment map overrides the defaults in
`yonder_animal:cfg/1`. Relevant budgets are `ai_ms=250`, `ai_budget=16`,
`jobs_ms=1000`, `jobs_budget=16`, `habitat_budget=4` (maximum 8), `spawn_budget=2`, `retire_ms=60000`,
`active_radius_m=128`, and `spawn_safety_m=128`. Every fourth background turn is
reserved for habitat maintenance/replenishment. Other settings include
`mutation`, `trait_effect`, `density`, `fullness_ms`, `starvation_ms`, `feed_ms`,
`feed_interval_ms`, `feeding_action_ms`, `weapon_action_ms`, `attack_ms`,
`wander_ms`, `threat_ms`, `spawn_interval_ms`, and `predator_spawn_safety_m`.
Invalid global values are rejected rather than removing work limits.

The `animal_species` map overrides each species' `health`, `speed`, `attack`,
`pregnancy_ms`, `maturity_ms`, `lifespan_ms`, `taming_feeds`, `share`, and `weight`.
Use positive durations and balanced species shares. Gene effects are interpreted
using the current configuration, so changing balance settings also affects
existing animals.

## Migration and matching builds

Stop the server and take the normal database backup before upgrading. Compile
the server and explicitly run `python3 scripts/world_admin.py migrate` from
`server/`, using the deployment's PostgreSQL environment. Startup does not
perform migrations. Migration 016 replaces existing live deer/rabbit ground
items with animal identities, fresh lifecycle timestamps and generated genes.
It removes obsolete wildlife claims while preserving carcasses and unrelated
world progress. Re-running migration is safe. Do not roll back to protocol 26
against an upgraded database without restoring its backup.

Build both protocol-27 endpoints: `rebar3 as prod release` in `server/` and
`cmake --build client/build --target yonder_client` at the repository root.
The supplied animated wolf, bear, horse and dog models are imported alongside
the existing animated deer and rabbit. All six use their movement clips without
restarting animation phase on position updates. Textures are capped at 1024 pixels;
the four supplied GLBs total 1.22 MB after optimization, down from 21.60 MB.
Original models remain untouched. Checksums and texture sizes are recorded in
[animal-optimization.json](../client/assets/animal-optimization.json).

![Six supplied animated animal models](benchmarks/animals/rendering.png)

## Verification and release status

Run `rebar3 eunit`, `python3 scripts/animal_integration.py`,
`python3 scripts/test_regional_simulation.py`, and
`python3 scripts/pg_integration.py --port 15439 --output /tmp/animal-pg.json`
from `server/`. Database tests create disposable PostgreSQL clusters. They cover
competing taming and conception commits, shared feeder consumption, publication
retries, region transfers, and 32 simultaneous births during a seven-day outage.
The recorded run passed 336 Erlang tests, 14 animal PostgreSQL scenarios, the
existing PostgreSQL suite, five consecutive regional tests, and all 12 client
tests. Build and test evidence is summarized in
[verification.json](benchmarks/animals/verification.json).
Run `ctest --test-dir client/build --output-on-failure` for the client suite.
The saved rendering image and verification counts above predate the Vulkan
migration. The current `vulkan_assets` CTest checks all shipped YMS meshes,
skeleton bind poses and animation matrices. See the
[Vulkan checks](../client/README-vulkan.md#checks) for current graphical coverage;
the retired animal-gallery benchmark is no longer available.

The component capacity script, `python3 scripts/animal_capacity.py`, compares
512-, 8,192-, and 65,535-tile dimensions with the same nearby animal workload,
and separately seeds 100,000, 1,000,000 and 2,000,000 durable animals. Results,
hardware, concurrency and source fingerprint are recorded in
[component-capacity.json](benchmarks/animals/component-capacity.json).
These are component measurements, not an end-to-end TCP qualification. The
foreground probe is a database read while due-event batches drain in an
aggressive 10 ms background loop; the production scheduler defaults to 1,000 ms.
The initial measurement found that density validation scanned all two million
entity rows for each local write: its predicate included buried items and could
not use the surface-only index. Migration 016 adds the covering root-density
index. Before/after evidence is retained in
[component-capacity-before-density-index.json](benchmarks/animals/component-capacity-before-density-index.json)
and the current component report; the latter includes the query plan.

`python3 scripts/animal_tcp_capacity.py` runs protocol-27 TCP movement on fully
prepared 512×64, 8,192×64 and 65,535×64 maps. `--dormant` holds the map at
65,535×64 and adds 100,000, 1,000,000 and 2,000,000 remote records with overdue
food events. Each run uses two players and 64 nearby dogs for 15 seconds. It
checks that nearby animal updates commit, records region count and background
progress, and samples VM memory and queues. The foreground gate compares
movement acknowledgement p95, excluding login and initial streaming. Reports:
[tcp-width-capacity.json](benchmarks/animals/tcp-width-capacity.json) and
[tcp-dormant-capacity.json](benchmarks/animals/tcp-dormant-capacity.json).

The September 10 measurement used an Intel i9-10910 at 3.60 GHz, 64 GB RAM,
macOS 26.6.2, PostgreSQL 18.6 with 64 MB shared buffers, and OTP 29. TCP runs
used two Erlang schedulers; the component run used four. Server and SQL source
fingerprints stayed unchanged throughout each run.

Movement acknowledgement p95 was 49.1, 48.4 and 48.1 ms across the three map
widths (no increase over the baseline in this sample). With 0, 100,000, 1,000,000 and 2,000,000 dormant
animals it was 49.2, 48.6, 48.0 and 48.1 ms (no increase over the baseline in
this sample). All 64 nearby
animals committed updates in every run; the largest dormant fixture committed
960 nearby animal revisions and settled 144 dormant events in 15 seconds,
with no background errors and one active region. This measures a narrow movement
workload while a backlog drains, not the time to recover an entire dormant world.

Component AI p95 was 1.676–1.702 ms, with 69,420 bytes of retained fixture state
at every width. Foreground database-read p95 was 426, 389, 456 and 415 microseconds
across the dormant-record fixtures (maximum increase 7.04%). Short sample and
cache effects prevent interpreting lower samples as a speedup. The two-million-record entity/animal
relations occupied 2.61 GB. The local density query used the added index and took
0.838 ms, compared with the original full scan's approximately 119 ms.

`python3 scripts/animal_stress.py` adds 60-second runs with 512 animals and
16 players concentrated together, 256 animals and 16 players across eight
regions, and 128 animals with eight players on a region boundary. The dispersed
case repeats after disconnect/retirement. These use production AI and database
budgets, with the retirement idle delay shortened to one second. Results are in
[tcp-stress.json](benchmarks/animals/tcp-stress.json).

All stress cases passed on the final source. Movement p95 was 48.5 ms for the
512-animal herd, 48.0 and 48.1 ms for the two dispersed waves, and 48.2 ms at the
region boundary. Every animal updated; no input timeouts, unexpected disconnects
or lifecycle errors occurred. The dispersed case returned from eight active
regions to one after each disconnect, and the boundary case returned from two
to one.

The initial boundary run exposed a stale animal chunk index that could crash
replica eviction. A subsequent run exposed movement starvation when object
changes repeatedly discarded terrain caches. Both were fixed, with deterministic
regression coverage for moved-object eviction and retained terrain reads.
[The initial stress report](benchmarks/animals/tcp-stress-before-replica-fix.json)
records the failed boundary case; it is not a passing capacity result.

These short runs use the development machine, not an exclusive qualification
host. They establish repeatable measurements, not production capacity. The regional
fixture now acknowledges and retries explicit terrain-loading rejections after
seam-cache invalidation, instead of waiting for an action that never started.
Unexpected rejections still fail, and protocol waits have absolute deadlines. The
full combat, extended-soak and recovery-load qualification matrix remains
incomplete. Cross-region object changes still restart bounded chunk object
streams; the boundary fixture therefore measures substantially more replication
traffic than a single-region herd, and that remains a scaling bottleneck.
The eight boundary clients received 25.24 MB over their 60-second run. Default replenishment allows at most two spawn
attempts every four background turns, so filling a large empty world is also
limited by that configured rate and successful habitat searches.

**Not release-qualified:** the full 65,535-square world remains beyond the
existing capped coarse-overview loader; the full qualification matrix is not
complete. Animal art is now supplied and integrated. Both the complete
76-model renderer and the dedicated animal renderer pass. The former hillside
failure was resolved by using trunk geometry, rather than flexible branches,
for imported felled-tree ground support.
Matching development builds do not waive these release gates. Additional
machines or database partitioning require separate qualification work.

### Habitat priority update

Migration 017 adds a partial due index containing only suitable habitat. Stop
the local server, run `python3 scripts/world_admin.py migrate` in `server/`,
then restart with `rebar3 shell`. Existing world progress is preserved; logged-in
players' current positions drive priority, independently of world spawn.
Previous capacity measurements predate this maintenance change and are not a
fresh performance qualification of it.

### Forest spawning correction

Trees do not block animal spawning on their tiles and are excluded from spawn
occupancy payload reads and budgets. Buildings and other surface occupants
still block spawning. Each check reads at most 2,049 non-tree size records,
then fetches at most 2,048 objects with a combined payload budget of 1 MiB in
one query. Over-budget chunks defer spawning; occupancy is revalidated under
the existing commit locks. Buried objects do not block surface wildlife.
The isolated animal suite verifies spawning on a tree tile in a 300-tree
chunk, rejection when another animal occupies that tile, and retry safety.
Animals ignore tree trunks in movement, local route searches and attack checks.
Walls, water and steep terrain still constrain animal movement. Player tree
collision is unchanged; dormant animals perform no collision work. This
correction requires a server rebuild/restart, with no additional migration.

### Examination, rendering and inventory recovery fixes

Animal examination uses the 100 m visibility range on the same reachable floor.
Feeding, attacking, naming and breeding retain interaction reach. The supplied
animal meshes all face +Z, so their render heading includes a half-turn
before applying game yaw. Movement interpolation uses the observed update
interval (250–1,000 ms), coalesces duplicate poses and interpolates rotation.
Chunk refreshes preserve animal nodes and animation phase until the final page
reconciles removed animals. Snapshot reset/unload clears reconciliation state.
Picking preserves kind-11 animal descriptors as entity targets. Previously the
client treated them as terrain descriptors and sent examination to tile (0, 0),
which produced the misleading distance/floor error. Renderer regressions use
the actual animal descriptor and verify picking and heading for all six species.

Startup loads the application's modules before storage workers read saved terms.
This makes persisted animal field atoms available to the safe decoder in a fresh
VM, including when wildlife has spawned around the world spawn. Without this,
startup could fail with `object_bundle` / `{invalid_operation,badarg}`. Run
`python3 scripts/test_cold_start.py` from `server/` to seed all six species in one
process and verify startup in another; unknown atoms remain rejected.

A live Alice session with 103 inventory roots exposed a separate death-admission
failure: the old 62-root corpse transaction could never complete. Death now has
a dedicated 256-row maximum (254 inventory roots plus player and corpse), while
ordinary transactions retain 64 rows and all requests retain the 128 KiB byte
limit. Admission failures are logged. This is a bounded increase, not support
for arbitrary inventory sizes. Isolated PostgreSQL verifies 103 roots transfer
atomically, cold nested contents remain intact, and replay is idempotent.

The related transaction audit also removed the total-child-count rejection for
one-child changes in large containers: unchanged siblings need no locks or
payloads. A 103-child container regression requires only three rows. Existing
loose-inventory decay already batches 32 rows; individual pickup/withdrawal uses
an ancestor chain. Larger recursive decay batches and corpse spills still have
separate limits: an oversized container can exceed automatic settlement's
budget, and unearthing a decayed corpse with more than 60 contents explicitly
rejects the spill. These paths require further batching before claiming
unrestricted large-container lifecycle support. Existing capacity measurements
predate these changes.

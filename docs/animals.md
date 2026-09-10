# Animals and husbandry

Protocol 27 adds persistent kind-5 animals: rabbits, deer, horses, dogs, wolves,
and bears. Rabbits, deer, horses and dogs flee threats; wild wolves and bears hunt animals
and players. Tamed predators stop hunting. Riding and combat companion orders are
not implemented.

## Playing

Activate suitable food and use **Feed / tame** repeatedly. Herbivores accept
blackberries, wheat, barley, carrots, onions, and potatoes; dogs and predators
accept raw or cooked meat. Each feeding consumes 0.2 kg, with a two-minute wait
between feedings. An owner can order **Follow me** or **Stay here**. Activate a
hunting weapon to attack; attacks spend stamina and weapon condition. Other
players and predators can kill owned animals. Attacked tame animals flee briefly.
Predator wounds revalidate the current player position, mine status and obstacles.
Death leaves a carcass that can be
butchered with a crafting knife.

Inspect an animal to see owner identity, sex, age, health, food endurance,
expressed traits, parent identities, pregnancy, and breeding readiness. The
inspection panel lets the owner name it and select a nearby mate. Names use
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
animal mutation. Habitat is prepared per chunk and updated after terrain edits.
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
`jobs_ms=1000`, `jobs_budget=16`, `spawn_budget=2`, `retire_ms=60000`,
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
The renderer fixture is
`YONDER_RENDER_ANIMALS=1 client/build/bin/yonder_render_benchmark client/build/_deps/ogre-build/lib/macosx --models`.
It checks all six imported skins, deformation, animation phase continuity, node
reuse and cleanup, and
writes `yonder-animals.png` to the system temporary directory.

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

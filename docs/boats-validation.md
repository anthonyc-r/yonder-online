# Boat deployment and validation

## Updating an existing world

Stop the server and retain the normal database backup. From `server/`, using the
same PostgreSQL environment as the existing world:

```sh
rebar3 compile
python3 scripts/world_admin.py migrate
python3 scripts/world_admin.py ready
```

Migration **021_vessels.sql** follows 020. It adds vessel and attachment indexes
with deferred identity foreign keys, without rewriting or replacing existing
worlds. Use the administrative migrator; startup checks schema/checksums and does
not silently migrate. Do not edit an applied migration or run world preparation
again to upgrade an existing world.

Client and server now use **protocol 37** (the implementation baseline was 36).
Both must be rebuilt and deployed together. Item IDs 178–197 and ship action IDs
800–840 / preview IDs 850–854 are appended; existing IDs retain their meaning.
Weaving is appended as skill 23.

From the repository root:

```sh
python3 server/scripts/generate_expansion.py
cmake --build client/build -j4
```

For a fresh client build, configure `client/build` using the platform instructions
in the project README first. The imported models, textures, icons, catalogue and
shared geometry are checked into the repository; Meshy is not required at build
or runtime. Source GLBs and intermediate imports are local staging files under
`tools/vessels`, with provenance and source checksums in the committed ledger.

## Persistence and authority

Vessel roots are persistent item entities. Fixed holds, individual cargo, animals,
passenger membership and loose objects retain independent identities. Attachments
store local positions. World positions are resolved through the root, so sailing
does not rewrite every cargo identity each tick. Ordinary movement performs no
synchronous database calls; checkpoints are asynchronous at five-second intervals.

The anchor region owns simulation. Crossing freezes the vessel, drains pending
passenger/root mutations, saves the root and online passengers together, then
transfers all sessions. Revision, owner epoch, command and regional fences reject
stale mutations. Offline passengers resolve their region through the root.
Handoff recovery checkpoints are anchored; transient continuation is claimed only
by the current destination process after the crew joins. Crash/restart does not
replay that continuation.

The server runs vessel motion in the regional 20 Hz scheduler and coalesces
transform/attachment packets. The client interpolates the ship and its passengers
on one timeline. Local helm prediction is capped at 150 ms; deck input replay is capped at
250 ms and reconciles in ship-local coordinates. Attached players ignore ordinary
world-position corrections and select animation from deck-relative motion.
Collision decisions remain authoritative on the server, using bounded local
sweeps with obstacle sliding. The caravel collision stair follows the visible
quarterdeck steps. No mesh triangle collision runs on the server.

Carried passengers retain their existing checkpoint and subscription schedules;
only pose/AOI state changes during hull movement. Vessel snapshots carry their
positions together, while ordinary player packets are retained for facing changes
and disembarkation. `vessel_tick` histogram and `vessel_tick_max_us` metrics report
regional vessel simulation cost. The populated TCP fixture logs mean and maximum
tick times with 24 passengers, 240 cargo items and six animals.

## Reproducing checks

From `server/`:

```sh
rebar3 eunit
rebar3 compile
python3 scripts/test_vessel_integration.py
python3 scripts/test_death_integration.py
python3 scripts/test_expansion_integration.py
python3 scripts/test_regional_simulation.py
```

The Python wrappers create isolated PostgreSQL clusters and temporary worlds;
they do not use the saved game database. The vessel TCP fixture starts its own
server on an ephemeral port. From the repository root:

```sh
ctest --test-dir client/build --output-on-failure
```

The vessel fixture covers paired contribution persistence, replayed launch,
independent hold identities, conflicting helm mutations, boarding location
recovery, cargo transfers, deck drops/pickup and attached death replay. Animal
coverage includes ownership/capacity checks, pregnancy reservation, exactly-once
birth, unloading, automatic ration feeding, starvation and recoverable carcasses.

The populated TCP scenario carries **24 passengers, 240 cargo identities and six
animals** across a Galleon's regional boundary. It verifies every session moves
to the destination, then kills that region and checks an anchored reconnect with
24 reserved passenger places.

Pure tests cover recipe totals, individual and paired contributions, failure and
insufficient materials, water/depth/rotating hull checks, wind no-go angles,
capacity, no nesting, full loose-deck death admission, transforms and protocol
round trips. Client tests cover bounded prediction and shared deck geometry.

## Recorded results

Validated locally on 20–21 September 2026. [Recorded logs and results](validation/boats/results.json) accompany the implementation:

- Matching Erlang server and C++ client builds completed, protocol 37.
- **473 Erlang EUnit tests passed.**
- **All 22 CTest suites passed across the main run and isolated reruns.**
  Initial runs had asynchronous asset-loading timeouts in `world_state`,
  `ambient_wildlife` and `crawling_wildlife`. Each affected suite subsequently
  passed alone. Some recorded wall times include host interruptions and are not
  performance measurements. The final preview/repeat-action checks also passed.
- Vessel PostgreSQL transactions and the populated Galleon TCP crossing/restart
  passed. Foreground fixture commits are replayed with the same operation key to
  check exactly-once effects, including repair, boarding, cargo, drops, animal
  unload and corpse recovery. Two different players compete for the helm.
- Existing death, expansion and regional-simulation PostgreSQL/TCP suites passed.
  The regional fixture now explicitly confirms respawn, as protocol 36 requires.
- Full-sail and furled Galleon captures, each with 24 crew, were inspected using
  Vulkan validation: **zero validation errors**. Existing unused shader
  input/output warnings remain. Preview screenshots now wait for imported assets
  to load instead of recording placeholder geometry.
- All 19 assets have imported meshes, PBR maps, icons, isolated references,
  four-angle reviews and a checksum ledger. **285 / 360 credits used**;
  no replacement generations were purchased.

[Full sails and crew](art/vessels/galleon-vulkan.png) ·
[Furled sails and crew](art/vessels/galleon-furled-vulkan.png) ·
[Asset ledger](art/vessels/ledger.json)

## Scope of validation

The automated checks exercise the scenarios above. They do not constitute an
exhaustive crash injection at every PostgreSQL commit boundary or a prolonged
network-latency soak with human players fighting and walking on moving decks.
The authored deck platforms/stairs are deterministic approximations of the
imported exterior geometry; sail furling uses separated panels, not cloth physics.
The five-second movement checkpoint may lose recent travel on a crash; recovery
preserves identities and resumes anchored.

The migration has been exercised in isolated test databases. It has **not** been
applied to the user's saved world by this task. Use the explicit upgrade commands
above before starting the matching builds against that world.

# Fishing

Protocol **33** adds Fishing, metal hooks, rods, worms, eight fish species and
client-rendered ambient schools. Apply SQL migration **018** and build matching
client/server binaries. Existing characters and world objects are preserved.

## Playing

Forge a metal hook by activating hot metal and using it on a small or large
anvil. Hooks use the existing metal density and forging rules. Activate a crude
knife (or crafting knife) on a shaft to assemble a rod; have 0.05 kg rope and one
complete hook in inventory. Rod assembly uses Carpentry.

Activate the rod, right-click nearby water and choose **Fish**. Each valid
completed cast catches one fish. Fishing takes 30–60 seconds depending on
Fishing skill, effective rod quality and stamina. The existing action queue and
R repeat work normally; Escape cancels the current cast and queued work.

Bait is automatic: worms first, then dough, then raw meat; lowest item ID breaks
ties within a type. The action label names the bait and binds that item for this
cast; losing it invalidates the cast even if other bait remains. A completed cast consumes
0.01 kg, wears the rod and trains Fishing. Cancelled or invalidated casts give
nothing and consume no bait. Fishing does not train Mind. Missing skills default
to 1.0 on recovery.

**Gather worms** on dirt, grass or clay banks sharing an edge with water. This
uses Foraging and the normal gathering duration/cooldown. The cooldown and worms
commit together at completion; cancelling before completion consumes neither.

The player must be on the surface and not swimming. Target water must be at
least 0.5 m deep at the tile centre and within the existing tile interaction
range. Requirements are checked when work starts and when it finishes.

Species weights are fixed for this first version:

- Rivers: trout 45%, perch 30%, eel 15%, pike 10%.
- Lakes: carp 45%, perch 30%, pike 15%, eel 10%.
- Sea: mackerel 50%, bass 30%, cod 20%.

Catches have species-specific default weights with the standard ±20% variation
and skill/tool-dependent quality. Raw fish and worms decay as food. Put raw fish
inside a fire container to cook them using existing heating/batch rules. Cooked
fish have the nutrition profile of cooked meat; raw fish cannot be eaten.

## Visible schools

Ambient fish are enabled during normal play and have no UI toggle; previously
saved visibility preferences are ignored. `YONDER_NO_AMBIENT_FISH=1` disables
schools for benchmarks without changing fishing or sending a server command.

The client constructs deterministic three-fish schools from tile coordinates
and the tile's habitat. Shared meshes, GPU culling and shader animation keep
work bounded. At most 96 fish are submitted within 32 m of the camera, fading
between 24 and 32 m. They cast no shadows and have no pickable identities.

Paths stay inside their tile, with a conservative 1.2 m minimum depth at every
corner. Schools rebuild when affected terrain revisions change, and are freed
when their chunks unload or leave the nearby area. Fish render before water so
existing refraction and depth colouring remain effective. Visible individuals
are atmosphere; catching a fish does not remove an individual visual for other
players.

There are no server fish entities, movement packets, AI ticks or population
writes. Each loaded terrain chunk carries one cached 256-byte habitat page.
Inventoried catches are ordinary durable items.

## Existing-world upgrade

Stop the game server before applying these commands. From `server/`:

```sh
rebar3 compile
python3 scripts/world_admin.py migrate
python3 scripts/world_admin.py list
python3 scripts/world_admin.py fishing-habitats WORLD_UUID
python3 scripts/world_admin.py ready
```

Replace `WORLD_UUID` with the intended world's ID from `list`, then restart the
server and use a protocol-33 client. No reset or reimport is required. The admin
command refuses updates to active worlds while storage connections are open.
Normal server startup never performs classification or schema changes.

For `debian@server`, `./server/scripts/deploy.sh --backfill-fishing` from the
repository root builds the release, backs up the database and runs this same
explicit backfill while the game service is stopped. Subsequent deployments
omit the flag to preserve authored classifications.

The backfill samples existing committed terrain, identifies broad water cores
at least four tiles from dry land, classifies boundary-connected cores as sea
and enclosed cores as lakes, and expands their shoreline fringe by three tiles.
Remaining narrow waterways are rivers. This is a geometric approximation;
authored labels resolve ambiguous coves, broad rivers and connected basins.

The editor records generator provenance and supports **Paint fishing habitat**,
a habitat overlay and **Classify fishing water**. To apply authored labels to an
existing world, save a map with matching dimensions and run:

```sh
python3 scripts/world_admin.py fishing-habitats WORLD_UUID --map path/to/map.ymap
```

Only habitat labels and chunk revisions change; terrain, objects, inventories
and characters are preserved. Backfill replaces labels throughout the world;
use `--map` when preserving authored distinctions. Newly flooded unclassified
tiles remain unfishable until an explicit habitat update. Old classifications
remain stored on dried tiles, but water depth always gates fishing and visuals.
New world preparation imports labels when present, otherwise classifies terrain.

## Verification

- `rebar3 eunit`: catch rules, bait ordering, species weights, timing, cooking,
  hook/rod crafting across metal densities, and habitat classification.
- `python3 scripts/test_fishing_integration.py`: isolated PostgreSQL fault
  injection, concurrent command replay, restart, habitat-only updates, live
  casting/queue cancellation and worm exhaustion.
- `python3 scripts/test_command_integration.py`: durable TCP commands and recovery
  with the real C++ protocol implementation.
- Client CTest `ambient_fish`: deterministic placement, population cap, dry-ground
  rejection, terrain edit invalidation, toggle and unload cleanup.
- Editor CTest: generation and habitat save/load including legacy absence.

A 2560×1600 water benchmark on an AMD Radeon Pro 5700 XT (MoltenVK, vsync;
30 warmup and 60 sampled frames, same scene) measured median frame times of
16.55 ms with schools disabled and 16.51 ms enabled. CPU scene extraction was
0.104 versus 0.164 ms. GPU main-pass time was 2.950 versus 2.977 ms and opaque-pass
time was 4.544 versus 4.452 ms. The enabled scene submitted 78 additional fish
instances. These are local measurements, not a hardware-wide performance guarantee.

An isolated PostgreSQL/TCP comparison against the previous revision used the
same 12-player dense movement workload for 20 seconds, seed 31. All three runs
(baseline and two updated runs) passed, with 4,812 offered inputs each:

- Mean server motion tick: 0.294 ms before; 0.286 and 0.263 ms after.
- Action acknowledgement p95: 48.5 ms before; 48.2 and 48.3 ms after.
- Database requests: 1,276 before; 1,201 and 1,238 after. Terrain reads still use
  the existing query; schools add no queries or periodic writes.
- Received traffic: 7.88 MB before; 8.19 and 8.57 MB after. The fixed protocol
  addition is 256 bytes per terrain chunk and two bytes per skills packet;
  timing-dependent stream cancellations and pose counts also vary between runs.
- World-probe p99: 1.0 ms before; 1.9 and 0.9 ms after. A 528 ms startup outlier
  in the first updated run did not recur (repeat maximum 13.6 ms).

Reproduce the server workload with `python3 scripts/tcp_load.py --local-fixture
--players 12 --seconds 20 --layout dense --scenario movement --seed 31 --output
/tmp/fishing-server.json`. These short local checks do not replace a production
load qualification. Ambient graphics have no server toggle, positions, update
messages or entity lifecycle; the graphics comparison above runs on the client.

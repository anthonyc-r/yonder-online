# Implementation programme

**Milestones 1–5 are implemented and closed, 8 September 2026.** The server uses
PostgreSQL for all live persistence, asynchronous economic completion, durable
reconnect-safe commands, bounded terrain/object residency and paged streaming.
The C++ client implements protocol 20 and bounded distant terrain rendering.
The closure evidence and reproduction commands are in
[milestones 1–5 verification](benchmarks/2026-09-08/milestones-1-5.md).

Milestones 6 and 7 remain open. This closes the implementation and regression
gates for 1–5; it does not certify either hosting tier, deploy this work, or reset
an existing world. Historical results remain in the dated benchmark directories.

## Accepted targets and scope

- First: at least 500 players, 2 vCPU / 4 GiB, including PostgreSQL. This is a
  required target, not a capacity claim; qualify on the target host with full
  offered load, production-map gameplay, resource headroom and soak evidence.
- Final: 16 km × 16 km, 2,000 players, 200 mutually visible players, one BEAM VM
  and PostgreSQL on 16 vCPU / 32 GiB.
- Preserve crafting, terrain editing, dropped items, walls, trees, nested
  containers, condition, consumption, death/respawn and weather.
- Wildlife, new combat, taming, mounts, genetics and breeding were removed from
  this programme on 7 September. No animal work is part of these gates.
- Startup never imports, resets, replaces or silently changes the storage backend.
  Development resets and coordinated upgrades require explicit administrative
  actions. Existing world data is preserved.

## Closed milestones

### 1. Reproducible measurement and regression infrastructure — closed

The isolated TCP harness uses the actual protocol and PostgreSQL runtime. It
covers movement, flooding, sequence/expiry invariants, travel, actions, login
bursts, nonreaders and restart/rejoin. Results record workload, build/runtime/map
identity, hardware, acknowledgements, RTT, errors and server telemetry. Bounded
histograms distinguish network RTT from server processing. Correctness and
hardware latency acceptance are separate result fields.

Manual CI workflows retain their `workflow_dispatch` trigger. The correctness
workflow includes Erlang and C++ tests, Python live integration, isolated TCP
checks, full 8,000²/8,192² world residency, and PostgreSQL transaction/import/
backup/recovery fixtures. The benchmark workflow supports the dedicated runner.
Current local protocol-20 evidence includes every TCP scenario and demonstrated
slow-reader disconnection in a 100-player crowded workload.

### 2. Bounded networking and authoritative movement — closed

Server-owned movement runs every 50 ms, consumes the latest sequenced intent,
and expires input after 250 ms. Sessions fence requests and intent slots to the
current world. Decoding, command admission, outboxes and socket sends are bounded;
poses coalesce by identity, while lifecycle events preserve reliable ordering.
Sessions dispatch one asynchronous request with a FIFO capped at 16 commands /
16 KiB, allowing movement and output to continue during storage waits.

Nearby player poses publish at 10 Hz within 25 m and 5 Hz beyond that within
50 m visibility, using bounded mailbox slices and wire batches. Chunk and
container viewer indices avoid whole-population event broadcasts. Condition
updates are compact; forage expiry and enclosure searches have explicit budgets.
The client bounds intake, decoding and sends per frame. Movement invariants,
backpressure, stale sessions, restart fencing and nonreaders have passing tests.

### 3. PostgreSQL gameplay, asynchronous completion and recovery — closed

Normal startup loads an explicitly prepared active PostgreSQL world. Mnesia and
its runtime branches/dependencies are removed. The supervised bounded pool,
asynchronous authentication and player reconstruction, stable identities,
runtime fencing, five-second staggered checkpoints and explicit world
administration are wired into the live server.

Every live durable gameplay transition uses a materialized plan and asynchronous
commit completion: transfers/containers, crafting/knapping/combining, dig/fill/
walls, trees/wood, forage reservation/reward, consumption, decay, burial,
death/respawn, logout and recovery settlement. The commit gate reserves conflicting
resources and admits at most 64 operations / 8 MiB. Unknown outcomes retry the
same operation; success is published only after commit. Completion merges into
current motion/physiology rather than restoring an old player snapshot. Identity
allocation and cooldown expiry are asynchronous and bounded too.

Protocol 20 gives durable commands UUIDs and expected player revisions. A durable
journal claims and finishes commands, rejects payload reuse and stale revisions,
replays saved results, and marks interrupted prior-runtime actions. The real C++
client retains at most 32 queued commands, sends one at a time, and replays the
identical in-flight bytes after reconnect. World generation, endpoint and account
changes fence that queue. Command results are committed with economic changes.

PostgreSQL and live runtime fixtures cover rollback, uncertain outcomes, outages,
replay, restart, nested identities, terrain seams, consumption, death, burial and
backup restoration. Both the production NetClient fixture and a graphical
ClientApp fixture reconnect after a committed drop whose reply was not consumed;
the world renders and exactly one item remains in inventory after replay.

### 4. Bounded world residency and maintenance — closed

The bounded `.ymap` importer writes canonical packed terrain. Runtime startup
loads spawn pages and bounded coarse samples, with other detailed terrain loaded
asynchronously on demand. The default terrain limit is 4,096 pages; at most eight
pending reads count against it. Spawn, players and incomplete joins pin required
pages. Eviction examines at most 32 pages per pass.

Ground/buried objects, walls, trees and cooldowns activate by chunk. A worker
reconstructs at most 4,096 entity rows / 4 MiB / 64 containment levels, using
revision-checked SQL pages of 128 rows / 64 KiB. Two reads may be pending. The
owner uses a default 256 MiB object retention-charge budget, reserves read capacity,
accounts committed growth, and evicts inactive chunks in bounded passes. Database
mutation density checks prevent growth beyond activation limits. Cached entity
rows are pruned incrementally; cold walls are never assumed absent for enclosure
or interaction decisions.

The shared read cache is supervised, deduplicates reads, invalidates committed
resources and limits retained charge to 64 MiB. Producer admission precedes its
mailbox. The supervised maintenance worker drains the durable terrain
consolidation queue one job at a time without changing logical chunk revisions.

Actual 8,000² and 8,192² imports/startups passed bounded heap, terrain-page and
frame checks. Repeated travel across an 8,192-wide world exercises cold loading,
eviction, row pruning, dense mixed objects, revision restart and background
consolidation. This establishes implementation bounds, not the final combined
population/workload capacity.

### 5. Paged streaming and bounded client terrain — closed

Nearby snapshots use a terrain-only chunk begin and revisioned object pages of
at most 64 records. Per-session queues hold at most 81 chunk descriptors;
continuations rotate among sessions. Movement/unload cancels obsolete work, and
committed object changes restart stale snapshots with a new epoch. Visible ground
decay settles asynchronously while streaming. The client rejects stale epochs,
wrong offsets and pages after unload, with explicit stream/object count limits.

The distant overview uses revisioned pages of at most 1,024 points (4,122 framed
bytes), with at most 1,048,576 samples. The client assembles pages without exposing
an incomplete revision. Near terrain occupies at most 256 canonical pages.
Distant terrain uses a quadtree with at most 2,048 leaves and 4,096 tree cards;
mesh generation refines around near-terrain holes and shares exact seam heights.
It does not allocate a full-resolution distant mesh or whole-world tree-card list.

C++ bounds/protocol/socket tests pass under address and undefined-behaviour
sanitizers. Actual renderer checks cover all near/far seams, repeated load/unload,
LOD edge agreement, local tree invalidation, and full 8,000²/8,192² worlds. Each
full-world fixture produced 20,385 far-land vertices, below its 400,000-vertex gate.

### 6. Regional simulation and ownership — closed

Independent regional simulation, fenced player handoff, shared boundary replicas
and region recovery are implemented. Each 256 × 256 tile region owns
its 20 Hz simulation and local action/condition/checkpoint work. Sessions bind
directly to owners; the router handles activation and bounded login/recovery.
Public visibility remains 10/5 Hz. Terrain/object residency and retained
commits have shared admission limits; climate and distant overview are shared.
PostgreSQL tests cover directory replacement and actor fencing; real TCP
tests cover handoff, nested inventory, seam edits, contested pickup and source/
destination failures without restarting unrelated regions. This completes the
implementation scope; final capacity certification remains milestone 7. See
[regional verification evidence](benchmarks/2026-09-08/regional-ownership/README.md).

## Remaining programme

7. **Open (formerly milestone 10):** combined existing-gameplay workload
   qualification, one/eight-hour soaks, fault recovery, admission/draining/
   readiness and deployment hardening. Depends on regional ownership; no animals.

Final qualification must cover dispersed players, a 200-player crowd, pristine
and fully edited terrain, dense items/walls/trees, nested inventories, login bursts,
travel and storage/owner failures on both hosting tiers. Gates remain p95
authoritative response <50 ms, p99 <100 ms, no growing queues or action timeouts,
stable memory, and 30% combined CPU/RAM/network headroom including PostgreSQL.

The previously accepted local 100-player crowd p95 of 50.3 ms remains adequate
for development. The current 60-second crowded nonreader check reports p95/p99
51.1/54.0 ms and disconnects all 20 nonreaders. These local results do not certify
the strict hosting gate; further local microtuning remains deferred.

## Upgrade and continuation

This implementation requires a coordinated **protocol 20 client/server upgrade**
and explicit PostgreSQL migration through **schema 12**. Migration 9 adds the
command journal; migration 10 adds/backfills the terrain maintenance queue;
migration 11 adds the sparse regional ownership directory; migration 12 adds
player/command incarnation fences.
Use the existing [administrative migration procedure](postgresql-foundation.md#administrative-commands)
against the intended database before starting the updated server. Startup checks
schema readiness and never performs a reset. No deployment or migration of an
existing user world was performed during this implementation.

Continue with milestone 7: combined gameplay qualification and extended soaks,
then admission/draining/readiness and deployment hardening. Regional recovery
checks and short TCP workloads are correctness evidence, not a 2,000-player or
hosting-tier capacity certificate.
Detailed contracts remain in
[architecture](architecture.md), [PostgreSQL storage](postgresql-foundation.md),
[wire protocol](../protocol/messages.md) and [benchmark instructions](server-benchmarks.md).

# Implementation programme

This tracks the accepted server scalability programme. Capacity targets are not
certified until measured on the target hardware. No startup or test may reset an
existing world implicitly.

**The full programme is not implemented.** The current changes deliver the first
observability/movement work and a tested PostgreSQL storage foundation. Live
gameplay still uses Mnesia. Transfers, crafting and local terrain actions now
use plans whose writes precede publication. PostgreSQL projections cover
transfers, inventory crafting and terrain edits; buried-object lifecycle
projection, remaining gameplay transitions, login, checkpoints and the live
asynchronous PostgreSQL action path remain to be integrated.

## Accepted targets

- First: 200 players, 2 vCPU / 4 GiB, including PostgreSQL.
- Final: 16 km × 16 km, 2,000 players, 200 mutually visible players,
  5,000 active animals (500 engaged/ridden), 50,000 additional inactive animals;
  one BEAM VM and PostgreSQL on 16 vCPU / 32 GiB.
- Development resets and coordinated protocol upgrades are allowed only through
  explicit administrative actions. Preserve existing gameplay otherwise.
- Six functional species; targeted PvE auto-attack; horses rideable; explicit
  parent selection. Offline feed exhaustion pauses progression without deaths.

## Milestones and implementation status

1. **In progress:** isolated TCP load harness, telemetry, reproducible results, CI.
2. **In progress:** bounded input/output, sequenced fixed-cadence movement,
   world/session fencing, compact condition messages and bounded local work.
3. **In progress:** PostgreSQL schema, bounded asynchronous pool, idempotent
   revisioned transactions, separate checkpoint records and recovery fixtures.
   Transfer/economic planning and an asynchronous commit gate are implemented. Remaining
   gameplay integration, five-second scheduling, durable action protocol changes,
   and the Mnesia cutover remain. Explicit preparation, publication, backup,
   archived reset and restore commands are implemented and tested.
4. **Foundation only; gate pending:** bounded `.ymap` import, canonical packed
   terrain, atomic entity/terrain mutations and snapshot consolidation are
   implemented in storage. Live terrain/object residency, cache budgets,
   background scheduling and subscription invalidation remain.
5. **Pending:** staged paged joins, revisioned/cancellable streaming, sparse client
   terrain and bounded quadtree distant rendering.
6. **Pending:** 256-tile regional owners, fenced transfer, boundary replicas and
   20/10/5 Hz prioritised entity replication.
7. **Pending:** stable wildlife identity, species state machines, activation,
   habitat spawning, bounded versioned navigation and authoritative collision.
8. **Pending:** combat, taming, rider/mount authority, animal visuals/interactions.
9. **Pending:** versioned genetics, persistent conception/birth, bounded offline
   progression and resource accounting.
10. **Pending:** combined workload qualification, one/eight-hour soaks, fault
    recovery, admission/draining/readiness and deployment hardening.

Milestones require focused tests and preserved existing tests. Final gates are
p95 authoritative response <50 ms, p99 <100 ms, no growing queues or action
timeouts, stable memory, and 30% CPU/RAM/network headroom. Server processing and
network RTT are separate measurements. Existing callback probes do not certify
TCP, PostgreSQL or NPC capacity.

## Verified changes

- Protocol 18 is implemented in the server, C++ client, bots and wire fixtures.
  A real TCP harness exercises movement, flooding, travel, actions, login bursts,
  nonreaders, stale sequences and restart/rejoin behaviour.
- Server-owned 50 ms movement reads one latest intent per active player; input
  expires at 250 ms. Sessions fence actions and intent slots to their world
  instance. Input decoding, request rates, outboxes and socket sends have limits.
- Pending poses coalesce by entity. Lifecycle events discard obsolete poses;
  chunk unloads cancel queued snapshots. Versioned independent terrain streaming
  still needs the later terrain/streaming milestones, so terrain snapshots and
  edits currently retain reliable ordering.
- Container viewer indexing, compact condition pushes, incremental forage
  cooldown expiry and explicit enclosure-search budget errors are implemented.
- Ordinary drops, ground pickups and withdrawals from carried/ground containers
  use pure transfer plans. The live Mnesia adapter commits their item/player
  writes together before applying caches or publishing changes.
- Wall crafting, knapping, recipe success/failure, combining, terrain fill and
  digging now share an economic transaction boundary. A dig commits the corner,
  reward, skill gain, tool wear and buried corpse removal/recovery together.
  Uncovering a skeleton spills at most 60 immediate contents per action; larger
  spills fail explicitly before any changes. Outcomes and new identities are
  materialized before transaction retries. The live adapter remains synchronous
  Mnesia, and protocol 18 still lacks client operation IDs for safe reconnect
  retries. Placement, burial, tree actions, consumption, decay and player death
  still require extraction.
- The PostgreSQL economy projection locks only changed inventory entities plus
  the player, groups terrain edits by canonical owner chunk, checks cached old
  corner values, and includes chunk revision preconditions. Missing allocated
  IDs require explicit absence; unmodified inventory items need no entity read.
  Buried-object spills are explicitly rejected by this projection until their
  separate child records can be included. Tests cover ingredient tombstones,
  saved crafting outcomes, stale terrain rollback, retry and backup restoration.
- The PostgreSQL transfer adapter updates stable parent/child rows without
  rewriting a moved container's descendants. The owner-local commit gate bounds
  pending work, blocks conflicting footprints, defers publication, preserves
  fences through uncertain outcomes, and requires refresh on replay. Tests cover
  both rolled-back transactions and committed operations whose completion was
  lost during pool failure. Transfer application preserves newer movement and
  condition state and rejects a replacement session.
- PostgreSQL tests cover migration replay/readiness, bounded admission, duplicate
  and concurrent retries, revision and owner/generation conflicts, checkpoint
  ordering, containment rollback, a terminated transaction backend, pool recovery
  and backup restoration. These verify storage primitives, not live gameplay.
- PostgreSQL import checks cover packed chunk extents, indexed trees, invalid
  inactive drafts, failure before reset, and restoration of the pre-reset
  database. Existing world data is retained after an explicit archived reset.
- Terrain and inventory storage mutations commit together. Tests cover stale
  terrain rollback, consolidation, later overlays, retries, and concurrent
  creations that cannot overwrite an existing identity. Interrupting snapshot
  consolidation preserves the prior snapshot and its pending edits. Exact 8,000² and
  8,192² geometry has canonical-owner tests; this is not large-map client
  qualification or a measured full-map import benchmark.

See [benchmark instructions and measured limitations](server-benchmarks.md),
[saved results](benchmarks/2026-09-07/) and the
[PostgreSQL foundation contract](postgresql-foundation.md).

## Next implementation boundary

Complete milestone 3 by extracting the remaining durable gameplay transitions, defining their
retry/revision command envelopes in the protocol, and applying in-memory results
and success messages only after transaction completion. Integrate asynchronous
reads and five-second checkpoint scheduling, then integrate the administrative
world preparation with PostgreSQL startup/readiness. Do not present the existing Mnesia
action path as durable merely because the new transaction tests pass.

The 100-player local crowd result still fails the final latency thresholds.
Milestones 4–10 and their release gates remain open; neither hosting tier is
qualified.

Latest transfer verification: 196 Erlang tests, four Python tests (including an
isolated live-world transfer/rollback fixture), a TCP movement/action smoke run,
and the expanded PostgreSQL transaction/import/reset/recovery suite passed locally.
Earlier C++ protocol and TCP movement/invariant/restart fixtures also passed;
this change preserves protocol 18. Results are saved in
`docs/benchmarks/2026-09-07/`; these development checks do not qualify a hosting
tier. The transfer-change 10-player TCP smoke run recorded movement p95 48.4 ms /
p99 50.6 ms. It offered 20 forage commands and received 10 action errors (the
fixture cooldown rejects repeated forage); it does not establish action latency.

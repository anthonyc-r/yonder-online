# Implementation programme

This tracks the accepted server scalability programme. Capacity targets are not
certified until measured on the target hardware. No startup or test may reset an
existing world implicitly.

**The full programme is not implemented.** The current changes deliver the first
observability/movement work and a tested PostgreSQL storage foundation. Live
gameplay still uses Mnesia. The database primitives have not yet been connected
to crafting, terrain edits, inventory actions or lifecycle acknowledgements.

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
   Gameplay integration, five-second scheduling, durable action protocol changes,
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

Complete milestone 3 by extracting durable gameplay transitions, defining their
retry/revision command envelopes in the protocol, and applying in-memory results
and success messages only after transaction completion. Integrate asynchronous
reads and five-second checkpoint scheduling, then integrate the administrative
world preparation with PostgreSQL startup/readiness. Do not present the existing Mnesia
action path as durable merely because the new transaction tests pass.

The 100-player local crowd result still fails the final latency thresholds.
Milestones 4–10 and their release gates remain open; neither hosting tier is
qualified.

Latest verification: 191 Erlang tests, C++ protocol fixtures, three Python
framing tests, real TCP movement/invariant/restart fixtures and the PostgreSQL
transaction/import/reset/recovery suite passed locally. Results are saved in
`docs/benchmarks/2026-09-07/`; these development checks do not qualify a hosting
tier. The latest 10-player TCP regression recorded p95 49.3 ms / p99 51.2 ms.

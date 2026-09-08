# Implementation programme

This tracks the accepted server scalability programme. Capacity targets are not
certified until measured on the target hardware. No startup or test may reset an
existing world implicitly.

Scope revised on 7 September 2026: original milestones 7–9 (wildlife/navigation,
animal combat/taming/riding, genetics/breeding/offline animals) are removed from
this implementation programme. The priority is completing existing gameplay and
replacing live Mnesia with PostgreSQL. Original milestone 10 becomes milestone 7.

**The full programme is not implemented.** Normal TCP gameplay now defaults to
PostgreSQL, with asynchronous authentication, stable player identities, runtime
restart fencing and staggered five-second checkpoints. Existing transfer,
crafting, terrain, object, forage, consumption and death plans commit before
publication. Live TCP and nested recovery tests exercise this path. The Mnesia adapter, dependency and all runtime branches have been removed.
The gameplay fixtures and TCP/callback harnesses use PostgreSQL. Live transfer
transactions now use bounded asynchronous completion with player/item fencing.
Decay preflight and other economic world calls still wait synchronously for the
pool, protocol 19 lacks reconnect-safe action IDs, and whole-world terrain/object
residency remains. These limitations keep milestone 3 open.

Latest continuation evidence: [asynchronous live transfers](benchmarks/2026-09-08/async-transfers.md).

Latest cutover evidence: [PostgreSQL live verification](benchmarks/2026-09-07/postgresql-live-verification.md).

## Accepted targets

- First: 200 players, 2 vCPU / 4 GiB, including PostgreSQL.
- Final: 16 km × 16 km, 2,000 players, 200 mutually visible players,
  one BEAM VM and PostgreSQL on 16 vCPU / 32 GiB. Animal populations are no
  longer part of implementation or capacity acceptance.
- Development resets and coordinated protocol upgrades are allowed only through
  explicit administrative actions. Preserve existing gameplay otherwise.
- Preserve existing crafting, terrain editing, dropped items, walls, trees,
  nested containers, condition, consumption, death/respawn and weather behaviour.
- Wildlife, new combat, taming, mounts, genetics and breeding are outside this
  programme. No animal-specific implementation or benchmark work is scheduled.

## Milestones and implementation status

1. **In progress:** isolated TCP load harness, telemetry, reproducible results, CI.
2. **In progress:** bounded input/output, sequenced fixed-cadence movement,
   world/session fencing, compact condition messages and bounded local work.
3. **PostgreSQL replacement complete; storage milestone incomplete:** PostgreSQL schema, bounded asynchronous pool, idempotent
   revisioned transactions, separate checkpoint records and recovery fixtures.
   Transfer/economic planning and the live asynchronous transfer commit gate are implemented. Remaining
   decay preflight and other asynchronous economic continuations, durable action protocol changes,
   broader outage/retry tests and real-client recovery validation remain.
   Normal startup, authentication and live five-second scheduling now use PostgreSQL. Explicit preparation, publication, backup,
   archived reset and restore commands are implemented and tested.
4. **Foundation only; gate pending:** bounded `.ymap` import, canonical packed
   terrain, atomic entity/terrain mutations and snapshot consolidation are
   implemented in storage. Byte-budgeted read caches, deduplicated asynchronous reads
   and revisioned object/container pages are tested foundations. Live residency,
   shared cache supervision and background scheduling remain. Live chunk subscriptions
   and packed terrain cache invalidation are implemented.
5. **In progress:** nearby client corners now occupy bounded resident pages, and
   network intake/decoding/sends have per-frame limits. TCP joins now defer terrain
   construction, streaming one chunk per world continuation and rotating between
   sessions with cancellation on movement/disconnect. Dense-object paging,
   revisioned/cancellable streaming and bounded quadtree distant rendering remain.
6. **Preparation in the current owner:** simulation/owner reconciliation remains
   20 Hz; other visible player poses publish at 10 Hz within 25 m and 5 Hz beyond
   that within current 50 m visibility, in bounded mailbox slices
   and bounded wire batches. Regional owners, fenced player transfer, boundary
   replicas and independent region recovery remain pending.
7. **Pending (formerly 10):** existing-gameplay workload qualification,
   one/eight-hour soaks, fault recovery, admission/draining/readiness and deployment
   hardening. Depends on retained milestones 1–6; no animal workloads.

Milestones require focused tests and preserved existing tests. Final gates are
p95 authoritative response <50 ms, p99 <100 ms, no growing queues or action
timeouts, stable memory, and 30% CPU/RAM/network headroom. Server processing and
network RTT are separate measurements. Existing callback probes do not certify
TCP/PostgreSQL hosting capacity.

## Verified changes

- Protocol 19 is implemented in the server, C++ client, bots and wire fixtures.
  A real TCP harness exercises movement, flooding, travel, actions, login bursts,
  nonreaders, stale sequences and restart/rejoin behaviour.
- Server-owned 50 ms movement reads one latest intent per active player; input
  expires at 250 ms. Sessions fence actions and intent slots to their world
  instance. Input decoding, request rates, outboxes and socket sends have limits.
- Pending poses coalesce by entity. Lifecycle events discard obsolete poses;
  chunk unloads cancel queued snapshots. Versioned independent terrain streaming
  still needs the later terrain/streaming milestones, so terrain snapshots and
  edits currently retain reliable ordering.
- Live sessions now await world joins/actions asynchronously, with one dispatched
  request and a FIFO capped at 16 commands / 16 KiB. Movement and output continue
  while replies are pending. Tests pause the world to verify admission limits,
  ordering, deadlines, disconnects and rejoin; initial state precedes queued updates.
- A chunk subscriber index delivers terrain seams, walls, trees and item changes
  beyond the interaction radius, deduplicates shared-seam recipients and removes
  departed viewers. The live nearby terrain cache reuses packed corners within a
  16 MiB retention-charge budget, invalidates only after commit, and serves chunks
  nearest-first. It does not replace whole-world server terrain residency.
- Container viewer indexing, compact condition pushes, incremental forage
  cooldown expiry and explicit enclosure-search budget errors are implemented.
- Ordinary drops, ground pickups and withdrawals from carried/ground containers
  use pure transfer plans. The PostgreSQL adapter commits their item/player
  writes together before applying caches or publishing changes.
- Wall crafting, knapping, recipe success/failure, combining, terrain fill and
  digging now share an economic transaction boundary. A dig commits the corner,
  reward, skill gain, tool wear and buried corpse removal/recovery together.
  Uncovering a skeleton spills at most 60 immediate contents per action; larger
  spills fail explicitly before any changes. Outcomes and new identities are
  materialized before transaction retries. The live PostgreSQL adapter still waits
  synchronously for economic commits, and protocol 19 still lacks client operation IDs for safe reconnect
  retries. Tree harvesting, forage, consumption, lazy decay and player death now
  also commit before publishing their changes; asynchronous integration remains.
- Wall placement now commits the inventory removal and occupied edge together.
  Burial commits ground removal, settled corpse/contents and shovel wear before
  publishing removal or closing viewers. Expiry discovered at burial completion
  commits corpse cleanup without shovel wear. Failed commits retain the source
  item and viewer state. The actor's closed container view survives subsequent
  condition scheduling.
- PostgreSQL wall placement allocates a typed wall identity and a canonical edge
  key. Migration 3 adds a unique live-world/edge index; separate owner processes
  cannot commit competing walls on one edge. The local commit gate also fences
  pending edge keys. Tests verify loser inventory rollback, replay, restore and
  explicit upgrade from schema 2 without deleting existing rows. Unkeyed older
  fixture records remain readable; occupancy protection applies to keyed walls.
- The PostgreSQL economy projection locks only changed inventory entities plus
  the player, groups terrain edits by canonical owner chunk, checks cached old
  corner values, and includes chunk revision preconditions. Missing allocated
  IDs require explicit absence; unmodified inventory items need no entity read.
  Burial uses a separate bounded projection for child records. Tests cover ingredient tombstones,
  saved crafting outcomes, stale terrain rollback, retry and backup restoration.
- Tree damage, felling, log production and stump removal commit their tree,
  ground item, tool and skill changes together. Tests check rejected publication,
  wood mass, stale overlays, tombstones and recovery in both storage paths.
- Forage reserves its tile durably when the timed action starts, preserving the
  existing cancellation/exhaustion rules. Rewards commit separately at completion.
  Consumption commits item mass and condition benefits together in the live
  adapter. Lazy ground/inventory decay checks its source before publication.
- Death commits a corpse and cleared inventory before respawn publication. Failed
  deaths block actions and retry at one-second intervals. PostgreSQL reparents
  top-level items without loading nested contents and advances the player ownership
  epoch so old-life checkpoints cannot overwrite the respawn state.
- PostgreSQL migration 4 adds indexed forage cooldowns, revisioned reservation
  changes, and generation-fenced expiry batches capped at 128 rows. A sequence
  prevents stale revisions from matching deleted/recreated cooldowns.
- Migration 5 separates buried roots from surface object pages. Unchanged contents
  stay cold during burial/recovery; changed subtrees require cached rows and fit
  the 64-row transaction ceiling. Oversized decay/spills fail before mutation.
  Tests cover root visibility, skeleton spills, nested identity, rollback and restore.
- The PostgreSQL transfer adapter updates stable parent/child rows without
  rewriting a moved container's descendants. The owner-local commit gate bounds
  pending work, blocks conflicting footprints, defers publication, preserves
  fences through uncertain outcomes, and requires refresh on replay. Tests cover
  both rolled-back transactions and committed operations whose completion was
  lost during pool failure. Transfer application preserves newer movement and
  condition state and rejects a replacement session.
- Live drop, pickup and container-withdrawal transactions now submit through the
  owner-local gate. At most 64 retained operations fit an 8 MiB charged budget;
  conflicting synchronous writers use the same reservations. The world continues
  movement and ordinary physiology while transfer transactions wait. Completion
  merges inventory into current player state, preserving motion, condition and
  container-view changes. Disconnects retain identity until resolution; deaths
  defer until the transfer resolves before allocating a corpse. Uncertain results
  retry the exact saved request. A replay restarts the world through supervised
  recovery rather than publishing the tentative plan. Tests cover delayed concurrent
  transfers, contested pickup, disconnect/rejoin, death during a pending drop,
  and a committed response lost before delivery. Pickup/container decay preflight,
  other economic transitions and logout writes still have synchronous waits.
- Owner-local checkpoint scheduling staggers five-second writes, bounds batches
  to 128 and retains one pending checkpoint per active entity. Atomic state reads
  reject old lifecycle/economic checkpoints. Migration 6 adds the economic revision
  barrier; player action snapshots preserve condition benefits through recovery.
  Live timer wiring is implemented. Asynchronous economic completion and condition reconciliation across those completions remain.
- PostgreSQL login continuations preserve credentials through concurrent account
  creation. First-join transactions create one stable identity per world/user and
  persist its initial recovery state. Concurrent retries and restoration are tested;
  normal sessions now use these asynchronous authentication continuations.
- Storage reads deduplicate identical in-flight requests, bound waiting contexts and
  cached bytes, and reject stale completions after invalidation or pool failure.
  Object/container pages select payload sizes before loading bodies, enforce byte
  and row ceilings, and reject stale continuation revisions. Migration 7 versions
  object chunks transactionally across both source and destination locations.
  Checkpoint batches and entity locks use ordered batched SQL queries.
- Nearby client terrain uses canonical 32-corner pages capped at 256 resident pages.
  Shared seams remain referenced until their last chunk unloads. Tests traverse
  exact 8,000² and 8,192² worlds and exercise hard admission limits; distant terrain
  still uses whole-world arrays/mesh and therefore remains a large-map blocker.
- Client polling admits 64 KiB per frame, decodes at most 128 messages and one
  terrain snapshot per frame, and retains at most 2 MiB of undecoded input. Sends
  queue at most 64 KiB and return on backpressure. Final complete frames survive
  EOF; reconnect clears partial input. Malformed terrain dimensions are rejected
  before allocation. Protocol 19 widens opaque entity IDs to 64 bits throughout wire decoding,
  client picking/rendering and inventory callbacks; movement sequences remain 32-bit.
  Message 132 batches at most 256 poses without crossing lifecycle events; input
  acknowledgements take priority within the replaceable lane.
- PostgreSQL tests cover migration replay/readiness, bounded admission, duplicate
  and concurrent retries, revision and owner/generation conflicts, checkpoint
  ordering, containment rollback, a terminated transaction backend, pool recovery
  and backup restoration. The suite now also covers live TCP authentication,
  economic rollback, checkpoints, nested corpse recovery and restored live state;
  the gameplay fixtures run against PostgreSQL. Broader qualification remains.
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

## Continuing implementation

**Complete asynchronous economic handling and retry-safe commands next.** Additional streaming, regional
work and local latency tuning must not displace this priority. Storage helper
modules and isolated SQL tests do not satisfy the cutover gate.

The next implementation sequence is:

1. **Implemented:** wire the supervised bounded pool and readiness into application startup.
   Select an explicitly prepared active PostgreSQL world and reject incompatible
   schema/configuration before accepting TCP logins. Startup never imports,
   creates, resets or silently falls back to a different storage backend.
2. **Implemented:** connect asynchronous session authentication, stable player identity, player
   loading and container/entity reconstruction. Preserve account-registration
   races, restart fencing and reconnect behaviour. Obtain all terrain, trees,
   walls, ground items, buried roots and cooldowns from PostgreSQL. An initial
   bounded-batch loader may retain today's world representation during cutover;
   removing that residency remains milestone 4 and must not delay replacing Mnesia.
3. **In progress; live transfer transaction completion implemented:** route every existing durable transition through the transaction completion
   contract: transfers and containers; crafting/knapping/combining; dig/fill/walls;
   trees and wood; forage reservation/rewards; decay, consumption, burial and
   death/respawn. Add retry/revision command envelopes in coordinated protocol,
   client, bots and fixtures. Preserve the exact materialized outcome on uncertain
   commits. Apply condition costs/benefits to current state without reverting
   newer movement or counting elapsed physiology twice.
4. **Implemented; outage qualification pending:** wire staggered five-second pose/condition checkpoints, logout and recovery.
   Storage outages stop success acknowledgements for durable changes and apply
   bounded backpressure. Acknowledged economic results have no intentional
   crash-loss window; ordinary checkpoints retain the documented five-second window.
5. **Automated fixtures ported and Mnesia removed; broader qualification pending:** make the real TCP gameplay/recovery fixtures run against PostgreSQL, including
   outage/retry/restart, interrupted actions, nested item identity, terrain seams,
   consumption, corpses and backup restoration. Verify with the real client too.
   Mnesia runtime/storage code, legacy mutation APIs and release dependencies are
   removed. The callback probe and all regression fixtures use PostgreSQL. There
   is no alternative runtime backend or silent fallback.

**Cutover exit:** the normal server boots a prepared PostgreSQL world, every
existing gameplay operation works and survives the relevant recovery tests, and
no normal gameplay path starts or reads/writes Mnesia. No legacy Mnesia data
migration is being added. Any requested development replacement remains an
explicit administrative action with an archive; existing data is never deleted
by startup or by this implementation.

After cutover, finish bounded world residency and streaming (milestones 4–5),
regional ownership/recovery (6), then qualification and deployment (7). Retained
acceptance workloads cover dispersed players, a 200-player crowd, pristine and
fully edited terrain, dense dropped items/walls/trees, nested inventories,
login bursts, travel and storage/owner failures on both hosting tiers.

The latest 100-player local crowd result (p95 50.3 ms, p99 53.3 ms) is accepted
as adequate for continued development. Further local latency tuning is deferred
in favour of architecture and gameplay completion; these timings do not certify
the final combined workload.
Retained milestones 3–7 and their release gates remain open; neither hosting tier is
qualified.

Latest continuation verification (8 September): 221 Erlang tests, twelve Python
tests (including the new PostgreSQL-backed asynchronous transfer fixture), the
full PostgreSQL integration/backup/recovery runner and the production release
build passed locally. The new fixture also separately passed after adding death
while a transfer is pending.
Protocol 19 requires the updated client; stored worlds are not reset. Results are saved in `docs/benchmarks/2026-09-07/` and `docs/benchmarks/2026-09-08/`;
these development checks do not qualify a hosting tier. Earlier client verification
covered C++ protocol, resident terrain and socket tests with address/undefined-behaviour
sanitizers, plus the client bundle and rendering fixtures. Real graphical-client
recovery against the PostgreSQL runtime remains to be verified.

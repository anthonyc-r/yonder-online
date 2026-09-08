# PostgreSQL storage foundation

PostgreSQL is now the default live gameplay backend. Normal startup requires an
explicitly migrated schema and a prepared, published world. It neither loads nor
modifies old Mnesia data. The Mnesia adapter, startup branches, old schema-upgrade/overlay code and
application dependency have been removed. All gameplay fixtures and both load
harnesses now use isolated PostgreSQL services.

The storage milestone remains open: decay preflight and non-transfer economic
world calls currently wait for the bounded pool, protocol 19 has no client
operation IDs for reconnect retries, and the world still retains complete terrain
and object state. Authentication, live transfer transactions and five-second
checkpoints use asynchronous completion messages. See
[implementation-programme.md](implementation-programme.md) for the retained scope.

`epgsql` 4.8.0 is pinned in the dependency lock. `yonder_db_pool:start_link/1`
accepts connection settings plus `size` (default 4) and `queue_limit` (default 32).
It owns linked connection workers, replaces failed workers after one second and
keeps at most one job on each driver connection. The production supervisor starts this pool before the world. Its workers require
schema readiness; the listener opens only after the world has loaded successfully.

## Admission and completion

Runtime callers use `yonder_db_pool:submit(Request)`. It reserves capacity before
placing a message in the pool mailbox and returns `{ok, PoolPid, Reference}` or
`{error, busy | unavailable | invalid_request}`. Completion arrives as
`{yonder_db, Reference, Result}`. Callers must monitor the returned pool PID and
treat its death as an uncertain outcome, then recover using the original
operation ID. `request/1` is a synchronous convenience for administrative code and tests. The
transitional live economic adapter still uses it outside transfer transaction
submission; replacing the remaining world waits is outstanding.

Requests are named operations with a 128 KiB encoded-size ceiling. Entity reads
use keyset pages capped at 256 rows. Mutations have at most 64 locked entities and
64 changes; checkpoint batches have at most 128 records and the same request byte
ceiling. SQL callbacks and arbitrary SQL queries are not runtime request types.
Workers use a two-second statement timeout, one-second lock timeout and
three-second admitted-job deadline. A killed or disconnected worker can return
`outcome_unknown`; that must never be converted into a definitive gameplay
failure followed by a new operation ID.

Readiness checks the migration version/checksum, writable transaction mode,
`fsync` and `full_page_writes`. Connections enforce `synchronous_commit=on`.
Schema creation requires the explicit `yonder_pg:migrate(Connection)` call;
starting a pool does not create, reset or migrate a world.

## Durable records and transactions

Transfer extraction uses `yonder_transfer` to produce a pure plan from settled
player/item state. The live world submits these plans to PostgreSQL and publishes
only committed outcomes.
`yonder_transfer_pg` projects a plan onto stable player/item entity rows. Player
payloads store inventory order and selected identity; item payloads exclude
container contents, which remain independently revisioned child rows. Moving a
container updates its root and ancestors without walking its descendants.

Live transfer submission now returns to the world mailbox while the pool works.
The owner retains the caller's reply context in `yonder_commits`, with runtime
fencing, a 64-operation ceiling and an 8 MiB retention-charge budget. Synchronous
mutation paths check the same entity/resource reservations before submitting.
Disconnects defer final removal/save and reject replacement login until the
pending transfer resolves; death also waits before allocating its corpse.
Completion updates the cached rows and current inventory before replying, while
preserving newer movement, physiology and container-view state. Uncertain
completions schedule a one-second retry of the exact request. Replayed receipts
trigger supervised world reload, so a stale tentative plan cannot be published.
This recovery interrupts sessions and does not provide reconnect-safe commands.
Pickup/container decay settlement still runs synchronously before transfer
submission; unrelated economic operations and logout can also block the owner.
See [live transfer verification](benchmarks/2026-09-08/async-transfers.md).

`yonder_economy` materializes inventory/skill outcomes, local corner changes,
messages and buried-item recovery before submitting writes. PostgreSQL validates
entity revisions, ownership, containment, terrain revisions and cooldown versions,
then commits all affected records together.
No full corner map is retained in a plan. A failed commit neither publishes the
plan nor marks timed completion successful. A skeleton spill is limited to 60
immediate children, leaving the original buried object intact if exceeded.

`yonder_economy_pg:request/7` takes world/generation, operation ID, canonical hash,
a plan, loaded entity rows, and a view containing dimensions and loaded canonical
chunks. It projects inventory creation, consumption, tool wear, skill changes,
terrain edits and wall placement. Unchanged inventory entities do not need loaded rows; new
identities must have explicit `absent` entries from allocation/cache. An existing
item must match its expected payload and player parent. Container contents may
not change through the generic inventory projection. Loose wood uses leaf ground
records; burial and death dispatch to dedicated lifecycle projections. Unsupported
container mutations still fail explicitly rather than omitting descendant writes.

The adapter groups corners by canonical owner, verifies old snapshot/overlay
values and includes the loaded chunk revision in the transaction. Stale cache
or database revisions cannot consume soil while leaving terrain unchanged.
Receipts identify resulting player/chunk revisions; retries reuse saved results.
Every projected player write now stores the action's condition/pose snapshot.
Migration 6 fences player/animal checkpoints to `entity_revision` as well as
world generation and owner epoch, so an earlier checkpoint cannot undo a committed
condition benefit or cost. The future live asynchronous owner must still apply
condition costs to current runtime state without restoring an older pose. Protocol 19 carries 64-bit identities but still has no durable client
operation IDs, so these adapters alone do not provide reconnect-safe live actions.

Wall placement supplies `wall_ids` in that view, mapping each edge to an already
allocated typed wall ID with explicit `absent` cache state. The transaction
consumes the carried wall item and creates its placed entity with
`spatial_key = wall:h:X:Y` or `wall:v:X:Y`. Entity reads include `spatial_key`;
subsequent mutations must preserve it. One canonical chunk/region owns the wall,
including map-edge walls. Neighbouring references still need the later object
streaming layer.

Migration 3 (`003_spatial_identity.sql`) adds the nullable spatial key, validates
its wall/root shape and enforces uniqueness across live entities in one world.
The owner commit gate fences these keys before submission. Independent owners
are also protected by the database index; an occupied edge aborts the entire
transaction with `edge_occupied`, a definitive failure that releases the fence.
The losing player retains their item. Tombstones release occupancy. Previously
stored unkeyed entities remain intact/readable, but cannot receive edge-occupancy
protection until their edge is known and explicitly recorded. Startup performs
no migration: use the existing explicit `world_admin.py migrate` command, and
readiness rejects schema 2 until the upgrade completes.

The live adapter commits wall occupancy and burial transitions atomically.
Burial fences the source row, changes its location and saves tool wear together;
unchanged descendants remain independent rows. Viewers close only after success.
An already expired corpse is removed through atomic cleanup without tool wear.

`yonder_commits` is an owner-local asynchronous commit gate. It bounds pending
work by operation count and retained bytes, rejects overlapping footprints,
and reserves the actor even for operations with no explicit actor-row write.
Only a matching committed completion releases a plan for application. Replays
require a durable refresh before an acknowledgement; uncertain outcomes retain
their resource fence and retry the original operation ID. New owner instances
ignore completions belonging to the previous instance. It is tested against the
real PostgreSQL pool but is not yet the live world's default action path.
The default is 64 operations within an 8 MiB conservative retention charge:
eight times the encoded request/plan/context size, plus a 64 KiB replay receipt
and 1 KiB bookkeeping per operation. There is no secondary waiting queue.

The initial schema separates worlds/accounts, typed entities, player identity,
checkpoints, operation results, packed terrain snapshots, corner overlays and
lifecycle jobs. Entity kind occupies the upper byte of a positive 64-bit ID;
the lower 56 bits hold a sequence allocation. The temporary live backend’s connection-local player
numbers are separate and have not been switched to these durable IDs.

`mutate` verifies world generation, then locks its operation record and declared
entity footprint in sorted ID order. It verifies revisions and owner epochs,
applies all changes, validates containment and stores the operation result in
the same transaction. The request is `{mutate, World, Actor, OperationUuid,
Generation, CommandHash, ExpectedRows, Changes, Result}`. `CommandHash` is the
SHA-256 supplied by the trusted gameplay layer. The retry-safe command contract
requires hashing the immutable command independently of routing and newly derived
outcomes. The current live adapter instead generates an internal operation UUID
and hashes its materialized plan; reconnect-safe client command identity and
hashing remain unfinished. Storage replay tests exercise reuse of a supplied
operation UUID and hash, not automatic client replay after reconnect.
A first commit returns `{ok, Result, committed}`; a retry returns
`{ok, SavedResult, replayed}`. On replay the owner must refresh durable state and
must not apply its newly computed tentative changes. Reusing an operation ID for
different command content is rejected. Deleted identities
cannot be reused for a new mutation. Container contents are separate entities;
changes increment affected container revisions so old page revisions fail.

Containment checks require the ancestor footprint, reject cycles, stop after 64
ancestors and prevent deleting a nonempty container. These are storage
invariants. Existing gameplay authorization and item semantics are enforced by
the live world before projection. Animal gameplay is outside the current programme.

Checkpoints are a separate table. Writes fence world generation and owner epoch;
older checkpoint sequences cannot replace newer values. The live world now wires
five-second staggered checkpoint scheduling through `yonder_live_checkpoints`.
The crash-loss target still requires outage and load qualification; synchronous
economic waits and storage outages can delay checkpoints.

The schema has chunk-addressable snapshot/overlay tables and indexed lifecycle
jobs. Import and transactional consolidation have storage implementations;
bounded runtime caches, background scheduling and animal lifecycle execution
remain later work.

## Verification

After compiling the server, from the repository root run:

```sh
python3 server/scripts/pg_integration.py --pg-bin /usr/local/opt/postgresql@18/bin --output /tmp/yonder-pg-result.json
```

The runner creates a separate temporary cluster, binds localhost port 15432,
applies migrations explicitly and exercises the real driver and transaction
implementation. It terminates a database backend while an entity transaction is
paused, retries the operation, restarts the pool and checks identities/revisions.
It then uses `pg_dump`/`pg_restore` to restore into a second database and verifies
the records. The cluster is stopped in cleanup; logs, database files and backup
are retained in the printed temporary directory. The runner never uses the
Homebrew default cluster or existing server data.

Local tests use PostgreSQL 18.6. CI also runs these checks using its installed
PostgreSQL runtime. These are functional recovery checks, not capacity tests or
qualification of acknowledged crafting, terrain edits, births or deaths.

The transaction helper follows the driver's documented
[`ensure_committed` contract](https://github.com/epgsql/epgsql#transaction-helpers).
Cluster creation uses PostgreSQL's explicit
[`initdb` command](https://www.postgresql.org/docs/current/app-initdb.html).

## World administration and import contract

World preparation is an explicit administrative operation. It scans a `.ymap`
file with bounded reads, writes terrain in chunks and trees in batches, and
leaves an incomplete import inactive. Publication happens only after complete
validation and a second file checksum check. No startup path invokes it.

Stored terrain has one canonical copy of each corner. Interior chunks own
32 × 32 corners; the final chunk in an axis also owns that map-edge corner.
Neighbouring meshes obtain their east/south boundary samples from that canonical
owner. A partial final chunk stores only its actual extent. Snapshots contain
five bytes per corner: signed little-endian height, material byte, signed
little-endian rock height, matching normalized `.ymap` version 2 units.

An explicit reset must archive the database before replacing an active world.
It retains the old world and all its records, increments its generation fence,
and publishes a separately imported replacement with a new world UUID. Failed
imports and interrupted resets must never delete or silently replace old data.
The live adapter now uses this preparation format; preparation remains an explicit administrative operation.

Terrain storage requests use `{get_chunk, World, X, Y}` and return the canonical
extent, snapshot/revision and bounded corner overlay. A durable mutation may
include `{terrain, X, Y, ExpectedRevision, [{CornerIndex, FiveByteValue}]}` alongside
entity changes. Entity rows lock first in ID order, then chunks in coordinate
order; terrain and inventory outcomes share the operation transaction.
Each chunk change has at most 128 corners and each operation at most 64 changes.

`{consolidate_chunk, World, Generation, X, Y, ExpectedRevision}` replaces a
snapshot under the chunk lock and removes only the incorporated overlay.
Concurrent edits either precede that snapshot or remain in the subsequent
overlay; an outdated consolidation request returns a revision conflict.
`needs_consolidation` is reported at 128 changed corners or when the overlay's
encoded size (2-byte index, 8-byte revision, 5-byte value per entry) exceeds 25%
of the snapshot. Background consolidation scheduling remains outstanding.
Committed live edits already invalidate the affected terrain/seam wire caches;
the storage consolidation API alone does not schedule jobs.

## Tree, forage and lifecycle contracts

Tree changes include the expected typed tree row and its exact imported payload.
Felling updates the tree to a stump and creates loose wood atomically with tool
wear and skills. Logs and stump tombstones use the same revision/retry contract.

Migration 4 adds `yonder_tile_cooldowns`. A mutation can include
`{cooldown, forage, X, Y, ExpectedRevision, UntilMs}`. Revision zero means absent;
positive revisions come from `{get_cooldown, World, forage, X, Y}`. The owner view
supplies `cooldowns => #{XY => absent | #{revision => R, until_ms => U}}`.
Reservations retain existing action-start semantics even if forage is cancelled.
`{expire_cooldowns, World, Generation, NowMs, Limit}` removes at most 128 expired
rows with `SKIP LOCKED`. Every replacement obtains a sequence revision, preventing
an old cached reservation from matching a recreated row. Receipts include expiry,
not the generated revision: invalidate/reload that revision before another mutation.

Migration 5 adds the `buried` root-location flag and a separate partial index.
`entity_page` excludes buried roots; `buried_page` has the same chunk/keyset and
256-row limit. All later writes must preserve the location flag. An unchanged
corpse move requires only the root row. If decay changes its descendants, the
projection requires their authorized cached records and enforces the whole
operation's 64-lock/change ceiling. The database rejects deleting a parent with
remaining live children. No recursive SQL or unbounded descendant job is admitted.

`yonder_death:plan/6` materializes the corpse identity, inventory movement and
respawn state before admission. The PostgreSQL projection moves immediate roots
under the corpse, leaving nested descendants untouched. A durable `life_state`
in the player payload preserves respawn position and condition; the player owner
epoch advances to fence old-life checkpoint writes. Restore must choose only a
checkpoint matching the current generation, entity epoch and economic revision.
The live PostgreSQL path blocks actions after a failed death commit and retries
at one-second intervals; its economic call still waits for storage completion.
`yonder_checkpoints` now supplies owner-local staggered scheduling at five seconds,
with at most 128 due entries per batch, one pending entry per entity, paced retries
and no accumulated history of old poses. Its default registration limit is 8,192
active entities. Owners submit current compact state through the asynchronous pool,
include the cached `entity_revision`, correlate completions and monitor pool death.
The live world uses this scheduler through `yonder_live_checkpoints`; authentication and checkpoint writes use asynchronous pool completions.
`get_entity_state` reads the entity and matching checkpoint under one transaction;
restore falls back to the action snapshot when the checkpoint is obsolete. Each
economic owner must write the player snapshot when changing that player's revision.
The five-second crash-loss window is not yet a live-server guarantee.

`yonder_auth_pg` exposes a bounded login continuation using named account requests.
Concurrent account creation never overwrites credentials; a registration race or
uncertain completion verifies against the saved winner. Authentication still uses
the existing password representation. `create_player_identity` serializes first
joins for an account, binds one typed identity per world/user and persists an initial
recovery snapshot atomically. Retries return the existing identity and create no
orphan replacement. Generation, spawn bounds and chunk/region coordinates are
checked. Normal TCP sessions now use these login continuations, and world joins
load or create the corresponding durable player identity.

## Bounded reads and object pages

`yonder_cache` is an owner-local, byte-charged LRU for committed read results.
Each insertion performs at most 32 evictions; oversized results remain uncached.
Resource tags invalidate all page variants without scanning cached entries, and
unused tag metadata is reclaimed. `yonder_reads` deduplicates identical queries,
limits in-flight jobs (64), waiting contexts (512) and reply size (128 KiB), and
monitors pool lifetime. Invalidated or late completions cannot refill the cache.
Mutation invalidation covers former/new object chunks and containers; replay
without former locations clears the bounded cache. A shared live cache service
and world wiring are still required.

Migration 7 adds transactional object-chunk revisions. `object_page` accepts
world/generation, chunk, surface/buried location, expected revision (or `any` for
the first page), identity cursor, at most 128 rows and a 1–64 KiB byte budget.
`container_slice` applies the same contract to immediate children using the parent
revision. Both inspect bounded candidate IDs and payload sizes before fetching
bodies; an oversized first object returns `object_size_budget`. Nested contents
remain cold. Continuations fail on revision mismatch. Object moves version both
source and destination chunks in the same transaction as the mutation.

Entity locks are acquired in identity order with one query. Checkpoint batches
validate owners/revisions together and write through a single array-based insert;
a conflicting owner rolls back the batch. These reduce database round trips
without changing transaction, ordering or admission limits.

## Administrative commands

Compile with `rebar3 compile` in `server/`. The wrapper uses `PGHOST`, `PGPORT`,
`PGUSER`, `PGDATABASE` and optional `PGPASSWORD` from the environment. Defaults
are localhost:5432, the current user and database `yonder`. It does not start
PostgreSQL or install a system service. Set `--pg-bin` to the directory containing
`pg_dump`, `createdb` and `pg_restore` if they are not on PATH.

From the repository root:

```sh
python3 server/scripts/world_admin.py migrate
python3 server/scripts/world_admin.py ready
python3 server/scripts/world_admin.py prepare development server/priv/maps/default.ymap
python3 server/scripts/world_admin.py list
python3 server/scripts/world_admin.py publish NEW_WORLD_UUID
python3 server/scripts/world_admin.py --pg-bin /usr/local/opt/postgresql@18/bin backup /absolute/path/world.dump
```

`prepare` returns an inactive UUID. `publish` requires a completed import and no
existing active world of that name. To replace an existing world, prepare another
map under the same name, inspect `list`, then explicitly run:

```sh
python3 server/scripts/world_admin.py --pg-bin /usr/local/opt/postgresql@18/bin reset OLD_UUID EXPECTED_GENERATION NEW_UUID /absolute/path/reset.dump
python3 server/scripts/world_admin.py --pg-bin /usr/local/opt/postgresql@18/bin restore /absolute/path/reset.dump restored_database
```

Reset locks the old world's generation fence, exports a consistent database
snapshot, writes and fsyncs a private archive, then atomically deactivates the
old world and activates the imported replacement. All old records remain in
the database. An existing archive path is rejected; archive failure aborts the
reset. If the connection fails during commit, inspect `list` before retrying.
Restore creates a **new** database; it rejects an existing database and imports
the archive in one transaction. It never overwrites the current database.

These commands operate only on PostgreSQL. They do not import legacy Mnesia state. Publication and archived resets select
the world loaded by the next normal PostgreSQL startup.

## Live runtime cutover in progress

The default PostgreSQL runtime now boots an explicitly prepared active world,
loads canonical terrain and objects in bounded queries, authenticates sessions
asynchronously, restores stable players, and executes existing transaction
projections. Five-second checkpoints are submitted asynchronously in byte-bounded
batches. The current world still retains the complete active map, and economic
calls still wait for storage; those limitations are not milestone exit claims.

A runtime epoch is separate from the durable world generation. Boot claims a new
epoch under the world row lock before loading state. Runtime mutations and
checkpoints carry that epoch; their existing shared world lock prevents a new
claim from overtaking a transaction already in progress. Old completions cannot
write into the replacement runtime. Ordinary restart does not change world
generation, so matching entity/epoch/revision checkpoints remain recoverable.
Migration 8 adds the runtime epoch; it is applied explicitly through the admin
migration command, never automatically at server startup.

Container payloads now retain the ordered list of immediate child IDs. Withdrawals
update that list in the same transaction as reparenting the item. Older version-1
payloads without this optional field remain readable in ID order and acquire the
field when changed; neither inventories nor identities are reset. Missing,
duplicate or unexpected children reject recovery instead of silently losing them.

Forage expiry submits one batch of at most 128 exact key/revision/timestamp
matches. A changed version rolls the batch back; failed maintenance requeues the
same live entries. Unrelated expired tiles are never removed on their behalf.

The local TCP harness now starts its own PostgreSQL cluster and reports
`storage_backend: postgres`. Its session and subscription fixtures use that same
backend, including staged joins, output while commands are pending, seam
invalidation, distant object subscribers and 20/10/5 Hz pose delivery. Historical
Mnesia benchmark artifacts remain historical and do not qualify the new backend.

All gameplay integration fixtures now query PostgreSQL and inject actual
revision conflicts. They preserve the earlier failed-publication, mass, container
viewer, nested identity, death retry and recovery assertions. The port exposed a
small-sip bug: nutrition could change while rounded item mass stayed identical.
Condition benefits now require a transaction even in that case. Failed recovery
writes also reject a join before publishing a settled inventory.

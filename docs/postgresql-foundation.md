# PostgreSQL storage foundation

PostgreSQL is now the default live gameplay backend. Normal startup requires an
explicitly migrated schema and a prepared, published world. It neither loads nor
modifies old Mnesia data. The Mnesia adapter, startup branches, old schema-upgrade/overlay code and
application dependency have been removed. All gameplay fixtures and both load
harnesses now use isolated PostgreSQL services.

All live economic transitions, decay preflight, player recovery and logout use
bounded asynchronous completion. Protocol 20 provides durable command identities
and reconnect replay. The world loads detailed terrain, objects and cooldowns on
demand. See [implementation-programme.md](implementation-programme.md) for the
implementation gates and the separate regional/hosting qualification work.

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
operation ID. `request/1` is a synchronous convenience for administrative code and tests. Live gameplay uses completion messages; synchronous convenience calls remain in
explicit startup, administrative and test paths.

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
Protocol 20 preserves the command identity through that recovery. Decay preflight,
crafting, terrain, trees, forage, consumption, burial, death and logout all use
the same asynchronous completion contract. Recovery reconstructs inventories on
a pool worker and publishes a player only after settlement commits. Same-user
rejoins wait for a pending logout, with bounded admission.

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
condition benefit or cost. Live completion applies condition deltas to the current
player without restoring an older pose or double-counting elapsed physiology.
Protocol 20 carries durable client operation IDs and expected economic revisions.

Wall placement supplies `wall_ids` in that view, mapping each edge to an already
allocated typed wall ID with explicit `absent` cache state. The transaction
consumes the carried wall item and creates its placed entity with
`spatial_key = wall:h:X:Y` or `wall:v:X:Y`. Entity reads include `spatial_key`;
subsequent mutations must preserve it. One canonical chunk/region owns the wall,
including map-edge walls. Neighbouring references are installed and removed by the live chunk
activation/eviction and paged streaming layer.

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
the lower 56 bits hold a sequence allocation. Live players use these durable IDs across sessions and runtime restarts.

`mutate` verifies world generation, then locks its operation record and declared
entity footprint in sorted ID order. It verifies revisions and owner epochs,
applies all changes, validates containment and stores the operation result in
the same transaction. The request is `{mutate, World, Actor, OperationUuid,
Generation, CommandHash, ExpectedRows, Changes, Result}`. `CommandHash` is the
SHA-256 supplied by the trusted gameplay layer. The retry-safe command contract
requires hashing the immutable command independently of routing and newly derived
outcomes. The live adapter generates an internal operation UUID and hashes its
materialized plan for transaction retries. Separately, protocol 20 journals the
client command UUID and immutable wire hash. Both storage replay and real-client
automatic reconnect replay have integration coverage.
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
Storage outages can delay checkpoints; five seconds describes healthy-storage
scheduling, not a guarantee during an arbitrarily long outage. Final combined
load and outage qualification remains milestone 7.

The schema has chunk-addressable snapshot/overlay tables and indexed lifecycle
jobs. Import, bounded runtime caches and background transactional consolidation
are integrated. Animal lifecycle execution is outside this programme.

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
of the snapshot. Live writes coalesce a durable maintenance job per changed
chunk. The supervised worker consolidates eligible jobs after 30 seconds.
Committed edits invalidate affected terrain/seam wire caches.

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
at one-second intervals through asynchronous completion; the world owner
continues processing other work while storage is pending.
`yonder_checkpoints` now supplies owner-local staggered scheduling at five seconds,
with at most 128 due entries per batch, one pending entry per entity, paced retries
and no accumulated history of old poses. Its default registration limit is 8,192
active entities. Owners submit current compact state through the asynchronous pool,
include the cached `entity_revision`, correlate completions and monitor pool death.
The live world uses this scheduler through `yonder_live_checkpoints`; authentication and checkpoint writes use asynchronous pool completions.
`get_entity_state` reads the entity and matching checkpoint under one transaction;
restore falls back to the action snapshot when the checkpoint is obsolete. Each
economic owner must write the player snapshot when changing that player's revision.
Economic results publish only after commit. Pose/condition checkpoint loss
follows the healthy-storage interval and can extend during a storage outage.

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
without former locations clears the bounded cache. The supervised `yonder_read_cache` service supplies shared live caching and
world integration.

Migration 7 adds transactional object-chunk revisions. `object_page` accepts
world/generation, chunk, surface/buried location, expected revision (or `any` for
the first page), identity cursor, at most 128 rows and a 1–64 KiB byte budget.
`container_slice` applies the same contract to immediate children using the parent
revision. Both inspect bounded candidate IDs and payload sizes before fetching
bodies; an oversized first object returns `object_size_budget`. Nested contents are read through bounded worker reconstruction during chunk
activation. Continuations fail on revision mismatch. Object moves version both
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

## Live runtime

The default PostgreSQL runtime now boots an explicitly prepared active world,
loads canonical terrain and objects in bounded queries, authenticates sessions
asynchronously, restores stable players, and executes existing transaction
projections. Five-second checkpoints are submitted asynchronously in byte-bounded
batches. Only the bounded active terrain/object working set is retained. Economic
calls yield to the owner mailbox while their transactions run.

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

## Command journal and runtime residency

Migration 9 adds a world/actor/command UUID journal with request hashes and
pending/completed/failed/interrupted states. Claiming checks the expected player
revision. Economic completion finishes the command in the same transaction;
timed reservations retain it until their continuation completes. Duplicate
terminal commands return their saved status. A pending command from an earlier
runtime is interrupted. Cancellation, logout and death preserve these semantics.
The client protocol and queue contract is in [messages.md](../protocol/messages.md).

`yonder_read_cache` is supervised after the pool and before the world. It combines
read deduplication, resource invalidation and a 64 MiB retention-charge cache.
Admission occurs before its mailbox: at most 512 read producers and 64 pending
invalidations. Committed mutations invalidate affected entity/container/object
and terrain resources; cooldown expiry invalidates its object bundle too. Cache
failure restarts the dependent world so it cannot keep an unfenced stale copy.

Detailed terrain is immutable packed canonical pages. The default owner limit is
4,096 pages (`terrain_resident_pages`, minimum 128), with at most eight pending
reads included in admission. Current players, spawn and incomplete joins pin
required pages. Eviction examines at most 32 pages per pass. Nearby wire corners
have a separate 16 MiB cache. The coarse overview is read in bounded batches
without transferring intervening full-resolution terrain. The runtime admits at
most 1,048,576 coarse samples; the accepted 8,000² and 8,192² worlds fit this bound.

Objects and cooldowns activate with nearby chunks. Two worker reads may be
pending; each activation is limited to 4,096 entity rows, 4 MiB of serialized
result and 64 levels of containment. Root pages themselves use 128-row / 64 KiB
SQL budgets and revision checks. Root mutation density checks prevent growth
past bounded activation limits. The owner charges a default 256 MiB object
working-set budget (`object_resident_bytes`), accounts committed growth, and
applies backpressure before admitting more reads or growth. Eviction removes two
inactive object chunks per pass and preserves subscribed chunks and pending
commits. A separate 1,024-row pruning slice releases offline players, abandoned
identities, tombstones and cold descendants. Player recovery has its own
1,024-row / 1 MiB inventory read ceiling. These are retention/admission charges,
not claims about process RSS or target-host capacity.

Migration 10 adds a durable, coalesced terrain maintenance queue. Mutations queue
one entry per changed chunk. A supervised worker submits one asynchronous
consolidation at a time, at most four per second, after a 30-second settling
period. It takes the terrain lock before touching its queue entry, folds overlays
into the packed snapshot and removes only covered edits/work. Crashes and cache
eviction preserve queued work. Consolidation leaves the logical terrain revision
unchanged. Both new migrations require the explicit administrative migration
command; startup still never upgrades, imports or resets a world.

## Regional storage authority

Migration 11 adds `yonder_region_owners`, a sparse directory of 256 × 256 tile
regions (8 × 8 chunks). Coordinates match durable entity `region_x/region_y`.
Each row records the world generation, runtime epoch, a 32-byte owner incarnation
token and a monotonically increasing region epoch. Startup does not create a
whole-map directory. Rows appear only when authority is explicitly claimed or a
live logical write first touches a region. A token belongs to one incarnation;
generate it with `yonder_regions:new_owner/0` and never reuse it after replacement.

The live adapter wraps economic mutations, checkpoints, command journal writes,
new-player creation and exact cooldown expiry in a `region_owner` request inside
the existing `runtime` fence. Reads retain their shared cache keys. Administrative
and fixture operations without this wrapper retain their explicit unfenced path;
these internal query APIs are not client protocol messages. Terrain consolidation
uses the existing chunk revision locks because it changes no logical state.

Within each transaction, locking proceeds from the world generation/runtime
row to sorted entity rows, sorted regional authority rows, and then the existing
terrain/cooldown/object locks. Mutation footprints include source locations from
locked database rows, destination locations, expected parents, terrain chunks and
cooldowns. A destination cannot conceal the source's owner. Checkpoints cover both
the stored entity region and the region containing the checkpoint pose. Destination
entity region/chunk fields must agree. A transaction touching several regions
uses the initiating region token and shared locks on neighbouring authorities.
Actor rows must also match the initiating player simulation token. The older
unscoped token API retains its strict all-regions-owned contract for explicit
fixtures. Concurrent boundary actions still require all expected entity,
containment and terrain revisions to match or the complete operation rolls back.

Ordinary writes hold regional `FOR SHARE` locks through commit, allowing unrelated
writes in the same region. Existing multi-region footprints are checked with
bounded SQL batches. Cold claims acquire locks in the same coordinate order as
replacement. An absent region may be claimed automatically; a region from an
older runtime may be replaced lazily. A live owner never automatically steals
another token's region in its current runtime. Loss of ownership produces
`stale_region_owner`. Only the affected regional worker stops; its supervisor
replaces its incarnation without advancing the world runtime. Sessions bound to
that worker close and may rejoin, while other region PIDs continue running.

Two bounded pool requests support the regional router:

- `{runtime, Runtime, {claim_regions, World, Generation, NewOwner, Expected}}`
  accepts 1–64 unique `{RegionX, RegionY, ExpectedEpoch}` entries. Epoch zero
  claims an absent row. Existing rows must match the expected epoch; the current
  runtime can also reclaim an obsolete runtime's row. Replacement increments
  the region epoch and returns the resulting grants. The batch is atomic; retrying the same token and expectations returns
  the same grants, while a delayed retry after another replacement is rejected.
- `{region_page, World, Generation, AfterX, AfterY, Limit}` reads at most 128
  directory rows in coordinate order. Start at `{-1,-1}` and continue after the
  last returned region. Rows include runtime and generation, so a coordinator
  must distinguish obsolete entries from current authority.

Replacement takes regional `FOR UPDATE` locks and waits for in-flight writes.
After it succeeds, the previous token cannot make another logical write in those
regions. Regional startup uses this barrier before invalidating cached pages in
its region/halo. A directory claim alone does not move live sessions; use the
normal simulation handoff/recovery path.

Migration 12 adds `simulation_owner` to player entities and command records.
`recover_player` locks the player, restores only a matching life checkpoint,
checks the destination region, and updates the player token, life epoch,
revision and saved pose together. Repeating recovery in the same incarnation is
idempotent. Contained items retain their stable IDs and parent chains. All scoped
mutations/checkpoints lock and verify player tokens; an old owner cannot apply
a delayed checkpoint or inventory change after handoff. Pending commands from a
previous incarnation replay as interrupted, while completed command outcomes
remain replayable. Regional restart and whole-runtime restart are separate fences.

Live handoff freezes the session queue, drains/cancels work, commits a saved
player state, and detaches the source before destination recovery. Source failure
before the commit recovers the preceding durable state; after commit, recovery
uses the saved destination pose. The source and destination never simulate the
player concurrently. Lost command outcomes retain the existing journal/replay
contract. No new wire messages or client protocol version are required.

Run `python3 -m unittest discover -s server/scripts -p 'test_region_integration.py'`
after compiling. Its disposable PostgreSQL fixture covers competing claims,
idempotent and stale replacement, batch rollback, source/destination fencing,
terrain/inventory rollback at a region boundary, checkpoint/expiry fences,
in-flight writes during replacement, unrelated writes continuing, a killed
database writer, runtime recovery, and live TCP rejection/rejoin without losing
inventory. It is included by the existing correctness workflow's discovery rule.


`test_regional_simulation.py` adds real TCP boundary crossing with nested
inventory, independent movement during neighbour suspension, canonical seam and
shared overview refresh, contested pickup, stale source checkpoint rejection,
destination failure, and source failure while its handoff commit is blocked.
It also checks shared residency limits and stable identities on reconnect.

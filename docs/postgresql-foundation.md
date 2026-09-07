# PostgreSQL storage foundation

This is a tested foundation for milestone 3. It is **not the live gameplay
backend yet**. `yonder_store` still performs Mnesia operations, and no existing
world is migrated or reset by these additions.

`epgsql` 4.8.0 is pinned in the dependency lock. `yonder_db_pool:start_link/1`
accepts connection settings plus `size` (default 4) and `queue_limit` (default 32).
It owns linked connection workers, replaces failed workers after one second and
keeps at most one job on each driver connection. The production supervisor will
adopt this pool during the gameplay cutover; it is currently started explicitly
by integration tests.

## Admission and completion

Runtime callers use `yonder_db_pool:submit(Request)`. It reserves capacity before
placing a message in the pool mailbox and returns `{ok, PoolPid, Reference}` or
`{error, busy | unavailable | invalid_request}`. Completion arrives as
`{yonder_db, Reference, Result}`. Callers must monitor the returned pool PID and
treat its death as an uncertain outcome, then recover using the original
operation ID. `request/1` is a synchronous convenience for administrative code
and tests; simulation owners must use completion messages.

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
player/item state. The live world still uses a temporary atomic Mnesia adapter
for these plans; switching the whole server to PostgreSQL remains pending.
`yonder_transfer_pg` projects a plan onto stable player/item entity rows. Player
payloads store inventory order and selected identity; item payloads exclude
container contents, which remain independently revisioned child rows. Moving a
container updates its root and ancestors without walking its descendants.

`yonder_economy` materializes inventory/skill outcomes, local corner changes,
messages and buried-item recovery before submitting writes. The live Mnesia
adapter checks inventory, selection, skills, existing corner overlays and buried
records, then commits all affected records together. An absent Mnesia corner
means immutable imported base terrain; PostgreSQL always uses a chunk revision.
No full corner map is retained in a plan. A failed commit neither publishes the
plan nor marks timed completion successful. A skeleton spill is limited to 60
immediate children, leaving the original buried object intact if exceeded.

`yonder_economy_pg:request/7` takes world/generation, operation ID, canonical hash,
a plan, loaded entity rows, and a view containing dimensions and loaded canonical
chunks. It projects inventory creation, consumption, tool wear, skill changes,
and terrain edits. Unchanged inventory entities do not need loaded rows; new
identities must have explicit `absent` entries from allocation/cache. An existing
item must match its expected payload and player parent. Container contents may
not change through this projection. Ground/buried lifecycle effects return
`lifecycle_projection_required` rather than silently omitting durability.

The adapter groups corners by canonical owner, verifies old snapshot/overlay
values and includes the loaded chunk revision in the transaction. Stale cache
or database revisions cannot consume soil while leaving terrain unchanged.
Receipts identify resulting player/chunk revisions; retries reuse saved results.
Immediate condition costs are currently committed/applied only by the synchronous
live adapter. The future asynchronous path must apply costs to current condition
state and coordinate its separate checkpoint, without restoring an older pose or
condition snapshot. Protocol 18 remains unchanged and has no durable client
operation IDs, so these adapters alone do not provide reconnect-safe live actions.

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
the lower 56 bits hold a sequence allocation. Current v18 connection-local player
numbers are separate and have not been switched to these durable IDs.

`mutate` verifies world generation, then locks its operation record and declared
entity footprint in sorted ID order. It verifies revisions and owner epochs,
applies all changes, validates containment and stores the operation result in
the same transaction. The request is `{mutate, World, Actor, OperationUuid,
Generation, CommandHash, ExpectedRows, Changes, Result}`. `CommandHash` is the
SHA-256 of the immutable, canonical gameplay command, computed by the trusted
gameplay layer. It excludes routing generation, owner epochs and newly derived
outcomes, so recovery can retry the same command after a simulation restart.
A first commit returns `{ok, Result, committed}`; a retry returns
`{ok, SavedResult, replayed}`. On replay the owner must refresh durable state and
must not apply its newly computed tentative changes. Reusing an operation ID for
different command content is rejected. Deleted identities
cannot be reused for a new mutation. Container contents are separate entities;
changes increment affected container revisions so old page revisions fail.

Containment checks require the ancestor footprint, reject cycles, stop after 64
ancestors and prevent deleting a nonempty container. These are storage
invariants. Gameplay authorization, item semantics, combat and animal lifecycle
rules still belong to the pending gameplay integration.

Checkpoints are a separate table. Writes fence world generation and owner epoch;
older checkpoint sequences cannot replace newer values. No five-second timer is
wired to live players yet, so the planned five-second gameplay crash-loss window
is not established by this work.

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
This preparation work does not switch the live Mnesia server to PostgreSQL.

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
of the snapshot. Background job scheduling and live cache invalidation are still
required at the gameplay cutover; the storage API alone does not schedule work.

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

These commands operate only on PostgreSQL. They neither import legacy Mnesia
state nor alter the current Mnesia server's startup or live world.

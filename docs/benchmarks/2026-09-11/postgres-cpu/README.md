# PostgreSQL CPU and the 500-player target

The original PostgreSQL spike has a confirmed query defect. The required hosting
target is now at least 500 concurrent players on 2 vCPUs / 4 GiB including
PostgreSQL. This investigation does not certify production capacity.

## Overview queries

Both tree queries in `yonder_pg:run/2` for `chunk_overview` omitted the surface-root
predicates required by the existing partial chunk indexes. A single chunk read
therefore scanned the complete 958 MiB entity table (approximately 3.5 million
rows), using two parallel query workers as well as PostgreSQL 18's I/O workers.
Both queries now specify `container_id IS NULL AND NOT buried` and use a chunk
index. No schema migration, global PostgreSQL setting or durability change is
required.

Read-only `EXPLAIN ANALYZE` measurements on the development database, chunk 64,64:

- Count/byte-budget query: 143.018 ms before, 0.447 ms after.
- Payload query: 139.882 ms before, 0.431 ms after.
- Both payload plans return 955 trees. The fixed queries operate on local chunk
  pages; the original plans visit the entire entity table.

These are individual samples with different cache states, not a whole-game
speedup. Full plans and buffers are retained in `overview-plans.json`.

## Simulation changes

Visibility and chunk sets explicitly use Erlang's version-2 representation. The
VPS uses OTP 27, whose default was version 1; the development Mac uses OTP 29,
whose default is already version 2. See the official
[sets documentation](https://www.erlang.org/docs/28/apps/stdlib/sets.html).

Internal-only player updates no longer resample terrain and publish unchanged
public poses. Initial admission explicitly publishes visibility and subscriptions;
terrain edits and residency refreshes still update stationary elevations.
Acknowledgement and observer bookkeeping updates also skip repeated checkpoint
registration and subscription work; scheduled saves still read current player
state. Socket sends allow a bounded one-second WAN stall, retaining the existing
2 MiB outbox and 256 KiB transport backlog limits.

Height interpolation reads four elevations from one packed page when possible,
with canonical per-corner lookup at page seams. The simulation frequency and
gameplay rules are unchanged.

Live animal simulation commits now invalidate collision replicas without
resending complete chunks or recomputing tree overviews. Ordered removal/spawn
events carry the visible change, including removal from the previous chunk when
an animal crosses a boundary. Background lifecycle changes retain full refreshes;
terrain invalidations cannot be overwritten by animal invalidations. Full
refreshes also skip players who do not subscribe to the affected chunks.

## Verification

- All 377 EUnit tests pass locally (OTP 29) and on the VPS (OTP 27).
- All 18 isolated integration suites pass, covering sessions, subscriptions,
  regional handoffs, residency, mining, combat, commands and overview queries.
- The standalone animal persistence suite passes, including competing writes,
  transfers, lifecycle recovery, feeding and bounded background spawning.
- PostgreSQL transaction, import, backup and recovery suite passes.
- A repeated integration run hit a fixture `load_world` revision conflict in
  the expansion assertion while lifecycle updates were active. Its isolated
  rerun passed; both logs are retained. The fixture snapshot currently nests
  request-owned transactions, so this intermittent read race remains a test
  limitation.
- The dense slow-reader diagnostic disconnected all 10 stalled readers, with
  no unexpected disconnects. Its overall gate failed on 48 unacknowledged inputs
  at shutdown; it demonstrates the bounded send behavior, not a clean load pass.
- The new overview regression exercises the actual production request with
  65,536 entities, asserts no entity sequential scan, verifies tombstone omission
  and checks both row and byte budgets. The original query fails this test.
- Height tests cover every tile of 32×32, 33×33 and 65×34 worlds, including
  negative elevations, edits, page seams, world edges and missing pages.

## Target-host diagnostics

The target VPS has two Haswell-class vCPUs and approximately 4 GiB RAM. All runs
use a separate generator machine and an isolated PostgreSQL cluster and game
instance. The deployed service remains running. The fixture is a flat 512×512
map; these are movement/streaming tests, not production-map mixed gameplay or
soaks. Wire latency includes the external network.

The initial SSH-tunnel run completed 360 client logins out of 500 and recorded
216 checkpoint rows rejected as busy. Slower ramps eliminated checkpoint failures
but still missed login and latency gates. The tunnel itself consumed substantial
VPS CPU, so tunnel runs cannot isolate the game's two-core cost. Intermediate
diagnostics are retained in `diagnostic-runs.json`; the profiled run and the
intermediate height run are not final-build qualification evidence.

The region profile is diagnostic only: tracing perturbed scheduling. The saved
tests and query plans establish correctness and removal of the full-table scans;
they do not establish 500-player capacity. Reproduction options are documented
in `docs/server-benchmarks.md`.

## Retained-build result: capacity target still unmet

`vps-500-retained.json` is the retained runtime build's direct-TCP test on the
actual two-vCPU VPS, with PostgreSQL and existing services included:

- All 500 players joined and completed initial streaming.
- All 500 remained connected together for 74.907 seconds.
- Offered rate during that interval: 9,995.7 movement inputs/second.
- Movement correctness, checkpoint and clean-shutdown gates passed; there were
  no unexpected disconnects or failed checkpoint rows.
- Authoritative movement RTT: p50 85.3 ms, p95 246.1 ms, p99 306.1 ms.
- Whole-host CPU averaged 99.18% during the full-population window. Available
  memory stayed above approximately 1,359 MiB; CPU is the immediate constraint.

The latency gate fails. These results **do not demonstrate smooth 500-player
capacity**, even on the flat spread-out fixture, and provide no mixed-gameplay
or production-map certification. The committed-query CPU defect and unnecessary
animal refreshes are fixed; further simulation/replication CPU reduction is
needed before the stated hosting target can be accepted.

A subsequent sliced-motion experiment reduced probe queue delay but worsened
movement RTT and left inputs unacknowledged at shutdown. It was removed. Network
sampling during that experiment varied from about 10 to 98 ms and lost one of
30 ICMP probes; wire RTT includes that path, but this does not explain away the
measured host CPU saturation.

Every retained `server/src/*.erl` SHA256 matches the startup remote hashes in
`vps-500-retained.json`. Its `tracked_diff` was captured locally at run end and
contains the later discarded experiment; use the startup hashes and
`retained-source.diff` for source provenance. The harness now captures its local
diff before starting a run. Raw metrics are gzip-compressed; manifest, resource
samples, tests and diagnostic summaries are included alongside this report.

The production service and database were not changed or restarted. All disposable
benchmark listeners and databases were stopped after their runs.

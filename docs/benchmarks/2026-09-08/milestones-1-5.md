# Milestones 1–5 closure — 8 September 2026

> Historical renderer results: the commands and coverage below predate Vulkan.
> See the [benchmark archive notes](../README.md) for current test instructions.

Milestones 1–5 in the [implementation programme](../../implementation-programme.md)
are implemented and closed. This record covers the local working-tree implementation
of protocol 20 and PostgreSQL schema 10. It is development regression evidence;
`qualification: false` is intentional. Regional ownership and hosting qualification
remain milestones 6 and 7.

The test host was an Intel i9-10910 macOS machine with 64 GiB RAM, Erlang/OTP 29,
PostgreSQL 18.6 and two BEAM schedulers in the TCP fixtures. Database fixtures
created isolated disposable clusters. No existing user world was reset, migrated
or deployed. Results identify the base commit and dirty working tree; the
[source manifest](milestones-1-5/source-manifest.json) fingerprints changed source
and test files. Temporary paths inside raw results identify original local logs,
not files required to read this saved report.

## Regression and recovery

- [Erlang](milestones-1-5/eunit.log): all **223 tests passed**.
- [Python live/integration suite](milestones-1-5/python.log): all **15 tests passed**
  in 45.149 seconds, including asynchronous economic handling, command replay,
  sessions, subscriptions, death and bounded residency.
- [PostgreSQL transactions and recovery](milestones-1-5/postgresql.json): passed
  in 15.249 seconds. Includes interrupted/uncertain operations, rollback,
  containment, terrain consolidation, runtime fencing and backup restoration.
- [Production release](milestones-1-5/release.log): successfully assembled.
- [Client build](milestones-1-5/client-build.log): main client, renderer benchmark
  and graphical recovery targets built successfully.
- [C++ sanitizers](milestones-1-5/client-sanitizers.log): protocol, socket/replay,
  resident corners, quadtree, distant pages and chunk stream checks passed with
  address and undefined-behaviour sanitizers.
- [Graphical recovery](milestones-1-5/graphical-recovery.log): passed. The actual
  ClientApp committed a drop without consuming the response, reconnected through
  login, replayed the command and rendered the recovered world. Assertions checked
  one remaining inventory item, an empty pending-command queue and loaded terrain.
  The database fixture independently checked that the drop happened once.

The [captured client](milestones-1-5/graphical-recovery.png) shows the recovered
world and inventory. The fixture isolates its settings in a temporary directory.
The standard Python command test exercises the same recovery with the production
NetClient on headless hosts.

## Residency and rendering

[Full-world results](milestones-1-5/large-worlds.json) cover actual packed maps
imported into PostgreSQL and booted by the runtime:

- **8,000²:** import 33.479 s, startup 5.866 s, 251,001 coarse points.
- **8,192²:** import 35.346 s, startup 7.219 s, 263,169 coarse points.
- Both: maximum framed overview message **4,122 bytes**, **100 resident terrain
  pages** under a configured 128-page limit, 512,000 packed resident terrain bytes,
  and **9,597,568 bytes of world-process heap after GC**. That heap figure is one
  process, not total BEAM/PostgreSQL memory or a hosting headroom measurement.

The regular residency fixture traverses an 8,192-wide world through 64 player
positions with a 128-page terrain limit and 90 MiB object charge limit. It verifies
cold startup, cache eviction, bounded row pruning, background consolidation and
revision restart. The dense chunk contains **1,024 trees, 64 ground items and
64 walls**; pages contain at most 64 records and remain below the fixture's
4,096-byte object-page gate. A separate expired ground item is removed through
asynchronous streaming settlement and its durable tombstone is checked.

[Actual distant-renderer checks](milestones-1-5/distant-renderer.log) passed for
all fine/coarse edges, duplicate LOD-edge heights, unload/reload and both full-world
sizes. Each full-size world produced **20,385 far-land vertices**, below the
400,000-vertex fixture gate. Tree cards remain bounded at 4,096.
[Tree-streaming renderer checks](milestones-1-5/tree-streaming-renderer.log) passed
local invalidation, seam placement, replacement, unload, occupancy and reset.
The first streaming frame reached 102.38 ms on this run; these checks establish
geometry and residency correctness, not a guaranteed frame-time target.

## Real TCP scenarios

Every protocol-20 scenario passed its correctness checks:

- [Movement](milestones-1-5/tcp-movement.json): 10 players, 10 seconds.
- [Input flood](milestones-1-5/tcp-flood.json): 10 players, 10 seconds.
- [Movement invariants](milestones-1-5/tcp-invariants.json): stale sequence,
  expiry and normal/flood displacement checks.
- [Restart](milestones-1-5/tcp-restart.json): world/session fencing and rejoin.
- [Actions](milestones-1-5/tcp-actions.json), [travel](milestones-1-5/tcp-travel.json)
  and [login burst](milestones-1-5/tcp-login-burst.json): 10-player fixtures.
- [Crowded nonreaders](milestones-1-5/tcp-slow-readers-100.json): 100 players,
  60 seconds, **20 slow-reader disconnects**, 92,268 authoritative acknowledgements,
  p95/p99 RTT **51.1/54.0 ms**, no reported correctness errors.

A preliminary 10-player, 10-second sparse nonreader run did not fill the socket
buffers and failed the harness's demonstration guard. The longer crowded run
above exercised actual disconnection. The action load scenario permits ordinary
gameplay rejections; action semantics are asserted separately by the live
integration fixtures.

These results do not meet or certify the strict final p95 <50 ms hosting gate.
The accepted local crowd baseline remains adequate for development; target-host
combined workload, headroom and one/eight-hour soaks belong to milestone 7.

## Reproduction

From the repository root, compile first with `rebar3 compile` in `server/`.
Run `rebar3 eunit` and `rebar3 as prod release` there. Then:

```sh
python3 -m unittest discover -s server/scripts -p 'test_*.py'
python3 server/scripts/pg_integration.py --output /tmp/yonder-pg.json
python3 server/scripts/large_world_integration.py --output /tmp/yonder-large-worlds.json
python3 server/scripts/tcp_load.py --local-fixture --players 100 --seconds 60 --layout dense --scenario slow-readers --output /tmp/yonder-nonreaders.json
cmake -S client -B client/build -DYONDER_BUILD_PERF_TESTS=ON
cmake --build client/build --target yonder_client yonder_render_benchmark yonder_graphical_recovery -j 2
client/build/bin/yonder_render_benchmark client/build/bin --distant
client/build/bin/yonder_render_benchmark client/build/bin --streaming
YONDER_GRAPHICAL_RECOVERY_BIN="$PWD/client/build/bin/yonder_graphical_recovery" python3 -m unittest discover -s server/scripts -p test_command_integration.py
```

See [benchmark instructions](../../server-benchmarks.md) for scenario flags and
[PostgreSQL administration](../../postgresql-foundation.md#administrative-commands)
for explicit schema migration. The CI workflows remain manually dispatched;
this record reports local executions, not a remote CI run.

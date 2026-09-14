# Server TCP benchmarks

The current minimum hosting target is **500 players on 2 vCPUs / 4 GiB,
including PostgreSQL**. The [11 September CPU investigation](benchmarks/2026-09-11/postgres-cpu/README.md)
records the overview-query fix and target-host measurements. Historical fixture
results below do not qualify this target.

The Python generator runs outside the server VM and speaks protocol 20 over real
TCP. Run the callback diagnostic through
`python3 server/scripts/scalability_check.py load spread 2 2`; this wrapper starts
isolated PostgreSQL for the underlying escript. Historical callback results are
not TCP capacity measurements.

## Reproduce a correctness run

From the repository root, compile the server with `rebar3 compile` in `server/`,
then run:

```sh
python3 server/scripts/tcp_load.py --local-fixture --players 10 --seconds 10 --output /tmp/yonder-tcp.json
python3 server/scripts/tcp_load.py --local-fixture --players 2 --scenario invariants --output /tmp/yonder-invariants.json
python3 server/scripts/tcp_load.py --local-fixture --players 2 --scenario restart --seconds 2 --output /tmp/yonder-restart.json
```

The fixture requires an empty temporary directory and creates a flat 512²-tile
map there. It never reads or resets `server/data`. It binds localhost port 14000;
use `--port` to select another port. The generator requests shutdown after the
run and retains the temporary world, JSONL telemetry and server log for inspection.
The local fixture now starts an isolated PostgreSQL cluster. Set `PG_TEST_BINDIR`
if its binaries are not found through `pg_config`. Historical results identifying
Mnesia predate this cutover and do not qualify PostgreSQL capacity.

`--layout spread` seeds players across the map; `--layout dense` puts them in one
AOI. `--scenario` selects movement, terrain travel, actions, login bursts,
nonreading clients, input flooding, displacement invariants or restart fencing.
The seed controls movement directions. The invariants compare one-second motion
at 20 inputs/s with 1,000 inputs/s, check the 250 ms expiry, and replay a stale
sequence. Restart testing is only available for a local fixture.

Normal runs report correctness separately from `latency_target_met`. Add
`--require-latency-target` to make p95 ≥50 ms or p99 ≥100 ms fail the run. Hardware
latency is deliberately not a required shared-CI check. The explicit benchmark
workflow requires a self-hosted runner labelled `yonder-benchmark`.

For a separately running test server, supply `--host HOST --port PORT` instead of
`--local-fixture`. Accounts are `load_1` through `load_N`, with a test password.
That mode does not pre-seed or position players, collect server hardware metadata,
or control the server. Normal first-login account/player creation still occurs
on the target server. Supply the corresponding map/configuration/build metadata
and server telemetry alongside the generator result when analysing a remote run.
The `build_revision` in a result identifies this checked-out harness/build source;
it cannot attest to the source of a separately deployed server.

## Local capacity prerequisite

Use multiple generator processes before interpreting a high-population result:

```sh
python3 server/scripts/capacity_check.py --players 1000 --workers 10 --seconds 120 --minimum-full-seconds 60 --output-directory /tmp/yonder-capacity-1000
```

The output directory must be empty. This runner starts one disposable world and
PostgreSQL cluster, partitions unique test accounts across TCP generator processes,
merges latency histogram buckets, and retains each worker result plus server logs
and telemetry. It stops the fixture and database afterward. The fixture still
uses two Erlang schedulers; generator processes do not add server schedulers.

For a Linux test host with this project already copied and compiled, keep the
generators on a separate machine:

```sh
python3 server/scripts/capacity_check.py --players 500 --workers 5 --seconds 180 --minimum-full-seconds 60 --join-interval .15 --server-host debian@server --server-root /absolute/project/root --direct-host server --port 14016 --output-directory /tmp/yonder-vps-capacity-500
```

`--direct-host` opens the **disposable fixture** listener on all IPv4 interfaces
for the run; it does not use the deployed game's database or port. The SSH
connection controls startup/shutdown and retrieves artifacts. Omitting
`--direct-host` uses a loopback listener and SSH tunnel, whose CPU and latency
overhead must be included when interpreting results. The remote helper records
whole-host CPU, steal time, available memory and swap once per second. Both modes
retain their temporary databases for inspection after stopping them.

`--join-interval` separates login-burst limits from steady-state limits; allow
enough duration after the population ramp to satisfy the full-population gate.
`--profile` captures a five-second region profile after the ramp and perturbs the
workload; never use that run as capacity qualification. The original latency,
correctness and offered-rate gates are unchanged.

`diagnostic_passed` requires movement correctness, every player joined and
completed initial streaming, a sampled
full-population interval of at least 60 seconds, at least 98% of the intended
20 inputs/second/player during that interval, the existing latency targets,
zero failed checkpoint rows and clean process exits. It remains
`qualification: false`: production-map mixed gameplay, independent generator
hardware, combined resource headroom, and one/eight-hour soaks are separate gates.
Fail this prerequisite before spending time on a long soak.

For custom generators, `tcp_load.py --host` supports `--player-offset` for disjoint
account ranges and `--histograms` for bounded raw histogram buckets. Join delays
use the global account index, preserving the normal 50 ms population ramp across
concurrently started workers. Do not average worker percentiles. Histogram
percentiles at 60,000 ms are capped and do not measure the true tail above a minute.

Checkpoint telemetry now distinguishes revision conflicts, stale ownership,
admission busy, unavailable storage, unknown outcomes and other errors using a
fixed set of labels. The existing failed-row total is preserved; categorization
does not silently waive persistence failures from the capacity gate.

## What is measured

- Offered and acknowledged movement, skipped/replaced sequences, unresolved
  inputs, unexpected acknowledgements, disconnections, joins and traffic bytes.
- Acknowledgement RTT and authenticated world-queue-probe RTT. Fixed 0.1 ms
  histogram buckets keep sample memory bounded; they do not retain every latency.
- Server-side input-to-authority and movement-processing histograms, motion-tick
  work, world queue probes, process queues/heaps/reductions/GC, scheduler wall
  time, total VM allocation and Linux RSS. macOS RSS is reported as unavailable.
- Socket pending-byte and outbox reservation high-water samples. Session process
  sampling is limited to the first 100 Ranch connections per sample, so its
  maximum is a sampled maximum, not a census.
- Map checksum, runtime, generator hardware, workload and source revision. Local
  fixture runs also record that hardware as the server host and flag the shared
  generator/server setup.

Correctness fails on unresolved movement inputs, unexpected disconnects/acks,
five-second input/probe backlog, errors, excessive observed queues, or a world
queue that remains materially above its initial sample. A nonreader scenario
also fails if it has not actually demonstrated a slow-reader disconnect: a short
run that fits in OS buffers is inconclusive. Queue/memory trends are diagnostics;
they do not replace a one-hour qualification or eight-hour soak.

## Current results and remaining gates

The latest [regional capacity fixes](benchmarks/2026-09-08/regional-capacity-fix/README.md)
resolve the 1,000-player admission, disconnect and checkpoint failures on the local
fixture. All non-latency capacity gates pass. Approximately 80 ms p95 is accepted
for current development; the stricter automated latency gate remains unchanged.


The [post-deployment rerun](benchmarks/2026-09-07/post-deploy/README.md) adds current
PostgreSQL results on the 2-vCPU VPS: 100 dense fixture players report p95/p99
60.7/70.2 ms; 250 spread report 72.6/88.0 ms. A quick 500-spread follow-up
reached 213.3/266.3 ms with a sampled world queue peak of 178. These pass movement correctness checks
but miss the strict p95 latency target. Local 100-dense results remain close to
the earlier development baseline. These are short, flat/treeless fixture runs,
not production-map capacity ratings. The action scenario records game rejections
that its correctness flag does not treat as failure; see the report before
interpreting its pass flag.

The saved results under `docs/benchmarks/2026-09-07/` contain multiple development
checkpoints on the local i9-10910, with the generator on the same machine. Read
each result's backend and workload metadata: earlier runs used Mnesia, while the
`postgresql-live-*` results use PostgreSQL. None certifies a supported hosting tier.

The first 100-player crowd run exposed an outbox deletion race and, after its
correction, reported p95 91.7 ms / p99 106.2 ms. Later movement/replication work
produced p95 50.3 ms / p99 53.3 ms, accepted as adequate for continued development.
These historical crowd measurements do not qualify the current PostgreSQL backend.
The PostgreSQL 10-player, 10-second smoke run passed with p95 47.9 ms / p99 50.5 ms
and no reported errors. See [runtime-cutover verification](benchmarks/2026-09-07/postgresql-live-verification.md).

The 20/10/5 Hz replication cadence is implemented. Regional owners and final datasets/soaks remain unfinished. Large-map residency
and rendering have passing implementation gates recorded below. Final qualification
must include PostgreSQL CPU/memory/network costs; the current VM telemetry alone
does not establish combined resource headroom. Animal workloads are outside scope.

The manually dispatched correctness workflow runs Erlang tests, C++ wire fixtures, Python framing tests, isolated TCP
movement/restart checks, and PostgreSQL transaction/import/recovery fixtures.
Database checks include bounded admission, interrupted transactions, forced
concurrent creation, atomic terrain/item storage writes, consolidation and
archived reset restoration. The runtime and all gameplay fixtures now use
PostgreSQL; Mnesia has been removed. Async economic continuations, reconnect-safe action IDs and bounded large-map
loading are implemented. Regions and combined workload qualification remain.
The former animal milestones are outside the retained programme. The status tracker is
[implementation-programme.md](implementation-programme.md).

Staged TCP joins now measure player readiness separately from terrain arrival:
`joins` ends after the initial condition message, `first_chunk` records arrival of
the first nearby chunk, and `initial_stream` records the login-only distant
lattice after nearby streaming. Moving during loading can replace the requested
chunks; `initial_stream` is the end of that current queue, not a fixed original
snapshot. Slow readers deliberately do not complete these streaming measurements.
Older join measurements included eager terrain and are not directly comparable.
The latest local crowd latency is adequate for development; further local tuning
is deferred while architecture and gameplay work continues.

## Full world and residency gates

`python3 server/scripts/large_world_integration.py --output /tmp/large-worlds.json`
imports actual 8,000² and 8,192² packed maps into disposable PostgreSQL clusters,
boots each runtime, streams every overview page and checks world heap/frame/page
bounds. It is opt-in because it writes hundreds of megabytes and performs full
imports. `--extent 8192` selects one size.

The regular Python suite includes dense mixed streaming (1,024 trees, 64 items and 64 walls), revision restart,
travel across an 8,192-wide world with a 128-page terrain cache, cold object
startup/eviction, background consolidation, and a real C++ NetClient reconnect
with a committed command whose acknowledgement was lost. These are development
correctness checks; target-machine workload and soak qualification remain separate.

Current [milestones 1–5 closure evidence](benchmarks/2026-09-08/milestones-1-5.md)
includes the full-world results, protocol-20 TCP scenarios and graphical recovery.
To repeat graphical recovery on a host with the client rendering dependencies:

```sh
cmake -S client -B client/build -DYONDER_BUILD_PERF_TESTS=ON
cmake --build client/build --target yonder_graphical_recovery -j 2
YONDER_GRAPHICAL_RECOVERY_BIN="$PWD/client/build/bin/yonder_graphical_recovery" python3 -m unittest discover -s server/scripts -p test_command_integration.py
```

The fixture uses the production ClientApp login, network, frame, renderer and HUD
paths, with settings confined to its temporary directory. It commits a drop while
the client is not polling, reconnects, verifies one remaining inventory item and
an empty replay queue, renders the recovered world and captures a screenshot.
It runs locally outside headless CI; the same command test uses the real NetClient
without graphics in ordinary CI.

## 14 September: terrain locomotion

Local regression checks used the same i9-10910 host, two Erlang schedulers,
isolated PostgreSQL, seed 1, spread layout, and 5 ms staggered joins. These
checks compare implementation cost; they do not qualify the production hosting
target above.

At 200 players moving on flat terrain for 10 seconds, the prior build averaged
44.75 microseconds per movement update, versus 47.77 with locomotion. Owner
acknowledgement p95 was 49.2 versus 49.3 ms. Both runs passed correctness and
had a maximum sampled world queue of 1. Profiling removed a redundant second
walking step caused by scheduler ticks slightly exceeding 50 ms, eliminated
unnecessary state updates, and introduced the constant-height-cell fast path.

A 500-player, 28-second baseline on flat terrain passed correctness with p95
58.3 ms / p99 78.6 ms. A separate worst-case workload with all 500 players on
steep terrain, training Climbing and exhausting stamina into falls, passed
correctness with p95 71.5 ms / p99 88.3 ms and no recorded errors. The latter
averaged 100.16 microseconds per movement update, with maximum sampled world
queue 58. These are different gameplay workloads; the steep result is a stress
check, not the ordinary-walking regression comparison. Both 500-player runs
missed the optional p95 < 50 ms target, so this is not a zero-overhead or latency
qualification claim.

The new simulation indexes active climbers/fallers, skips idle grounded players,
keeps ordinary walking to one bounded step, and bounds fall collision sampling
to 10 ms / 0.25 m with a 60 m/s velocity ceiling. Skill rewards use asynchronous
storage once per ten seconds of actual climbing; stationary climbers neither
earn rewards nor generate repeated identical owner poses.

Reproduce the current steep workload after compiling the server:

```sh
YONDER_LOAD_TERRAIN=steep python3 server/scripts/tcp_load.py --local-fixture --players 500 --seconds 28 --join-interval 0.005 --layout spread --port 14387 --output /tmp/yonder-steep-500.json
```

Omit `YONDER_LOAD_TERRAIN` for the ordinary flat-terrain workload. Add
`--require-latency-target` when a failure to meet the optional latency target
should fail the command.

# Regional capacity fixes — 8 September 2026

The final 1,000-player run passed every correctness, admission, streaming, persistence and workload gate. Acknowledgement RTT was **79.3 ms p95 / 90.6 ms p99**. The existing strict p95 <50 ms gate remains unchanged and fails; the user accepted approximately 80 ms at 1,000 players for this development stage. This is not production capacity qualification.

## Final verification

- 1000 of 1,000 players joined; 1000 initial streams completed.
- Full population sustained for 69.712 seconds at 19919.1 inputs/s (99.60% of the intended 20,000/s).
- Unexpected disconnects: 0. Unexpected acknowledgements: 0. Harness errors: 0.
- Failed checkpoint rows: 0. Saved rows: 23990. Checkpoints deferred before submission while a mutation/departure held the actor: 15. Actual failed submissions/completions still increment the original failure counters.
- Database admission high-water sample: 11 jobs; admission rejections: 0. The fixture retains four workers plus 64 queue slots, and two Erlang schedulers.
- Initial stream p95/p99: 10599.1/13992.9 ms; maximum 15149.2 ms.
- Peak sampled world queue: 128; peak VM allocation: 286.2 MiB, excluding PostgreSQL and generators.
- All generator and fixture processes exited cleanly. The aggregate runner returns exit 1 because its original strict latency target still fails.
- Compilation, all 230 EUnit tests, all 21 Python tests (including C++ command replay), PostgreSQL transaction/import/recovery checks, and TCP movement invariants passed. Regression tests include saturated storage admission followed by login/router recovery, checkpoint/mutation ordering, configuration snapshot cleanup, and stale logout retries after reconnect.

## Confirmed causes and changes

The regional workers and roughly 1,000 sessions competed with the database pool and PostgreSQL driver on two Erlang schedulers. PostgreSQL itself used little CPU, while the driver incurred scheduler delays between SQL operations. The pool, its bounded workers and their epgsql connection processes now use high scheduling priority. The pool still admits only its configured fixed number of jobs, one per worker, with existing statement/lock/request timeouts. Neither worker count nor queue capacity was raised. Production defaults remain four workers plus 32 queue slots; this fixture has always overridden the queue to 64.

Checkpoint batches previously bypassed local mutation ordering. Outstanding checkpoints now reserve their actor IDs; mutations and departures wait for those writes, and checkpoints defer while mutations or departures are pending. Deferred gameplay calls retain their durable command context. Logout retry messages carry the original session PID so an old timer cannot log out a replacement connection. Regional checkpoints collect due work every 250 ms to avoid many tiny per-region transactions; the five-second save cadence and row/byte batch limits remain.

Authentication, router lookup and regional rejoin work retry temporary admission failures within the existing login/handoff deadlines. Queued mutations that were refused before execution retain their operation identity for retry. Shared cold-page reads are limited to eight concurrent database jobs across all regions.

Profiling also identified repeated configuration lookups and redundant player publication in movement. Each motion batch now reads one condition-configuration snapshot, skips redundant state/index updates, avoids eagerly constructing unused default condition state, and avoids rebuilding empty wound lists. Terrain readiness checks reuse the loaded context. The original 20 Hz movement clock and input expiry remain intact. The later experimental movement-timing/height changes were removed when the user accepted the measured latency.

Fixed-cardinality database timing/admission counters and explicit handoff failure counters make the failure modes visible. The TCP harness now catches asyncio.TimeoutError on Python 3.9 and retains a failed result instead of abandoning the worker JSON. No acceptance gate was relaxed.

## Evidence and limits

The original failed run is in `../post-regional-capacity-1000/`: 943 joined, 40 unexpected disconnects and 524 failed checkpoint rows. Earlier diagnostic iterations are retained beside this directory. `../regional-fix-1000-iteration4/` first passed all non-latency capacity gates at 80.7/92.6 ms p95/p99. The opt-in CPU profile in `../regional-cpu-profile/` identifies repeated work; profiling perturbed the load and that run is not comparable capacity evidence. Two earlier runs also exposed the harness timeout-reporting bug and therefore lack complete aggregate results.

This final directory retains commands, source hashes, the tracked source diff, worker histograms, PostgreSQL/server logs and telemetry. The source revision is the dirty working tree based on `d946fea`; the hashes identify the actual files tested. The generators, server and isolated PostgreSQL share the local i9-10910 host, using loopback and a flat 512×512 treeless fixture. Percentiles include ramp-up and ramp-down. No deployment, production-world data change, production-map mixed workload or long soak was performed.

Reproduce from the repository root after compiling in `server/`:

```sh
python3 server/scripts/capacity_check.py --players 1000 --workers 10 --seconds 120 --minimum-full-seconds 60 --output-directory /tmp/yonder-regional-capacity-next
```

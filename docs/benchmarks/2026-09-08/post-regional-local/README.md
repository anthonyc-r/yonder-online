# Post-regional server benchmarks — 8 September 2026

Revision: `d946fea030de8507a3e86fb5c4f74f34216c5683` (Server split ownership). Server compilation passed. No server source was changed.

## Result

Small workloads improved, but the 1,000-player capacity diagnostic failed correctness, admission, persistence and latency. Do not interpret its lower latency as a matched-load speedup.

## Matched local movement runs

Same configured populations, layouts and durations as `../local-server/`: 10 players for 10 seconds, other populations for 30 seconds per client. Values below are acknowledgement RTT p95/p99 in milliseconds; each is a single run.

- spread10: **48.6/50.6 → 48.1/50.4 ms**. Correctness passed; latency target passed. Failed checkpoint rows: 0.
- spread100: **52.1/55.4 → 49.7/52.2 ms**. Correctness passed; latency target passed. Failed checkpoint rows: 0.
- dense100: **51.4/54.7 → 49.4/51.7 ms**. Correctness passed; latency target passed. Failed checkpoint rows: 0.
- spread250: **57.6/63.6 → 51.3/54.7 ms**. Correctness passed; latency target failed (p95 must be below 50 ms). Failed checkpoint rows: 0.

Two-player movement invariants and whole-runtime restart/rejoin both passed. All six local runs exited zero. The movement harness reports latency separately, so the 250-player latency failure does not change its exit code.

## 1,000-player multiprocess diagnostic

The unchanged capacity runner used ten generators, 120 seconds per client and a required 60-second full-population window. See [raw result](../post-regional-capacity-1000/result.json) and its neighbouring manifest, worker histograms and logs.

- 943 accounts joined; peak sampled concurrent sessions was 903. There was no full-1,000-player interval, so the full-population offered-rate measurement is unavailable (the runner represents it as zero).
- 40 unexpected disconnects; 81 harness error records, comprising 32 broken pipes and 49 login/recovery storage-unavailable rejections. These counters measure different events and should not be summed as distinct failed players.
- 524 failed checkpoint rows: 421 admission-busy and 103 revision-conflict; 21,763 saved rows. This does not by itself establish data loss or eventual recovery.
- Acknowledgement RTT: p50 46.7 ms, p95 85.1 ms, p99 98.9 ms, maximum 176.0 ms. The strict p95 target failed.
- 943 initial streams completed; p95 3,034.2 ms, p99 10,629.8 ms, maximum 12,459.3 ms. Completion was not achieved for all 1,000 intended clients.
- Peak sampled aggregate world queue 128; regional queue maximum 71; four regional owners. Peak VM allocation 272.0 MiB, excluding PostgreSQL and generators.
- Fixture exited zero; all ten generators exited one on correctness failures. The combined clean-shutdown gate consequently failed; this is not evidence that the VM crashed.

The prior multiprocess baseline sustained 1,000 clients at 19,996 inputs/s, with p95/p99 113.1/130.3 ms, five checkpoint failures and 991 completed streams. The new run has lower observed latency and shorter stream times, but serves a reduced population and fails correctness. A valid capacity improvement requires resolving these failures and repeating the full-load gate.

## Conditions and evidence

Local Intel i9-10910, shared generator/server/PostgreSQL host, loopback TCP, two Erlang schedulers, protocol 20, isolated PostgreSQL, flat 512×512 treeless map. Runs were sequential to avoid competing benchmark workloads. Percentiles include population ramp-up and ramp-down. These are development diagnostics, not production-map mixed-workload or soak qualification.

`manifest.json` contains commands, timestamps, exits and summaries. Each local JSON has telemetry and server/PostgreSQL logs copied alongside it. `run.py` reproduces the local suite and refuses to overwrite results. The capacity directory includes source hashes and its own manifest.

Next investigation: storage admission and checkpoint revision conflicts under regional concurrency, plus disconnect causes. These benchmark results identify symptoms; no root-cause fix was attempted.

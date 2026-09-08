# Local server benchmark — 8 September 2026

The isolated server accepted 1,000 spread-out players and passed the movement harness correctness checks, but missed the latency targets. Authoritative acknowledgement RTT was 99.6 ms median, 169.8 ms p95, 189.1 ms p99, and 243.8 ms maximum. This is not a clean production capacity qualification.

## Conditions

Local iMac, Intel i9-10910 3.6 GHz, 64 GiB RAM, OTP 29; isolated PostgreSQL, protocol 20. The fixture uses **two Erlang schedulers**, a flat 512×512 treeless map, and loopback TCP. Generator, game and database share the host. Source revision and source hashes are recorded in provenance.json and source-sha256.json. Server compilation succeeded before testing; no server source was changed.

All seven runs completed with exit zero: movement at 10 spread, 100 spread, 100 dense, 250 spread and 1,000 spread; two-player movement invariants and restart recovery. The initial six runs are in manifest.json; the 1,000-player command and timing are in 1000-manifest.json. summary.json contains comparison metrics. Raw JSON, server telemetry and server/PostgreSQL logs are retained beside this report.

## Movement results

- 10 spread, 10 s/client: p95/p99 **48.6/50.6 ms**; peak sampled world queue 0; peak VM allocation 63.0 MiB.
- 100 spread, 30 s/client: **52.1/55.4 ms**; queue 4; VM 80.3 MiB.
- 100 dense, 30 s/client: **51.4/54.7 ms**; queue 3; VM 84.2 MiB.
- 250 spread, 30 s/client: **57.6/63.6 ms**; queue 12; VM 103.6 MiB.
- 1,000 spread, 120 s/client: **169.8/189.1 ms**; queue 227; VM 232.0 MiB.

Only the 10-player movement run meets both strict latency targets (p95 <50 ms and p99 <100 ms). Each case is a single run, with different durations; percentiles cover ramp-up and ramp-down as well as full population.

## The 1,000-player run

Started 10:36:30 UTC, 177.7 seconds wall time including fixture setup/cleanup; workload elapsed 171.6 seconds. Nominal join spacing is 50 ms. Telemetry contains 70 samples with all 1,000 sessions active, spanning **69.277 seconds**. The final sample has zero sessions and an empty world queue.

The generator offered 1,772,675 movement inputs; 1,576,244 were acknowledged and 196,431 (11.08%) were coalesced or replaced by newer movement. The counts reconcile exactly. No errors, unexpected disconnects or unresolved inputs were reported by the movement harness.

**The intended 20 Hz offered load was not sustained.** At 1,000 concurrent sessions, the difference in server movement-offered counters across the 69.277-second full-population window is approximately **11,472 inputs/s**, versus the intended 20,000/s. Across all clients' configured 120 seconds, offered traffic averages approximately 14.77 inputs/s/client, including final stop inputs. The shared-host generator, backpressure and server scheduling have not been isolated, so this run does not establish capacity at 1,000 players sending 20 Hz.

World-probe RTT was 117.7 ms p95 / 131.8 ms p99. Login readiness p95 was 1,004.7 ms; first nearby chunk p95 was 8,636.6 ms. Initial streaming maximum was 115,366.8 ms. Its reported p95/p99 of 60,000 ms hit the histogram's bucket ceiling and must be interpreted as **at least 60 seconds**, not precise percentiles. Moving while loading can replace the initial requested chunk queue.

Telemetry recorded **four failed checkpoint rows** and 24,134 saved checkpoint rows. The failure counter first rose during ramp-down, at telemetry +151.566 seconds with 376 sessions. The metric counts non-ok checkpoint completions; the log does not establish the failure reason or whether those particular rows subsequently succeeded. The movement correctness flag does not capture this persistence concern. Do not infer confirmed data loss or a clean persistence pass.

VM allocation excludes PostgreSQL, the generator and other host processes. macOS RSS is unavailable. Queue and memory peaks are periodic samples, not continuous maxima. The test does not model a production map, successful crafting/economic load, a 1,000-player crowd, WAN latency or a long soak.

## Reproduce

From the repository root, compile with `rebar3 compile` in `server/`, then run:

```sh
python3 server/scripts/tcp_load.py --local-fixture --players 1000 --seconds 120 --layout spread --output /tmp/yonder-spread1000.json
```

The saved run_1000.py wrapper additionally copies telemetry and logs into this directory. It overwrites its named report files on rerun. All fixtures use disposable worlds/databases and shut down through the harness cleanup path.

Next investigation: diagnose the checkpoint failures, isolate the generator on another host or across processes, and repeat with verified offered input rate. The current result establishes connectivity and short-run movement correctness under the achieved workload, not supported 1,000-player capacity.

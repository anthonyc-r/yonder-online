# Verified-load 1,000-player capacity diagnostic

**Result: failed. The current local two-scheduler server is not qualified for 1,000 players.**

Ten independent Python generators joined 1,000 unique accounts and sustained
19,996.3 movement inputs/s during a contiguous full-population interval of
70.436 seconds. That is 99.98% of the intended 20,000/s. The preceding
single-process generator achieved only about 11,472/s at full population.
This rerun removes that workload shortfall from the interpretation.

Authoritative acknowledgement RTT: **56.8 ms median, 113.1 ms p95, 130.3 ms p99,
215.4 ms maximum**. Both strict tail targets (p95 <50 ms, p99 <100 ms) fail.
All 1,000 accounts joined, movement correctness passed with no reported errors,
and the fixture/generator processes exited cleanly. Peak sampled world queue
was 392 messages. VM allocation peaked at 249.1 MiB, excluding PostgreSQL and
the generators; macOS RSS is unavailable.

## Additional failures and diagnostics

- Five checkpoint rows failed with **revision_conflict**. They first appear at
  telemetry +138.802 s with 619 sessions, during population ramp-down. This
  identifies the error category, not confirmed data loss or proof of recovery.
  Logout advances durable state and can race an already submitted checkpoint;
  validating the final saved state and retry/fencing behavior remains necessary
  before treating the failures as benign. There were 24,084 saved checkpoint rows.
- Only **991 of 1,000** clients completed initial streaming before their runs
  ended. First nearby chunk p95 was 6.59 s. The maximum observed initial-stream
  time was 120.42 s; p95/p99 hit the histogram's 60-second ceiling and are lower
  bounds, not exact tail times.
- The server received 2,401,000 inputs overall, acknowledged 1,428,947 and
  coalesced/replaced 972,053 (40.49%). Counts reconcile; these superseded movement
  commands are not classified as packet loss.
- Across the full-population sample endpoints, motion-tick work averaged
  **91.53 ms**, calculated from the differences in motion_tick.sum_us and
  motion_tick.count. That exceeds the intended 50 ms simulation interval. It
  implicates world-loop work/scheduling as a substantive constraint; it is not
  a pure CPU profile and does not isolate scheduler wait from computation.

## Acceptance and evidence

The result.json gates fail latency and checkpoint errors. After examining the
991 completed streams, the runner was tightened to explicitly require all
initial streams to complete too. That additional gate is not retroactively
inserted into the original result.json; the retained worker histograms establish
its failure without another run. No source gameplay or server scheduling
optimization was applied between the previous benchmark and this one.

The runner merges histogram buckets across workers, never worker percentiles.
It requires a minimum full-population interval, at least 98% of intended input
rate, correctness, latency, checkpoint health, stream completion and clean exits.
Even a passing diagnostic keeps qualification:false: no production map, mixed
economic workload, independent generator hardware, combined resource headroom
measurement or long soak was tested.

Hardware: local Intel i9-10910 iMac, 64 GiB RAM, OTP 29, isolated PostgreSQL,
loopback TCP, flat 512×512 treeless map. The fixture has two Erlang schedulers;
ten generator processes do not increase server scheduler count. Each client
runs for 120 seconds, with 50 ms global join spacing. Latency percentiles cover
the complete population ramp/run/ramp-down, not only the full-population interval.

manifest.json records commands, timestamps and clean exits; result.json includes
source revision and tracked server changes. worker-*.json retain raw histograms;
metrics.jsonl and server/PostgreSQL logs are retained. A prior two-worker smoke
test passed, six Python unit tests passed, and all 223 Erlang tests passed.

## Reproduce

From the repository root, after compiling in server/ with rebar3 compile:

```sh
python3 server/scripts/capacity_check.py --players 1000 --workers 10 --seconds 120 --minimum-full-seconds 60 --output-directory /tmp/yonder-capacity-1000-next
```

Use an empty output directory. Failed acceptance intentionally returns exit 1;
this run's exit 1 is an established gate failure, not a crashed test runner.

## What must change before claiming capacity

Profile and reduce the full-population world-loop cost (regional ownership is
the existing programme's next architectural milestone); resolve and verify
checkpoint/logout revision races; and bound initial streaming completion under
load. Repeat this prerequisite before moving to production-map mixed gameplay
and sustained resource/soak qualification. Do not label this result a supported
1,000-player tier or infer that all configurations of this hardware fail.

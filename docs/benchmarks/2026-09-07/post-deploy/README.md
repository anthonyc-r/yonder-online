# PostgreSQL benchmark rerun after deployment

Measured 7 September 2026, approximately 19:36–19:40 UTC, source
`22975690122a1de4d103ea19ceae161e80fe11b6`. The 87 server/harness/schema source
hashes in `source-sha256.json` match the deployed build (see `provenance.json`).
The remote harness has no Git checkout, so its raw `build_revision` is null;
the hash comparison supplies the source provenance without rewriting raw results.

## Quick 500-player follow-up

A later 30-second-per-client spread run joined all **500 players** and passed
harness correctness checks with no reported errors or unexpected disconnects.
Latency rose to **213.3 ms p95 / 266.3 ms p99**, with a 371.3 ms maximum, versus
72.6/88.0 ms at 250. The sampled world queue peaked at **178** (250-player run: 5).
The fixture VM peaked at **215.6 MiB**, excluding PostgreSQL and the generator.

Of 300,151 offered inputs, 202,242 were acknowledged and 97,909 were coalesced or
replaced by newer movement. That is about 32.6% superseded, not packet loss.
This is a marked responsiveness degradation despite the harness pass flag.
Both p95 and p99 latency targets were missed.

The gradual 50 ms login spacing takes about 25 seconds for 500 clients, so this
quick test has only roughly five seconds with the full population active. Total
workload elapsed time was 56.0 seconds. It is a pressure signal, not a 500-player
soak or production capacity rating. The live service still answered ping after
testing. Raw files are named `vps-spread500.*`.

Reproduce with:

```bash
python3 server/scripts/tcp_load.py --local-fixture --players 500 --seconds 30 --layout spread --output /tmp/yonder-spread500.json
```

## Findings from the earlier suite

The current 2-vCPU VPS passed the movement harness checks through 250 spread-out
fixture players, but larger runs miss the strict p95 <50 ms latency target.

- 10 spread, 10 seconds per client: p95 **49.3 ms**, p99 **51.2 ms**.
- 100 spread, 30 seconds per client: p95 **55.5 ms**, p99 **60.4 ms**.
- 100 dense, 30 seconds per client: p95 **60.7 ms**, p99 **70.2 ms**.
- 250 spread, 30 seconds per client: p95 **72.6 ms**, p99 **88.0 ms**.

These are authoritative movement acknowledgement RTTs over loopback. The four
movement runs report no errors, unexpected disconnects, unresolved inputs or
unexpected acknowledgements. All intended players joined. Inputs coalesced or
replaced by newer movement are counted separately, not classified as packet loss.
At 250 players there were 143,012 acknowledgements and 7,238 coalesced/replaced
inputs from 150,250 offered inputs. Maximum individual RTT was 145.6 ms.

The local Mac comparison shows little change in these short single runs:

- PostgreSQL 10 spread, 10 seconds: previous p95/p99 47.9/50.5 ms;
  now **49.3/51.3 ms**.
- 100 dense, 15 seconds: previous Mnesia p95/p99 50.3/53.3 ms;
  current PostgreSQL **50.5/53.9 ms**. This compares different storage backends,
  with the same hardware and workload; it is not an isolated storage microbenchmark.

The VPS movement-invariant and restart-fencing checks pass. The production
service remained active and answered `ping` after the suite and diagnostic repeat.
All fixture listeners and isolated PostgreSQL instances were stopped afterward.

## Action-workload caveat

The 10-player, 15-second action scenario passes the harness movement checks at
p95/p99 49.3/51.4 ms, but records **20 action errors from 30 offered forage
requests**. The harness does not make `action_errors` fail its correctness flag
and does not measure successful economic-action throughput or completion latency.
A diagnostic repeat captured every error reply: all 20 said
`Nothing to forage here`. The diagnostic wrapped `tcp_load.read_frame` to count
message-114 strings while running the unchanged action scenario. See
`vps-actions-diagnostic.console.txt` and its raw JSON/telemetry.
Do not interpret this scenario's green flag as a clean economic benchmark.

## Resource observations

At 100 dense players, sampled world/session queues peaked at 13/2 and the fixture
VM peaked at 180.0 MiB allocated memory. At 250 spread, those figures were 5/1 and
155.7 MiB. These VM figures exclude PostgreSQL, the Python generator and the live
production game; they are not total hosting memory requirements. One-second
queue samples are sampled maxima, not a continuous census.

Mean motion-tick work rose from 7.09 ms at 100 spread to 17.90 ms at 250 spread.
Mean instrumented database-call time was 2.33 ms and 2.87 ms, respectively; this
is neither a database tail-latency measure nor evidence that every economic path
is asynchronous. Dense-100 world-probe p95 was 32.8 ms; spread-250 was 34.9 ms.

Host-wide `vmstat` CPU averaged 62.9% during dense-100 and 61.6% during spread-250,
with peaks of 82% and 83%. These one-second samples include fixture setup, the
benchmark generator, PostgreSQL and unrelated VPS services. They cannot isolate
the game's CPU cost. See `host.vmstat.txt`; its first since-boot row is excluded
from the derived summary. `summary.json` contains the selected metrics.

## Scope and limitations

- VPS: 2 vCPUs, approximately 3.7 GiB RAM, Debian 13, OTP 27, PostgreSQL 17.11.
  Local comparator: i9-10910 Mac, 64 GiB RAM, OTP 29, PostgreSQL 18.6.
- Fixture game uses two Erlang schedulers, a flat 512×512 map **without trees**,
  and a fresh isolated PostgreSQL cluster for each run. The production map has
  51,565 trees and is not represented by this fixture's residency measurements.
- Clients offer movement at 20 Hz, with seed 1 and 50 ms join spacing. Each
  client runs for its specified duration, so total elapsed time includes the
  join ramp and shutdown; full-population overlap is shorter than that duration.
- VPS generator, fixture game and fixture database share the host with the live
  game and other services. The fixture uses localhost port 14000 and a separate
  database port; it never targets the production listener or database.
- This is a short development diagnostic. It does not establish a supported
  production player count, WAN latency, memory-growth limits or mixed-gameplay
  capacity. No long soak or combined production dataset qualification was run.

The next useful qualification is the production map with successful mixed
activities, a generator on another host and a sustained soak. These measurements
support continued development; they do not close the architecture/capacity gates.

## Reproduction and raw evidence

Compile in `server/` with `rebar3 compile`. From the repository root, for example:

```bash
python3 server/scripts/tcp_load.py --local-fixture --players 100 --seconds 30 --layout dense --output /tmp/yonder-dense100.json
python3 server/scripts/tcp_load.py --local-fixture --players 250 --seconds 30 --layout spread --output /tmp/yonder-spread250.json
```

`run_suite.py SERVER_SOURCE_DIRECTORY OUTPUT_DIRECTORY local|vps` records the
local 10-player baseline or the seven-case VPS suite, including logs/telemetry.
The additional local crowd comparator used `--players 100 --seconds 15 --layout
dense`. `manifest.json` records the VPS commands, timestamps and exit codes;
`local-manifest.json` records the local baseline command. Raw JSON, `.metrics.jsonl`,
server logs and PostgreSQL logs are retained here. Original temporary cluster
paths in the JSON identify retained database files on the host, not live services.

Historical comparison files are `../postgresql-live-tcp-10.json` and
`../prepared-publication-crowd100-v19.json`. The benchmark protocol and acceptance
rules are described in [server benchmarks](../../../server-benchmarks.md).

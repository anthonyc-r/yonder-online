# Combat expansion diagnostic — 10 September 2026

These short local diagnostics passed their correctness checks. They do **not**
qualify either hosting tier. The generator, Erlang server and PostgreSQL shared an
Intel i9-10910 Mac with 64 GB RAM; combat fixtures used two Erlang schedulers. This
does not constrain PostgreSQL or other processes to two dedicated cores or 4 GB.
See [report.json](report.json) for source fingerprints, workload arguments, counts,
latencies and server counters.

- **50 players and 50 bears, dense, 10 seconds:** movement RTT p95 49.7 ms / p99
  52.3 ms. At p99, player deadline lateness was within the 50 ms histogram bucket,
  animal deadline lateness within 100 ms, and impact-to-confirmed-outcome within
  150 ms. There were 111 confirmed player hits and 122 incoming hits. Three players
  died; the offered combat population therefore was not sustained throughout.
  Client workers reported no unexpected disconnects; server counters included
  three socket-send disconnects in samples that also cover intentional client
  shutdown. These counters do not establish the qualification zero-error gate.
- **8 players, 25% fighting, distributed, 30 seconds:** movement RTT p95 48.9 ms /
  p99 51.1 ms, with durable crafting, gathering and inventory activity alongside
  combat. Timed work was drained before disconnecting. Death and equipment loss
  remained enabled.
- **Existing stricter movement benchmark, 10 players, 10 seconds:** passed with
  p95 48.3 ms / p99 50.7 ms. Its p95 <50 ms / p99 <100 ms gate was unchanged.

Commands, run sequentially from `server/` after `rebar3 compile`:

```sh
python3 scripts/combat_capacity.py --players 50 --workers 5 --seconds 10 --layout dense --output-directory /tmp/yonder-combat-hotspot-cadence
python3 scripts/combat_capacity.py --players 8 --workers 2 --seconds 30 --layout spread --combat-share 0.25 --output-directory /tmp/yonder-combat-mixed-cadence
python3 scripts/tcp_load.py --local-fixture --players 10 --seconds 10 --require-latency-target --output /tmp/yonder-combat-movement-cadence.json
```

An earlier hotspot run put animal deadline p99 in the 150 ms bucket. Including
slice work in the scheduler cadence improved it to the 100 ms bucket in the
recorded run. This is a diagnostic observation, not proof of sustained headroom.

Outstanding qualification work includes representative terrain and structures,
the full 500/2,000-player workload matrix, a separate generator, PostgreSQL-inclusive
CPU/RAM/swap measurements, resupply after death, and the required one-hour and
eight-hour runs on each target tier. See [combat qualification](../../../combat.md).

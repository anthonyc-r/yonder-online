# Milestone 6 verification — 8 September 2026

The implementation is complete: independent regional workers, direct session
routing, fenced player handoff, boundary replicas, shared world data and memory
admission, and isolated regional recovery. Protocol 20 is unchanged; schema 12
must be migrated explicitly before deploying. These checks used disposable
PostgreSQL databases and did not modify an existing user world.

## Correctness evidence

- `rebar3 compile` and all **226 EUnit tests** passed.
- Python discovery passed **20 tests**, including the real C++ client replay/
  reconnect test and the 8,192-tile residency fixture.
- The PostgreSQL transaction/import/backup/restore suite passed.
- The regional TCP fixture passed same-session boundary handoff, stable nested
  inventory, timed-action cancellation and journal completion, seam terrain and
  shared overview refresh, contested pickup with one winner, stale source
  checkpoint rejection, destination failure, and source failure while its
  handoff save was blocked. It also covers cold cross-region death/respawn,
  unchanged neighbouring owners and the VM runtime, and shared budget bounds.

Owner replacement advances region and player incarnation fences. Whole-runtime
restart remains separately tested. Older fixtures now inspect the actual owner,
aggregate regional residency, and distinguish those two restart contracts.

## Development TCP smoke runs

The JSON files record the dirty development worktree, workload and timing details.
The four spread runs passed correctness checks:

- 20-player spread invariants: acknowledgement p95/p99 **49.2/51.1 ms**.
- 30-player spread actions: **48.5/50.6 ms**.
- 30-player spread travel: **48.4/50.5 ms**.
- 30-player spread whole-runtime restart/rejoin: **48.3/50.5 ms**.

The initial 100-player dense run failed correctness with **40 unexpected
acknowledgements**, despite an empty harness error list. It exposed duplicate
acknowledgements after handoff. The source acknowledgement sequence is now
transferred alongside the original input timestamp, and destination resumption
preserves any newer input already received. The failed run is retained as
`dense-before-ack-fix.json`; its maximum acknowledgement latency was 2,618 ms
while sharing the local machine with PostgreSQL regression work.

The corrected 100-player dense run **passed correctness with zero unexpected
acknowledgements**, p95/p99 **49.1/51.4 ms**, and maximum **56.0 ms**; see
`dense.json`.

The action run includes expected gameplay rejections
(e.g. conflicting or unavailable actions), distinguished from harness errors.
All reports explicitly retain `qualification: false`.

Milestone 7 still needs the combined gameplay workload, target populations,
one/eight-hour soaks, failure/admission/draining/readiness checks, and the accepted
hosting-tier CPU/RAM/network headroom gates. This increment does not certify
2,000 players or remove the single-BEAM/shared-router infrastructure boundary.

## Reproduction

From the repository root:

```sh
cd server
rebar3 compile
rebar3 eunit
cd ..
python3 -m unittest discover -s server/scripts -p 'test_*.py'
python3 server/scripts/pg_integration.py --pg-bin /usr/local/opt/postgresql@18/bin --output /tmp/m6-pg.json
python3 server/scripts/tcp_load.py --local-fixture --players 30 --seconds 10 --layout spread --scenario travel --output /tmp/m6-travel.json
```

Use the appropriate PostgreSQL binary directory on other hosts. To isolate the
handoff and failure checks, discover `test_regional_simulation.py`. Use distinct
TCP ports when running workload generators concurrently.

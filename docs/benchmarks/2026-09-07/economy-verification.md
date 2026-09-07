# Economic transaction verification

Historical verification captured before the PostgreSQL runtime cutover. Status
statements and counts below describe that checkpoint, not the current server.
See [current runtime verification](postgresql-live-verification.md) and the
[active plan](../../implementation-programme.md) for current status.

Development checks on 2026-09-07, based on commit
`4052eb832a2999ae6cb4cb457a2d28b2b9e37f3a` with the economic-plan changes in the
working tree. These results do not qualify a hosting tier or enable PostgreSQL
in the live world.

- `cd server && rebar3 eunit`: all 200 Erlang tests pass.
- `cd server && rebar3 compile`: live fixture modules compile.
- `python3 -m unittest discover -s server/scripts -p 'test_*.py'`: all five tests
  pass, including isolated real-world transfer and economic callback fixtures.
  The economic fixture exercises rejected fills and crafts, timed dig failure
  and success, corpse-to-skeleton recovery with child identity preservation,
  stale terrain rejection, and rollback after terrain/buried/ground writes.
  It invokes timed completion inside the actual world process to make fault
  injection deterministic against unrelated condition checkpoints.
- `python3 server/scripts/pg_integration.py --pg-bin /usr/local/opt/postgresql@18/bin
  --output /tmp/yonder-economy-pg.json`: complete isolated PostgreSQL 18.6 recovery
  suite passes, including new economic projection, seam edit, retry and restore
  checks. The temporary cluster stopped after verification. See
  [machine-readable results](postgresql-economy-commits.json) and
  [checks](postgresql-economy-commits-checks.txt).
- `python3 server/scripts/tcp_load.py --local-fixture --players 10 --seconds 10
  --scenario actions --output /tmp/yonder-economy-tcp.json`: correctness passes;
  2,010 offered movement inputs, 1,970 acknowledged, 40 coalesced/replaced, no
  unexpected disconnects or unresolved inputs. Movement acknowledgement RTT is
  p95 48.8 ms / p99 51.2 ms. The 20 forage requests include ten expected cooldown
  rejections. This workload checks general TCP regression, not crafting/terrain
  throughput or authoritative economic-action latency. See
  [TCP results](tcp-economy-change-smoke.json).

The backup verifier runs in a fresh Erlang VM. It loads the known item/payload
modules before safe ETF decoding, then verifies consumed ingredient tombstones,
the crafted wall, remaining soil mass and the canonical seam overlay. It does
not allow persisted payloads to create arbitrary atoms.

Remaining durability work includes other gameplay/lifecycle transitions,
PostgreSQL buried-container projection, action IDs and stable IDs in the client
protocol, asynchronous live completion, startup/login and five-second condition
checkpoints. Existing Mnesia data is not migrated or reset by this change.

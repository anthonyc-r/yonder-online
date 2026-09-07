# PostgreSQL runtime cutover and Mnesia removal

Normal startup and all gameplay now use PostgreSQL. The Mnesia adapter, runtime
selection branches, legacy player loader, corner/tree overlay recovery and direct
mutation APIs have been removed. Mnesia is absent from the application dependency
list and the assembled release manifest. Existing data directories were not
changed; no legacy data migration or development reset was performed.

Verified on the local Intel i9 macOS host, OTP 29 and PostgreSQL 18.6:

- 221 Erlang tests and all 11 Python tests pass. All eight gameplay integration
  fixtures now use isolated PostgreSQL, preserving failed-publication, mass,
  container-viewer, death-retry and recovery checks.
- PostgreSQL transactions/import/backup/restore pass, including real TCP login,
  stable player IDs, five-second checkpoints, runtime epoch fencing, live economic
  rollback, ordered nested containers, burial and unearthing.
- Failed recovery checkpoints refuse a join; retry succeeds without restarting
  other players. Restoring the backup preserves the live fixture's player life
  epoch and nested container identities/order.
- The 10-player, 10-second TCP smoke run reports no errors: p95 authoritative
  acknowledgement RTT 47.9 ms, p99 50.5 ms. Movement invariants and restart fencing
  also pass with PostgreSQL. These short local runs are not hosting qualification.
- The callback-only diagnostic probe now uses isolated PostgreSQL. The release
  builds successfully without a Mnesia dependency.

The port caught and fixed terrain writes being misclassified in unearthing,
container order loss after recovery, imprecise cooldown expiry, and small sip
nutrition bypassing commits when rounded item weight stayed unchanged. Runtime
restart fencing now uses a durable runtime epoch separate from world generation.

Milestone 3 remains open: economic world calls still wait for the bounded pool,
protocol 19 still needs reconnect-safe operation IDs and revision envelopes,
and broader outage/uncertain-action handling and real-client recovery need
qualification. Whole-world server residency, distant terrain LOD, regional owners
and full hosting qualification remain in the retained programme. Animals remain
outside scope. No capacity gate was relaxed and no final capacity is claimed.

Reproduce from the repository root:

```sh
(cd server && rebar3 compile && rebar3 eunit && rebar3 release)
python3 -m unittest discover -s server/scripts -p 'test_*.py'
python3 server/scripts/pg_integration.py --output /tmp/pg-result.json
python3 server/scripts/tcp_load.py --local-fixture --players 10 --seconds 10 --output /tmp/tcp-result.json
python3 server/scripts/tcp_load.py --local-fixture --players 2 --scenario invariants --output /tmp/invariants.json
python3 server/scripts/tcp_load.py --local-fixture --players 2 --scenario restart --seconds 2 --output /tmp/restart.json
python3 server/scripts/scalability_check.py load spread 2 2
```

For non-Homebrew installations, give `pg_integration.py --pg-bin` the database
binary directory. Other fixtures discover `pg_config` or use `PG_TEST_BINDIR`.

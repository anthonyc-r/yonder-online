# Wall placement and burial verification

Historical verification captured before the PostgreSQL runtime cutover. Status
statements and counts below describe that checkpoint, not the current server.
See [current runtime verification](postgresql-live-verification.md) and the
[active plan](../../implementation-programme.md) for current status.

Development checks on 2026-09-07, based on commit
`e8a385a7e44a3daf05db264d3a7fc0d7c69a3889` with the object-transaction changes in
the working tree. These checks do not qualify capacity or switch live gameplay
to PostgreSQL.

- `rebar3 compile` and `rebar3 eunit` from `server/`: compilation succeeds and all
  201 Erlang tests pass.
- `python3 -m unittest discover -s server/scripts -p 'test_*.py'`: all six tests
  pass. The new isolated world fixture exercises failed/successful wall placement
  and burial, occupied edges, retained corpse contents, shovel wear, closure of
  actor and observer container views, and rollback after object writes but
  before player serialization. Timer completion executes in the real owner
  process with deterministic fault injection.
- `python3 server/scripts/pg_integration.py --pg-bin /usr/local/opt/postgresql@18/bin
  --output /tmp/yonder-objects-pg.json`: the full isolated database suite passes.
  The new test blocks two different players' placements inside PostgreSQL, then
  releases them together. Exactly one edge is occupied; the loser receives a
  definitive failure and retains their item. The owner-local gate separately
  rejects overlapping edge keys before submission. Saved results replay without
  consuming more items, and backup restoration preserves edge occupancy.
- The previous-schema fixture creates schema 2 in a separate temporary database,
  verifies readiness rejection, explicitly upgrades it and confirms existing
  records remain unchanged. Fresh-schema installation and migration replay also
  pass. Tests never modify an existing user database or run a production reset.

See [machine-readable results](postgresql-object-commits.json) and
[database checks](postgresql-object-commits-checks.txt). PostgreSQL 18.6 ran only
in the temporary cluster, which stopped after verification.

The live server still uses Mnesia. PostgreSQL burial/decay/lifecycle projection,
remaining gameplay transitions, client durable operation IDs, asynchronous live
completion and checkpoint scheduling remain ahead of the storage cutover.

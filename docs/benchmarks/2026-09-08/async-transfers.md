# Asynchronous transfer continuation verification — 8 September 2026

Live transfer transactions now use the bounded owner-local commit gate. This is
an increment of milestone 3; the storage milestone and hosting qualification
remain open. Protocol 19 and stored-world schemas are unchanged.

## Verified behavior

The new `server/scripts/async_transfer_integration.escript` fixture creates an
isolated PostgreSQL world and exercises the real supervisor and world process.
It suspends pool processing with two transfers admitted and checks that neither
publishes a result, both players retain their current inventory, and movement
continues. A synchronous economic write against a reserved player is rejected.
It kills one session while its transfer is pending, rejects replacement login,
then resumes storage and verifies recovery of the committed inventory. A row
lock delays a pickup while a competing pickup is rejected.

The fixture also discards a committed database response, delivers an uncertain
completion to the live owner, and verifies that retry finds the saved receipt.
The owner restarts through supervised recovery without applying its tentative
plan; the recovered inventory and ground contain each item exactly once. Death
during a pending drop is deferred before corpse allocation, then produces an
empty corpse after the item has durably moved to ground.

## Checks

All commands ran locally against the working tree based on `00f9ff5`:

- `cd server && rebar3 eunit`: all 221 tests passed, including preservation of
  current movement/condition and rejection of changed inventory at application.
- `cd server && python3 -m unittest discover -s scripts -p 'test_*.py'`:
  all twelve tests passed, including the new delayed-transfer/replay fixture.
- The new fixture passed separately after adding its pending-death case.
- `cd server && python3 scripts/pg_integration.py --port 15439`:
  full integration, live TCP gameplay/recovery, interrupted transactions,
  backup/restore and explicit administrative world checks passed. Machine-readable
  evidence is in [postgresql-integration.json](postgresql-integration.json).
- `cd server && rebar3 as prod release`: production release assembled.

Every database used by these runners was a newly created temporary cluster.
No existing world was reset or deployed.

## Remaining work

Pickup/container decay preflight, other economic actions and logout writes still
have synchronous storage waits. Replay recovery reloads the entire world and
interrupts sessions. Protocol 19 still has no client operation IDs for safe
reconnect retries. Complete those continuations, condition reconciliation and the
coordinated action protocol before claiming the storage milestone complete.
These are functional checks, not latency measurements or capacity qualification.

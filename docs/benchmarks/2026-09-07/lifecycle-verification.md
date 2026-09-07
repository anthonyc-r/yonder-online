# Lifecycle and recovery verification — 2026-09-07

Historical verification captured before the PostgreSQL runtime cutover. Status
statements and counts below describe that checkpoint, not the current server.
See [current runtime verification](postgresql-live-verification.md) and the
[active plan](../../implementation-programme.md) for current status.

Development correctness checks; neither hosting tier is qualified.

- 218 Erlang tests pass, including bounded checkpoint scheduling, identity,
  tree/burial projections and economic condition snapshot checks.
- Eleven Python tests pass, including isolated live Mnesia worlds for trees,
  forage/consumption, death, crafting, walls/burial and transfers.
- PostgreSQL 18.6 integration passes in a fresh temporary cluster, including
  concurrent writes, interruption, replay, backup/restore, bounded imports,
  explicit schema upgrades, first-join identity, checkpoint revision fencing,
  deduplicated reads, byte-budgeted revisioned pages and batched checkpoint SQL.
  The cluster is stopped afterward; existing databases/worlds are untouched.
- Paused-world TCP fixtures verify bounded asynchronous action queues, movement
  and output responsiveness, initial join ordering, deadline closure and rejoin.
  Chunk subscriber fixtures verify remote edits, deduplicated seams, walls/trees/
  dropped items, leave cleanup and packed cache invalidation/recovery.
- A 10-player, eight-second TCP actions smoke test passes. Movement acknowledgement
  RTT is p95 48.4 ms / p99 50.6 ms; 1,610 inputs offered, 1,573 acknowledged and
  37 coalesced. Twenty forage commands include ten expected cooldown rejections.
  This does not measure successful action latency or establish capacity.

The live server remains synchronous Mnesia. PostgreSQL projections, login and
checkpoint components await coordinated session/protocol/world integration.
Client protocol, resident-corner and socket tests pass under address/undefined
behaviour sanitizers. The macOS client bundle builds, and streaming, water, tree
and distant rendering fixtures pass. Nearby storage is now bounded; whole-world
distant rendering remains pending. The wire protocol is now version 19: 64-bit opaque entity IDs and bounded pose
batches require the updated client. High-bit collision fixtures cover decoding,
renderer indices, removals and real TCP item transfers. Raw metadata and logs
are in the adjacent JSON and checks files; revisions include uncommitted work.

Separate crowd development runs are saved alongside this record. The 100-player,
15-second dense workload before publication separation (protocol 18) measured
movement RTT p95 93.6 ms / p99 105.8 ms. After 10 Hz observer publication, protocol
19 measured p95 57.4 ms / p99 63.6 ms. Both passed correctness and failed the p95
latency gate. Protocol width and scheduling changed between these runs, so this
is a development comparison, not an isolated causal or hosting-capacity result.
Slicing and wire batching measured p95 55.4 ms / p99 58.7 ms. Grouping prepared
poses before waking each observer then measured p95 50.3 ms / p99 53.3 ms,
with 29,016 acknowledged inputs and 1,084 coalesced. The latter run encoded
1,325,455 poses into 120,733 batches (about eleven poses per batch), with
70,490,247 replication bytes. It still fails the p95 gate. Subsequent distance
tiering is covered by correctness fixtures and is not included in those timings.
Protocol 19 restart and movement-invariant runs also pass; their raw results
are saved alongside this record.

Subsequent correctness checks cover 20/10/5 Hz publication, final outer-tier
poses after stopping, concurrent account registration, and staged joins. TCP
fixtures require initial player state before any streamed terrain. A paused-world
fixture verifies no chunk construction in the initial join callback, one nearby
chunk per continuation, session fencing and cancellation on disconnect. Scheduler
fixtures exercise round-robin fairness, replacement and removal for 2,000 jobs.
All eleven Python tests and 218 Erlang tests pass after these changes.

The user has accepted the latest local crowd timing as adequate for development.
Further local latency tuning is deferred in favour of completing architecture
and gameplay. Final hardware/workload qualification remains outstanding.

A ten-player simultaneous-login correctness smoke run also passes, with all ten
sessions receiving initial state, nearby terrain and the distant lattice. The
harness now reports those three stages separately (`staged-login-v19.json`).
An additional publication regression crosses an observer from the outer tier
into the near tier after the source stops, verifying its pending final pose is
not discarded by the distance change.

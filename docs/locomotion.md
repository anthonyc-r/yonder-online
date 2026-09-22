# Terrain movement

Press **X** to toggle auto-walk in the direction the camera faces. Press **X**
again or any **WASD** movement key to cancel it. Opening chat or losing window
focus also cancels auto-walk.

Players walk at 2 m/s on flat ground (1 m/s when exhausted). Diagonal input is
normalized. Uphill speed falls linearly from 100% at 10 degrees to 25% at
45 degrees, based on the incline in the direction of travel. Walking downhill
or across a contour gives no speed bonus.

Terrain steeper than 45 degrees automatically activates Climbing. Climbing
continues until the terrain falls below 40 degrees, avoiding mode flicker.
Every terrain slope can be climbed; this does not add climbing on structures
or trees. Underground floors continue to use the existing mine navigation.

Climbing moves at 0.5 m/s along the surface. Ascending, descending, traversing,
and holding still all drain stamina. Drain decreases linearly from 5 points/s
at skill 1 to 2.5 points/s at skill 100. There is no stamina regeneration while
climbing or falling. Ten seconds of actual climbing movement earns one normal
skill increment. Obstructed input and holding still earn nothing.

At zero stamina the player loses grip and falls or slides downhill. Releasing
movement input does not stop the simulation. A falling player cannot reattach
until landing on walkable ground or in swimming-depth water. Active work and
combat are cancelled when climbing/falling starts; new physical actions require
stable footing. Chat, inspection, and inventory selection remain available.

Airborne movement uses gravity of 9.81 m/s². Steep ground projects motion and
gravity downhill. Velocity is capped at 60 m/s, which also bounds collision
substeps on extreme cliffs. Walls, trees, map edges, and resident terrain remain
authoritative collision constraints. Movement is not advanced into unloaded
terrain. Terrain edits schedule support re-evaluation for affected players.

A continuous fall/slide causes damage once when it ends, using the vertical drop
from its highest point. Drops through 3 m are safe. Damage increases linearly to
100 at 15 m, capped at 100, and is shared equally between both legs and torso.
Existing wounds can make shorter falls lethal. Landing in water at least 1 m
deep prevents fall damage; the usual swimming stamina and drowning rules then
apply. Shallow water does not cushion a fall. Death uses the existing atomic
corpse/inventory/respawn transaction.

## Configuration

Server application keys (defaults):

- `locomotion_slow_angle`: 10.0
- `locomotion_walk_angle`: 45.0
- `locomotion_exit_angle`: 40.0
- `locomotion_climb_speed`: 0.5
- `locomotion_novice_drain`: 5.0
- `locomotion_expert_drain`: 2.5
- `locomotion_gravity`: 9.81
- `locomotion_safe_drop`: 3.0
- `locomotion_lethal_drop`: 15.0
- `locomotion_skill_seconds`: 10.0

Use positive values, with slow angle < walk angle < 90, exit angle < walk angle,
and safe drop < lethal drop. Existing condition movement-speed settings continue
to apply to walking. Reconnect clients after changing movement tuning.

## Scheduling and persistence

Physics uses the existing regional 20 Hz scheduler, not packet arrival time.
A region-local active index retains stationary climbers and falling players.
Idle grounded players are not scanned or simulated each tick. Input expiry
stops voluntary movement only. Grounded movement uses one step, including small
scheduler overruns; falling uses temporal and spatial substeps. At 60 m/s and a
100 ms maximum tick there are at most 25 substeps (10 ms / 0.25 m bounds). A single sample computes
height and gradient from four packed terrain corners.

Movement has no synchronous database work. Climbing skill gains use existing
asynchronous durable economy transactions, with earned time retained while
storage is busy and deducted only on successful commit. The transaction's
snapshot already contains the deducted time, preventing repeated rewards after
reconnect. Ongoing motion and condition changes survive content commits.

Checkpoint/lifecycle payloads store mode, Z, velocity, fall peak, and uncommitted
climbing time. Old checkpoints default to grounded movement and zero time;
existing characters default to Climbing 1. Region handoffs preserve falling
motion, reconnect resumes without offline time advancement, and respawn clears
locomotion. Earned climbing time survives death, including progress waiting for storage. No SQL migration is required.

## Validation

`rebar3 eunit` covers movement formulas, skill efficiency, stationary drain,
exhaustion, single-impact wounds, water, checkpoint compatibility, jitter, and
bounded fall work. `python3 -m unittest discover -s scripts -p
 'test_locomotion_integration.py'` runs isolated PostgreSQL/TCP tests covering
no-input falling, action blocking, durable skill gains, reconnect, lethal
landing, water, and falling across region ownership boundaries.

Client CTest targets `terrain_locomotion`, `local_movement`, `protocol`,
`terrain_footing`, and `world_state` cover prediction, protocol decoding, and
terrain behavior. `yonder_client_integration_test` also checks falling Z and
HUD transitions through the real client. Optional `YONDER_TEST_CAPTURES`
produces climbing and falling captures.

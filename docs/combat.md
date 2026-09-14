# Combat — protocol 30

Choose **Attack** from the context menu of a visible animal or another player.
You retain one target and automatically attack whenever it is alive, within weapon reach, and reachable past terrain and
walls. Facing does not gate hits. Movement remains under your control. **Stop
attacking** or Escape clears your target; an animal can continue pursuing you.
Player combat uses the same weapon reach, timing, stamina, accuracy, automatic
defence, equipment wear and wound rules. Players choose whom to attack; being
attacked does not automatically select an opponent. You cannot attack yourself.
A target's death clears the attack, so it cannot carry over to their new life.
PvP reach uses the players' actual horizontal and vertical separation. Sloping
ground does not block a nearby opponent merely because wildlife cannot walk that
tile; walls, closed gates and intervening terrain still block the attack.

In Inventory, drag an item onto **right hand** or **left hand** under **body**
to hold it. Both hands accept any intact carried item. Move items between hands
by dragging them, or drag a held item back onto the inventory heading, a bag row
or the space below the rows to put it away. Right-click a hand slot for **Put away**.
Each occupied slot opens as a container with its item beneath it. The item leaves
the inventory list and its count/weight, and returns there when put away.
Double-click and item context actions work on the item in either location.
The body opens by default and retains wound inspection.
Other body parts reject drops: armour items and worn slots are not yet implemented.

Attacks use a weapon held in the right hand, never a merely activated inventory
tool. Empty hands and held non-weapons use the same low unarmed damage. A shield in the left hand protects automatically. The Combat
panel shows the weapon, quality, condition, skills, stamina and attack progress.
There are no manual strikes, guards, interrupts or retreat stances.

Nearby chat reports named attackers, victims, body parts, hits, misses, blocked
damage and deaths. For example: `Dog bites Alice's left hand but misses.` Wounds
are applied to the reported part. Weapon/shield breakage and pauses for reach or
stamina are explained to the affected player. Saved outcomes publish only after
commit; retries reuse the swing's deterministic accuracy and body-part rolls.

An attack uses a 600 ms wind-up and 1,900 ms recovery and costs 8 stamina.
Out-of-reach waiting spends no attack stamina. Exhausted characters pause,
regenerate stamina and resume automatically. Switching targets or stopping never
refunds a committed wind-up or bypasses recovery. Equipment changes wait for
recovery and pause new attacks until they settle. Broken, missing or decayed
weapons cannot grant damage or protection. Weapon attempts cause wear even on
misses; successful automatic blocks wear the shielding item.

## Skills and equipment

**Weaponry** and **Defence** start at 1, persist with combat transactions, use the
existing diminishing skill gains and cap at 100. An in-reach player swing trains
Weaponry, including a miss. An incoming in-reach animal or player attack trains
Defence, including a successful evasion. Waiting, changing targets and cancelled wind-ups
grant no skill. Existing characters receive both new skills at 1 on loading.

Accuracy is `clamp(0.65 + (offence - defence) * 0.007, 0.05, 0.95)`.
Weaponry provides only a 0.804–1.2 damage multiplier. Weapon type, material,
quality and remaining condition determine the main damage value. Metal
properties use the existing material effectiveness and wear rules; a low-quality
soft-metal weapon is substantially weaker than a well-made steel weapon.
Defence improves evasion and automatic protection. Shields block substantially
more than a weapon alone; quality and Defence improve that protection, and
blocking spends stamina. Empty hands cannot block.

Base weapon damage: fists 3, crafting knife 12, stone hatchet 14, wooden spear 16,
metal hatchet 20, metal axe 26, longsword 30. Reach is 1 m for fists/knives, 3 m
for spears, and 2 m for other melee weapons. Spears (item 155, recipe 317) and
shields (item 156, recipe 318) retain their existing Carpentry recipes.

## Animal behaviour

Every species fights back when attacked, including owned animals and herbivores;
none flee an attacker. Rabbits bite weakly, deer and horses kick, and dogs,
wolves and bears bite. An animal retains one opponent even if another attacker
hits it. Wild wolves and bears can acquire prey themselves; other animals only
retaliate. Animals also retaliate against animal attackers.

Species base health / attack / combat skill are rabbit 15 / 2 / 5, deer 70 / 10 /
25, horse 120 / 18 / 40, dog 80 / 14 / 35, wolf 110 / 18 / 50, and bear 350 / 35 /
95. Genetic health, speed and attack modifiers still apply. A novice hits a dog
about 41% of the time and a bear only 5%; the bear hits a novice 95% of the time.
Good equipment makes a dog feasible, while a bear requires trained offensive
and defensive skills as well. These are initial tuning values, not a guarantee
of a particular encounter's outcome. Existing animals retain their saved health;
new animals receive the new base health.

Pursuit retains bounded chase/search/return states. Wolves warn for one second
and bears for two. Animals keep fighting a nearby opponent when their chase
clock expires; if the opponent escapes they search or return home. Attacking a
returning animal makes it retaliate again. Returning never teleports or heals it.

Walls and closed gates block movement, sight and attacks. Existing water, slope,
mining-floor and wildlife tree policies remain. Cached routes expire after one
second and are checked before the next segment; blocked segments trigger bounded
replanning (32 expansions, 128 frontier entries). Pursuit uses its own stopping
distance, so the more distant pet-follow stopping rule cannot prevent an attack.

A player disconnecting while engaged, targeted or pursued remains stationary
and vulnerable for 30 seconds, with automatic defence and no new attacks. Reconnecting reuses
that live character after pending writes drain. A PvP exchange also keeps both
players exposed to logout for 30 seconds after their most recent resolved attack,
even if they stop attacking. This exposure follows region transfers.
A new player life invalidates an old pursuit target; region transfer preserves that life identity. Restart never
replays offline movement or overdue attacks.

## Authority and bounded work

`yonder_combat` contains pure rules and validated configuration; `yonder_combat_queue`
maintains one ordered deadline per active player. `yonder_combat_world.hrl` integrates
it with regional ownership. A 50 ms timer consumes at most the configured combat
budget (64 by default), ordered by deadline, actor and sequence. There is no process
per fight or scan of all players for combat. Target/stop inputs, including right-click Attack and repeat attack, use sequenced,
session-fenced casts so they remain responsive while economic requests wait.

Animal index slices run every 50 ms, at most 64 animals per slice; an individual
animal retains its 250 ms steering interval. Pending entity commits prevent another
local simulation write. Independent movement writes batch through the existing
bounded commit gate. Animal-only movement does not rebuild the structural wall index.
The timer cadence includes slice work instead of adding 50 ms after each slice.
Under pressure, ambient wandering yields; there is no burst of catch-up impacts.

The existing animal delegation model is extended: a retained player target's region
has precedence over the nearest observer when choosing the animal simulation owner.
This places player-wound validation and reservation with the live target owner,
including across physical region boundaries. Storage still fences all affected
regions and revisions. Animal attacks do not require a separate remote-player
damage reservation. Player attacks against neighbouring animals use the existing
cross-region economic transaction path. Competing stale writes fail and enter recovery.

For PvP, the attacker's region reserves its character while the victim's region
validates the current positions, life identities and defence, then saves both
players and their equipment in one bounded transaction. Both region owners and
player revisions are fenced. Movement continues; economic writes, checkpoints,
death and handoff wait for the reserved exchange. Reciprocal admission conflicts
retry with staggered delays. Losing either owner while an exchange is pending
stops the dependent owner so recovery reloads durable state. The reservation and
phase are transient; restart does not repeat the attack.

Wind-up costs, equipment, wounds and weapon wear publish after durable commit.
Uncertain operations retain the existing commit identity and retry through the
commit gate. Movement advances independently; completion merges condition deltas
into current state. Admitted impacts drain before handoff. Bounded, expiring handoff
memos preserve transient phase, cooldown and combat-life state within the same VM.
Death uses the existing exactly-once corpse transaction and clears combat/equipment.

Protocol 30 retains client message 16 and server messages 142/143, and appends
Weaponry and Defence to the Skills payload. Both endpoints must be rebuilt. No
SQL migration is required. Equipment commands
use durable command envelopes; combat intent is transient and sequenced. Phase
snapshots include life/attack sequence and remaining phase time. Animal snapshots
are included after streamed object pages and phase changes publish to nearby viewers.
Newly visible players request an owner-provided combat snapshot. Outcomes use the
existing reliable, bounded outbox. Client animation never decides damage.

## Verification and capacity qualification

Run from the repository root:

```sh
cd server
rebar3 eunit
python3 -m unittest discover -s scripts -p 'test_combat*.py'
python3 scripts/combat_capacity.py --players 50 --workers 5 --seconds 10 --layout dense --output-directory /tmp/yonder-combat-hotspot
```

The integration tests create isolated PostgreSQL worlds; they do not modify a
running development world. Tests cover durable attacks, equipment, stale input,
work exclusion, reconnect exposure and real TCP region crossing. PvP integration
covers local and cross-region fights, context menus, self-target rejection, range,
durable wounds and skill gains, weapon/shield wear, reciprocal attacks, logout
exposure, death/corpse creation, new-life fencing and remote-owner rejection.
Pure tests cover automatic defence, accuracy and equipment balance, deadlines, retaliation, persistent targets, gate/search behaviour,
new-life fencing, fast restart cancellation and actually catching a running player.

The diagnostic runner starts a synthetic flat world and multiple external Python
processes speaking TCP. It requires confirmed outgoing/incoming damage and rejects
command errors. Reports always have `qualification: false`. The generator/server/
PostgreSQL share the host; short runs and the fixture are not hosting qualification.
Normal wounds, deaths and equipment loss are retained, so a long run needs a
representative resupply/recovery workload rather than immortal test combatants.

For an explicitly prepared test server, `tcp_load.py --host ... --scenario combat
--combat-share 0.25` assigns one quarter of accounts to fighting; the remaining
accounts alternate movement, wall crafting, dropping/picking up the crafted item,
and gathering on fresh tiles. Commands carry current revisions and wait for durable
results; shutdown drains admitted timed work. A share of `1.0` assigns all accounts
to fighting. Remote fixtures should seed five sticks alongside combat equipment to
exercise crafting immediately. `--hotspot-players 50` reserves the first 50 accounts
for combat and applies the selected share to the remaining accounts. The disposable
runner's `--layout hotspot` places those 50 players and 50 animals together, with
the remainder distributed. For example:

```sh
python3 scripts/combat_capacity.py --players 100 --workers 5 --seconds 20 --layout hotspot --combat-share 0.25 --output-directory /tmp/yonder-combat-mixed
```

Resupply and recovery after deaths remain necessary for the final sustained-load
soak: clients stop engaging when their equipped weapon is lost, and reported death
counts must be checked when assessing how much combat work was actually admitted.

**Hosting qualification remains open.** Neither 500 nor 2,000 concurrent players is
certified by this change. [Recorded local diagnostics](benchmarks/2026-09-10/combat-smoke/README.md)
include a 50-player/50-animal hotspot, mixed gameplay and the unchanged stricter
movement benchmark. Required evidence remains:

- 500 on 2 dedicated cores / 4 GB RAM / SSD; 2,000 on 8 dedicated cores / 16 GB RAM /
  SSD, with PostgreSQL included and a separate load-generator machine.
- Representative terrain/structures/wildlife; movement baseline, distributed 25%
  and 100% combat, and 50 nearby players plus 50 hostile animals with mixed gameplay.
- Short prerequisite, one-hour qualification and eight-hour soak per tier.
- Movement RTT p95 ≤100 ms / p99 ≤150 ms; combat deadline lateness p99 ≤100 ms;
  impact-to-confirmed-outcome p99 ≤200 ms; no persistence/correctness failures or
  growing backlogs, no swapping, and 20% combined CPU/RAM headroom.

Fixed-cardinality metrics include `combat_deadline`, `combat_animal_deadline`,
`combat_impact`, `combat_commit`, `animal_path_replans`, `animal_path_cache_hits`,
`animal_path_expansions` and existing animal tick/conflict, checkpoint, movement,
outbox and regional queue metrics.
`combat_commit` records player commit latency; `combat_impact` records scheduled
impact-to-applied completion for player and animal attacks. Animal wind-up deadlines
can bypass the normal 250 ms steering interval and resolve on a 50 ms scheduler slice.
Keep the existing stricter movement benchmark gate unchanged. Do not promote the
hosting tiers until the complete workload and hardware evidence pass.

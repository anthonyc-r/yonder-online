# Yonder binary protocol

Little-endian throughout. IEEE-754 `f32` for floats.

## Frame

```
u32 payload_bytes     # size of (msg_id + payload), not including this field
u16 msg_id
u8  payload[payload_bytes - 2]
```

Maximum payload is 1 MiB. Incomplete frames stay in the socket buffer.
The client admits at most 64 KiB from the socket per rendered frame, retains at
most 2 MiB of undecoded input, and decodes at most 128 messages / 64 KiB / one
terrain, object-page or distant message per frame. A single legacy frame above the normal byte
budget may progress alone, up to the 1 MiB ceiling. FIFO ordering is preserved.
Client writes use a bounded 64 KiB queue and return on socket backpressure;
connection closure discards partial frames and pending writes before rejoin.
Terrain dimensions/counts must fit the frame before allocating decoded arrays.
The current coordinated wire version is 46. Version 46 appends Goldsmithing (skill 30), gemstone/luxury IDs 326–337, precise gemstone metadata and bounded accessory appearances; rebuild and deploy both endpoints together. No SQL migration is required. Version 45 appends Lockpicking (skill 29), lock/key items and private door-collision overlays (157); rebuild both endpoints together. No SQL migration is required. Version 44 adds container drag transfers and close notifications (22); rebuild both endpoints together. No database migration is required. Version 43 adds inventory fluid transfers (21) and exact microlitre quantities to container rows (128); rebuild both endpoints together. Existing ink and water saves remain compatible without a new migration. Version 42 appends book binding (item 320), incremental binding and handwritten-copy commands, and moves document crafting to ordinary context actions. Rebuild both endpoints together; migration 022 remains sufficient. Version 41 appends Writing (skill 28), item IDs 305–319, document commands/views and revisioned two-player trades. Apply migration 022 and rebuild both endpoints together. Version 40 widens item-type identifiers to little-endian u16, appends Clothmaking, Leatherworking and Strength to skills, adds worn equipment and appearance snapshots, and reports Strength-based carrying limits. Rebuild both endpoints together. Version 39 appends active water container/item IDs to inventory snapshots for activating contained water; rebuild client and server together. No SQL migration is required. Version 38 appends Gardening as skill 24 (48 skill bytes), adds gardening action IDs 900–943 and item IDs 198–241. Existing worlds need no SQL migration; rebuild server and client together. Version 37 adds persistent vessels (147), placement previews (148), shipbuilding progress (149), and Weaving as skill 23 (46 skill bytes). Apply migration 021 and rebuild client/server together. Version 36 adds an owner-only death prompt (146) and explicit respawn request (18); rebuild client and server together. No SQL migration is needed. Version 35 adds staged civic construction, quality-based garrisons, paid guard slots, refuge sites and typed defence fields on message 145. Apply migration 020 and rebuild client/server together. Version 34 adds civic commands/state, Lawkeeper as the 22nd skill (44 bytes), and item IDs 169–175. Apply migration 019 and rebuild client and server together; see [kingdoms](../docs/kingdoms.md). Version 33 appends Fishing to skills and 256 packed habitat bytes after terrain corners in chunk messages 117/137. Apply migration 018 and classify existing worlds explicitly; see [fishing](../docs/fishing.md). Version 32 adds terrain locomotion and Climbing; rebuild client and server together. No SQL migration is needed. Version 28 appends Animal Husbandry to the skills message; existing players start at 1 without a SQL migration. Rebuild client and server together. Version 27 adds persistent animals and husbandry; apply migration 016 and rebuild both client and server. Version 26 appends Paving to the skills message; existing players start at 1. Rebuild client and server together. Version 25 appends Construction to the skills message; rebuild client and server together. Existing players start Construction at 1 without a SQL migration. Version 24 adds underground geometry, floor identity, light lifetimes, Mining and Prospecting; apply SQL migration 015. Version 23 uses 32-bit terrain heights in decimetres, adds clay material ID 5, and renders 4 m tiles. Build client and server together and apply SQL migration 014 before starting the server.

Sessions keep at most one gameplay request outstanding against their bound world
process and queue at most 16 further commands / 16 KiB of decoded terms in FIFO
order. Excess actions receive an error before admission. Movement intents and
outbound updates continue while a gameplay reply is pending. A five-second
request deadline closes the session; closure does not imply that a submitted
action was rolled back. Durable commands use message 14 for reconnect-safe retries.
World joins also complete asynchronously, with a single identity/movement handle
from the bound world instance. Updates queued during joining are withheld until
the initial state has been sent.

Terrain-corner edits reach every session subscribed to any chunk referencing that
corner. Walls, dropped items and trees update their chunk subscribers, including
observers outside interaction range. Shared-seam recipients receive one event;
unloaded chunks no longer receive changes. Interaction authorization remains
range-limited. No wire format changes are needed for this subscription fix.

## Version 19: entity identity width

Version 19 widens every player, item, tree and container identity, including
context target IDs, from `u32` to `u64`. Entity IDs are opaque integers; clients
must retain all bits in storage, picking, UI callbacks and removal/update paths.
Context menu tokens, movement sequences, durations and mesh/chunk indices remain
32-bit. Target kind 8 uses the widened target field for a wound index, not an entity.
The PostgreSQL identity allocator uses kind tags in the upper byte (player 1,
item 2, wall 3, tree 4, animal 5) and a 56-bit serial. Players retain their durable
identity across reconnects. Connections and world runtime epochs are separate
fences; an old connection or world cannot mutate its replacement. Wall placement
still addresses an edge.

Version 20 introduced reconnect-safe commands. Version 21 rejects older clients at handshake and preserves stored
worlds. It retains these 64-bit identities and adds the durable command and
streaming envelopes described below.

Ordinary player pose publication is scheduled independently of 50 ms movement:
owners reconcile at 20 Hz, while other currently visible players receive poses
at 10 Hz within 12.5 tiles (25 m), and 5 Hz beyond that within the current
25-tile (50 m) visibility radius. Pending final poses remain retained until the
outer tier receives them, even after movement stops. This final flush includes
near observers too, covering observers crossing tiers between passes; it can
repeat the final near pose once. Visibility entry/exit follows
the 10 Hz publication schedule; interactions always validate against current
authoritative positions. Regional ownership and 20 Hz combat relationships remain
pending. All positions and distance calculations on the wire use tile units.

## Strings

```
u16 byte_len
u8  utf8[byte_len]
```

## Quality and skills

Sent as `u16` hundredths: `1.00` → `100`, `100.00` → `10000`.

## Damage

Inventory and ground items carry `u8 damage` from 0 to 100. New items start at 0. Damage follows a shared accelerating curve: the more damaged something already is, the faster it goes. Droppable items are perishable and advance that curve when looked at (food ~1 real day, corpse/skeleton 2 days, wood/peat 7 days, stone/soil/tools 14 days). At 100 the item is removed, and container contents are atomically spilled to the ground with their identities and condition preserved.

## Weight

Mass in kilograms, sent as `u32` grams: `0.20` kg → `200`, `80.00` kg → `80000`. Container items report body mass plus contents. New items use a type default (stick 0.3 kg, rock 0.2 kg, shaft 0.2 kg, handle 0.1 kg, shovel head 1.0 kg, shovel 1.2 kg, hatchet head 1.0 kg, hatchet 1.1 kg, log up to 20 kg, dirt/sand/peat 20 kg, corpse 80 kg, skeleton 15 kg) with a little forage jitter. Digging always yields 20 kg. Chopping a felled tree yields one log of up to 20 kg per action.

## Enumerations

### Material (`u8`)

| Value | Name |
|------:|------|
| 0 | grass |
| 1 | dirt |
| 2 | sand |
| 3 | peat |
| 4 | rock |
| 5 | clay |

### Item type (`u16`)

| Value | Name |
|------:|------|
| 0 | stick |
| 1 | dirt |
| 2 | sand |
| 3 | peat |
| 4 | rock |
| 5 | wooden_wall |
| 6 | scrap |
| 7 | crude_knife |
| 8 | shaft |
| 9 | handle |
| 10 | shovel_head |
| 11 | shovel |
| 12 | blackberry |
| 13 | bread |
| 14 | cooked_meat |
| 15 | stew |
| 16 | water |
| 17 | corpse |
| 18 | skeleton |
| 19 | hatchet_head |
| 20 | hatchet |
| 21 | log |
| 22 | felled_tree |

Expansion item IDs 23–144 are listed in [the model manifest](../docs/required-models.md). IDs 0–22 remain unchanged.

### Item material (`u8`)

| Value | Name |
|------:|------|
| 0 | stone |
| 1 | iron |
| 2 | steel |
| 3 | gold |
| 4 | silver |
| 5 | pine |
| 6 | copper |
| 7 | tin |
| 8 | bronze |
| 9 | lead |
| 255 | none |

### Tree type (`u8`)

| Value | Name |
|------:|------|
| 0 | pine |

### Tree stage (`u8`)

| Value | Name |
|------:|------|
| 0 | sprout |
| 1 | sapling |
| 2 | young |
| 3 | mature |
| 4 | stump |

Worldgen writes mature pines, **at most one tree per tile**. Offset, yaw, and scale vary on that tile. Stage is what the client draws; `planted_ms`, quality, and damage stay on the server and are not shown on Examine. Planting later is refused if the tile already has a tree. Chopping a standing tree to 100 damage leaves a stump on that tile and drops a `felled_tree` ground item. Destroying the stump frees the tile.

### Edge kind (`u8`)

| Value | Meaning |
|------:|---------|
| 0 | horizontal (runs east-west along `y`, from `x` to `x+1`) |
| 1 | vertical (runs north-south along `x`, from `y` to `y+1`) |

World X increases east, Y increases north. Positions are in tile units; each tile edge is 4 m. Corner `(cx, cy)` is at world `(cx, cy)`. Tile `(tx, ty)` occupies `[tx, tx+1) × [ty, ty+1)`. Heights are **10 cm steps** (`i32`); metres = `height * 0.1`. Range −10000…100000 (−1 km … 10 km). One shovel dig or 20 kg dump moves **one step** (10 cm). Sea level is `water_height` in `zone_snapshot` (0 = mean sea level); a corner is wet iff `height < water_height`.

Dense corner arrays are row-major: `y` from `0` to `height` inclusive, inner `x` from `0` to `width` inclusive.

The map is streamed in square **chunks** of `chunk_size` tiles (32). A chunk at `(chunk_x, chunk_y)` covers tiles `[ox, ox+tile_w) × [oy, oy+tile_h)` where `ox = chunk_x * chunk_size`, `oy = chunk_y * chunk_size`, and `tile_w` / `tile_h` clip at the map edge. Chunk corner arrays are `(tile_w+1)×(tile_h+1)` in the same row-major order.

**Local AOI** is 25 tiles (50 m) Euclidean. Player visibility and chat use that radius. Terrain and item/wall/tree events go to subscribers of affected chunks; chunk streaming uses a larger interest radius and is independent. Distant terrain is a coarse lattice of the whole map, sent once at login (`distant_terrain`); it is visual backdrop only and is not updated live.

---

## Client → server

### 1 `handshake`

```
u16 protocol_version   # 39
```

### 2 `login`

```
string username        # 1–16, [A-Za-z0-9_]
string password        # 1–64
```

First login with a new username registers the account.

Version 21 requires a successful handshake before login. Connections must finish
login within ten seconds. A world-process restart closes its authenticated
connections; clients must reconnect and join the new generation.

### 3 `move_intent`

```
u32 sequence           # increasing modulo 2^32; unique within this connection
f32 yaw                # radians; 0 faces +Y (north), increases toward +X (east)
i8  forward            # -1, 0, 1
i8  strafe             # -1, 0, 1  (positive is right)
```

Sent at 20 Hz while moving and once with zero axes on stopping. Sessions retain
only the latest intent; replaced inputs do not generate extra movement. The
server advances movement on its own 50 ms cadence and stops after 250 ms without
a fresh intent. An input acknowledgement confirms the latest sequence applied;
intermediate coalesced sequences need not be acknowledged individually. Sequence
comparison uses the forward half of the u32 range. The client predicts locally.

The initial implementation decodes at most 64 commands per receive turn and
retains at most 128 KiB of incoming connection data. More than 2,000 movement
packets or 40 other requests in a one-second session window closes the connection.
These are abuse ceilings; the supported normal movement input rate is 20 Hz.

### 13 `probe`

```
u64 nonce
```

Authenticated, rate-limited queue probe. The matching reply is emitted only after
the authoritative world process handles it; it does not update gameplay state.

### 4 `forage`

Empty payload. Server uses the player's current tile (always in reach). Bots and smoke still send this. The client F shortcut sends `context_act` 4 on the highlighted tile or edge (or the standing tile if the hover is not terrain) so the same one-tile Chebyshev check as the context menu applies. Grass can yield sticks, rocks, blackberries, crop seeds, wax, garden seeds or hedge cuttings; rock, dirt and peat have their own forage pools. Garden species follow Gardening unlocks, while quality and skill gains use Foraging. Any attempt can find nothing. Forage takes 5 seconds; the server replies with `action_started` immediately and applies the result when the timer completes. A foraged tile is then exhausted for `forage_exhaust_ms` (default 30 minutes) and will not offer Forage until that elapses. Former garden gathering action 900 is retired; use Forage (4).

### 5 `craft_wall`

Empty payload. Consumes 5 sticks.

### 6 `drop_selected`

Empty payload. Drops the selected inventory item on the current tile using the player's offset within the tile. Dirt, sand, and peat of 20 kg or more dump into the nearest corner instead (see `context_act`).

### 7 `place_wall`

```
u8  kind
u16 x
u16 y
```

Places the selected `wooden_wall` on that edge if in range and the edge is empty.

### 8 `dig`

Empty payload. Digs the player's current tile if a shovel is activated. Same rules as the Dig context action: 5 seconds (shortened by digging skill and shovel quality), lowers the nearest corner of that tile by one height step (10 cm) or down to the rock layer if less than a step remains, converts grass to dirt, and adds 20 kg of dirt/peat/sand/clay. A corner on the rock layer cannot be dug with a shovel.

### 9 `select_item`

```
u8 slot                # 0-based inventory index, or 255 to activate the hand
```

### 10 `chat`

```
string text            # 1–180 ASCII
```

### 11 `context_query`

```
u32 token
u8  kind               # 1 tile, 2 edge, 3 wall, 4 ground item, 5 player, 6 inventory item, 7 tree, 8 body wound, 9 item in the open container
u16 x
u16 y
u8  edge               # 0 horizontal, 1 vertical (tile/edge/wall)
u64 id                 # item, player, inventory item, tree id, or wound index (kind 8)
```

Asks which actions are valid for the player's active item (hand if none selected) against that target. The server replies with `context_menu` echoing `token`. Kind 8 is a wound on the querying player's body: `x` is the part index (same order as `player_condition`), `id` is the wound index within that part.

### 12 `context_act`

```
u16 action_id          # 0 stop the current timed action; otherwise from the last context_menu: 1 examine, 2 drop, 3 combine, 4 forage, 5 take, 6 open, 7 place wall, 8 create crude knife, 9 dig, 10 eat/drink (inventory), 11 drink (wet tile), 12 bury, 13 chop, plus Craft/Create recipes (see context_menu)
u8  kind
u16 x
u16 y
u8  edge
u64 id
```

Performs that action on the same target encoding. The server re-checks validity. Timed actions (forage, dig, craft, eat, drink, bury, chop) reply with `action_started` and finish later with `action_done` plus the usual result messages. Instant actions (examine, drop, combine, take, open) complete in the same reply. `action_id` 0 stops the current timed action (Escape, or starting to walk while eating/drinking).

**Examine** (action 1) is always offered when the target exists. Performing it on a tile, edge, wall, ground item, tree, or other player outside the same one-tile Chebyshev reach as forage, dig, take, and chop fails with `Too far away`. Inventory items, body wounds, and items in an open container have no range check.

**Chop** (action 13) is offered when a hatchet is activated on a standing tree, a stump, or a ground `felled_tree`. Each chop is timed (5 s at woodcutting 1 / hatchet QL 1, shortened by skill and hatchet quality, lengthened when stamina is low). Stamina drains while the action runs. Standing trees take damage; at 100 a `felled_tree` drops and a stump remains. Chopping a felled tree produces one log of up to 20 kg. Logs and felled trees keep the tree's wood type as `item_material` (pine today), so a pine yields a pine log. Stumps are destroyed by chopping and yield nothing. `felled_tree` cannot be taken.

**Take** (action 5) on a ground item picks it up into inventory. On an item inside an open container (kind 9) it moves that item into the looter’s inventory.

**Open** (action 6) is offered on a container item (corpse) on the ground or in inventory. The server replies with `container`.

**Fill** (action 901, root group) is offered on reachable water with an active water container that has space. Watering cans hold 1 L and barrels 100 L; containers holding other materials cannot be filled. Filling stores a normal `water` item inside the container, visible with weight and quality through Open. Watering a garden consumes 0.1 kg (0.1 L) from the active can or active water inside any reachable container, and refreshes its open contents view. Contained water offers only Examine and Drop in its context menu. Double-clicking toggles activation (action 920, target kind 9), just like an inventory item; Activate/Deactivate and Take are not menu options. Activation clears the top-level selection and is acknowledged through inventory snapshots. Drop drains water, deleting it instead of spawning ground loot. Till (action 420) appears only with an active rake on dry grass or dirt without a surface overlay; already tilled fields cannot be tilled again.

Carried containers expand inline in inventory using **+**, which sends Open (6)
on the inventory item. Existing container snapshots and updates populate its child
rows. Planting and gardening actions use root group 0; planting actions are labelled
**Plant** and use the active seeds, cutting or lifted plant. Group 5 is no longer
emitted for a Plant submenu.

**Bury** (action 12) is offered on a ground corpse while a shovel is activated. Timed like dig; hides the corpse in that tile until the next dig there.

**Eat/Drink** (action 10) is offered on an inventory food or drink. The item stays in inventory while you eat. Hunger, thirst, and nutrition apply over a timer; mass is removed in proportion to how much was actually consumed. Stopping (movement or Escape) or becoming satiated leaves the leftover mass (below 50 g the remainder is eaten). Food values scale with item weight. Eating pulls malnutrition toward `100 − quality` (so quality 30 food tends nutrition toward 30); a full stew-sized serving mostly reaches that target, smaller bites move less. Quality does not change eat speed.

**Drink** (action 11) is offered on a nearby wet tile (minimum corner height strictly below sea level). No inventory item. The timer runs until thirst is 0 (up to 30 seconds from a full bar), or until you stop. Wet-tile water has no quality and does not change malnutrition.

Dropping dirt, sand, or peat of at least 20 kg dumps it into the nearest corner instead of leaving a ground pile: each 20 kg raises that corner by one height step (10 cm) and sets the corner material. Leftover mass stays in inventory. Smaller piles still drop on the ground.

---

## Server → client

### 100 `handshake_ok`

```
u16 protocol_version
```

### 101 `login_ok`

```
u64 player_id
f32 x
f32 y
f32 z
f32 yaw
```

### 102 `login_fail`

```
string reason
```

### 103 `zone_snapshot`

Header only. Terrain, walls, ground items, and trees arrive in `chunk_data`. `player_count` lists only players currently within local AOI of the logging-in player.

```
u16 width              # tiles
u16 height
u16 chunk_size
i32 water_height       # mean sea level in 10 cm steps (0 = 0.0 m); wet iff height < this
u16 player_count
# player_count times:
  u64 id
  f32 x
  f32 y
  f32 z
  f32 yaw
  string name
```

Water is not a per-corner channel. The client draws a flat surface at `water_height * 0.1` metres wherever terrain is strictly below it. Digs already send the new height in `corners_updated`; no extra water payload.

### 104 `player_joined`

Sent when another player enters local AOI (including at their login if nearby). Leaving AOI uses `player_left` without a disconnect.

```
u64 id
f32 x
f32 y
f32 z
f32 yaw
string name
```

### 105 `player_left`

Sent on disconnect or when that player leaves local AOI.

```
u64 id
```

### 106 `player_moved`

Sent only to clients that currently see that player (within local AOI).

```
u64 id
f32 x
f32 y
f32 z
f32 yaw
```

### 107 `corners_updated`

Dig deltas. Sent once to each subscriber of any chunk referencing the edited corner, including all shared seam chunks.

```
u16 count
# count times:
  u16 cx
  u16 cy
  i32 height             # 10 cm steps
  u8  material
```

### 108 `item_spawned`

Sent to subscribers of the item’s chunk.

```
u64 id
u16 type
u8  item_material      # 255 = none
u16 quality_x100
u8  damage             # 0–100
u32 weight_g
u16 tile_x
u16 tile_y
f32 ox
f32 oy
u8  flags              # bit 0: death spawn (play die clip). Drops and unearths are 0.
render_parts           # version 21; layout below
```

### 109 `item_removed`

Sent to subscribers of the item’s chunk (when used).

```
u64 id
```

### 110 `wall_placed`

Sent once to each subscriber of any chunk referencing the wall edge.

```
u8  kind
u16 x
u16 y
u16 item_type
u16 quality_x100
```

### 111 `inventory`

```
u8  selected           # 255 = none
u16 count
# count times:
  u64 id
  u16 type
  u8  item_material      # 255 = none
  u16 quality_x100
  u8  damage             # 0–100
  u32 weight_g
u32 carried_light_ms
u64 active_water_container # 0 = none
u64 active_water_item      # 0 = none; selected must be 255 when active
# optional heat trailer, when any row is warmer than 20 C; count times:
  f32 temperature_c
  u16 working_temperature_c # 0 for non-metals
```

The heat trailer is an additive extension to version 45; existing readers ignore
it and new readers treat its absence as ambient temperature (20 C). It contains
one entry for every item, in row order, and uses the latest settled server heat
snapshot. Working thresholds come from the same metal properties as crafting.
Inventory and container heat refresh with normal thermal settlement updates.

### 112 `skills`

```
u16 foraging_x100
u16 carpentry_x100
u16 digging_x100
u16 woodcutting_x100
u16 blacksmithing_x100
u16 masonry_x100
u16 farming_x100
u16 hunting_x100
u16 pottery_x100
u16 rope_making_x100
u16 mind_x100
u16 mining_x100
u16 prospecting_x100
u16 construction_x100
u16 paving_x100
u16 animal_husbandry_x100
u16 weaponry_x100
u16 defence_x100
u16 butchering_x100
u16 climbing_x100
u16 fishing_x100
u16 lawkeeper_x100
u16 weaving_x100
u16 gardening_x100
u16 clothmaking_x100
u16 leatherworking_x100
u16 strength_x100
u16 writing_x100
u16 lockpicking_x100
u16 goldsmithing_x100
```

### 113 `log`

```
string text
```

### 114 `error`

```
string text
```

### 115 `chat`

Delivered only to clients within local AOI of the speaker (including the speaker).

```
string name
string text
```

### 116 `context_menu`

```
u32 token
u8  count
# count times:
  u16 action_id
  u8  group            # 0 root, 1 Craft, 2 Create, 3 Build, 4 Pave, 5 Plant
  string label
```

Labels are shown as-is. `action_id` is what the client sends back in `context_act`. Grouping is the `group` byte, not an id range.

- `group` 0 rows sit on the root menu (Examine, Drop, Combine, Dig, and so on).
- `group` 1 rows go under a **Craft >** flyout: a tool working a material (product name and success chance, e.g. `Shaft  16%`), even if the target is too light to complete the recipe.
- `group` 2 rows go under a **Create >** flyout: joining two parts, neither of which is a tool (e.g. `Shovel  16%`).

**Eat/Drink** (action 10) starts a timed consume of an inventory food or drink. Hunger and thirst fall while the action runs; leftover mass stays on the item. **Drink** (action 11) is the same from a nearby wet tile until thirst is 0. A full hunger or thirst bar takes at most 30 seconds.

**Combine** (action 3) is instant. Activate one combinable item and right-click another of the same type and material; the activated item absorbs the target. Weight is the sum; quality and damage are mass-weighted averages. Rocks, dirt, sand, peat, and logs can be combined.

**Dig** (action 9) is offered when a shovel is activated and the nearest corner of the clicked tile still has soil above the rock layer. Dig takes 5 seconds at skill 1 / shovel QL 1, shortened by digging skill and shovel quality (reduced by damage), and lengthened when stamina is low. Stamina drains while digging (and while foraging, burying, crafting, or chopping). That nearest corner loses one 10 cm step, or snaps to the rock layer if less soil remains; grass becomes dirt; hitting rock converts the corner to rock. The player receives 20 kg of dirt, peat, sand, or clay matching what was dug. Dig and dump always affect that one nearest corner — they never skip to a different corner of the tile.

Craft recipes (crude knife activated):

- Shaft: 0.2 kg from a stick; leftover stick mass stays in inventory.
- Handle: 0.1 kg from a stick; leftover stick mass stays in inventory.
- Shovel head: 1.0 kg from a rock. Default forage rocks are 0.2 kg, so the chance still shows but the action fails until the rock is heavy enough.
- Hatchet head: 1.0 kg from a rock (same mass gate as a shovel head).

Create recipes (activate one part, right-click the other; both directions):

- Shovel: shovel head + shaft. Success consumes both parts; product weight is their sum and material comes from the head. Failure damages the targeted part (and wears the activated one) without producing a shovel.
- Hatchet: hatchet head + handle. Same rules; product weight is their sum.

Success chance depends on carpentry versus recipe difficulty and material quality (reduced by damage; create averages both parts). A craft failure also shaves some weight from the material. Each recipe takes 2 seconds.

### 117 `chunk_data`

```
u16 chunk_x
u16 chunk_y
u16 tile_w
u16 tile_h
# (tile_w+1)*(tile_h+1) corners:
  i32 height             # 10 cm steps
  u8  material
u8 fishing_habitat[256] # fixed 32×32 tiles; four 2-bit values per byte, low bits first
                       # 0 unclassified, 1 river, 2 lake, 3 sea; pad partial chunks with zero
u16 wall_count
# wall_count times:
  u8  kind
  u16 x
  u16 y
  u16 item_type
  u16 quality_x100
u16 item_count
# item_count times:
  u64 id
  u16 type
  u8  item_material      # 255 = none
  u16 quality_x100
  u8  damage             # 0–100
  u32 weight_g
  u16 tile_x
  u16 tile_y
  f32 ox               # [0, 1)
  f32 oy
u16 tree_count
# tree_count times:
  u64 id
  u8  type               # 0 pine
  u8  stage              # 0 sprout … 3 mature
  u16 tile_x
  u16 tile_y
  f32 ox                 # [0, 1)
  f32 oy
  u8  yaw                # 0…255 → radians yaw * 2π / 256
  u8  scale              # 128 = 1.0
```

Walls on a chunk seam are included in every chunk that shares that edge. Live deltas (`corners_updated`, `item_spawned`, `item_removed`, `wall_placed`, `tree_spawned`, `tree_updated`, `tree_removed`) use chunk subscriptions, deduplicating clients that subscribe to multiple referencing chunks.

### 118 `chunk_unload`

```
u16 chunk_x
u16 chunk_y
```

Drop that chunk's terrain mesh, and walls/items/trees that are not still covered by another loaded chunk.

### 119 `action_started`

Sent when the server accepts a timed action. Duration is defined on the server for that action. Instant actions (duration 0) skip this message.

```
u16 action_id
u32 duration_ms
string label
```

### 120 `action_done`

Sent when a timed action finishes, fails, or is stopped after `action_started`. Status `0` succeeded, `1` failed or stopped. Result `log` / `inventory` / `skills` / `error` / `player_condition` messages follow.

```
u16 action_id
u8  status             # 0 ok, 1 failed
```

### 121 `distant_terrain`

Coarse height/material lattice of the whole map. Sent once after the nearby initial chunks. Not updated when players dig or dump; a relog samples the current lattice. Visual backdrop only — not used for collision, picking, or AOI.

Sample `(i, j)` is at world corner `(min(i * stride, width), min(j * stride, height))`, so the last column and row sit on the map edge when width or height is not a multiple of stride. Dense array is row-major: `j` from `0` to `samples_y-1`, inner `i` from `0` to `samples_x-1`.

```
u16 stride              # tiles between samples (16)
u16 samples_x
u16 samples_y
# samples_x * samples_y corners:
  i32 height             # 10 cm steps
  u8  material
# samples_x * samples_y occupancy (same row-major lattice):
  u8  tree_count         # trees whose tile falls in that stride cell, clamped to 255
```

On a 512×512 map, stride 16 is 33×33 corners (~5.4 KB) plus 33×33 occupancy bytes. Sample `(i, j)` occupancy covers tiles `[i*stride, next_i) × [j*stride, next_j)` with the last column/row clamped to the map edge. The client punches a hole under currently loaded chunks so nearby detail is not z-fought, and morphs the ring of coarse faces that share an edge with that hole onto the loaded boundary heights. Occupancy is sampled at join from the live tree table and is not used for picking or AOI.

### 122 `climate`

Global clock plus localized weather. Sent after `zone_snapshot` at join, then about every 5 s to every online session. Time of day is the same for the whole map. Weather is a handful of moving fronts; the client samples them at the camera and draws sky, fog, and rain locally. v1 is visual — it does not change movement, forage, or visibility rules.

`time_of_day_ms` is milliseconds into the current day at send time (`0` = midnight, `day_length_ms/2` = noon). Default day length is 6 real hours (4 game days per real day). The client advances the clock and front positions using `vx`/`vy` until the next `climate`.

The calendar is global and derived from the same clock. Day 0 is 2025-01-01 UTC. A month is **24 game days** (one lunar cycle): the moon is new on the 1st and full on the 13th. A year is **8 months** (Thaw, Seed, Highsun, Harvest, Ember, Frost, Deep, Turning). `calendar_day` is 0-based game days since that epoch; the client may increment it locally when its interpolated clock crosses midnight.

```
u32 time_of_day_ms      # [0, day_length_ms)
u32 day_length_ms
u32 calendar_day        # 0-based game days since 2025-01-01 UTC
u8  system_count        # 0–16
# system_count times:
  u8  kind              # 1 rain, 2 fog, 3 wind
  u8  intensity         # 1–255 (light drizzle / haze / breeze up to whiteout / gale)
  f32 x                 # tile units, center
  f32 y
  f32 radius            # tiles
  f32 vx                # tiles per second
  f32 vy
```

A point is inside a front with a smooth falloff toward the radius. Rain also adds fog and a little wind. Clear weather is the absence of covering fronts, not a kind; the client still draws a mild atmospheric haze. Intensity is not linear on the client: low values are weather, 255 is much thicker than a moderate cell.

### 123 `tree_spawned`

A tree was created in a subscribed chunk. Existing trees arrive with `chunk_data` when streaming into range. Same layout as one `chunk_data` tree record.

```
u64 id
u8  type
u8  stage
u16 tile_x
u16 tile_y
f32 ox
f32 oy
u8  yaw
u8  scale
```

### 124 `tree_updated`

Stage or pose changed. Same layout as `tree_spawned`.

### 125 `tree_removed`

```
u64 id
```

### 126 `player_condition`

Owner only. Current values; no rates or modifiers. Sent after `skills` at join, after eat/drink/strenuous actions/death/debug, when stamina crosses between 0 and nonzero, on a ~400 ms per-player follow-up while recovering stamina, wounds, or wetness, or eating/drinking, and about once a second while that player is otherwise idle (so the HUD does not jump after AFK).

```
f32 stamina            # 0 exhausted … 100 full
f32 hunger             # 0 satiated … 100 extremely hungry
f32 thirst
f32 malnutrition
f32 temperature        # 0 cold … 50 comfortable … 100 overheating
# 10 body parts, fixed order:
# head, torso, left_arm, right_arm, left_hand, right_hand,
# left_leg, right_leg, left_foot, right_foot
# each part:
u8  wound_count
# wound_count times:
u8  type               # 0 scratch, 1 bite, 2 wound, 3 water
f32 damage             # 0 none …; that wound's remaining severity
```

Wounds on the same part are separate entries and do not merge. A part is disabled when the sum of its wounds is greater than 50. Hunger, thirst, malnutrition, and temperature never damage or kill. Total damage is the sum of every wound; total ≥ 100 is death (handled as `player_died`, followed by `player_respawned` after confirmation).

Hunger rises on a background drain, faster while stamina is blocked or recovering, and faster still as malnutrition rises. At malnutrition 50, standing idle takes about two hours to fill hunger; constantly using or regenerating stamina takes about 30 minutes. Malnutrition 0 doubles those times; 100 halves them. Stamina regenerates only while standing still.

Thirst uses the same idle / stamina split, scaled by temperature instead of malnutrition. At temperature 50 those times match hunger (2 h idle / 30 min active); 0 doubles them, 100 halves them. Temperature sits at 50 at rest and rises toward a higher target while stamina is in use, then eases back. Air temperature from time of day and local weather (rain, wind, fog) is the rest target; the body follows it over about 12 seconds. Swimming (water at least ~1 m / abdominal depth) drains stamina at about 4 points/s and blocks regen; the temperature target while immersed is cold water (~22) rather than air plus activity. After leaving, wetness dries over about 90 s and cools evaporatively (not sent on the wire). At 0 stamina while still swimming, `water` damage accumulates on the torso (~8/s) until death.

### 127 `player_respawned`

Owner only. Pose after death. A `player_condition` snapshot follows (damage cleared, stamina full). Inventory is emptied onto a ground `corpse`. Other nearby clients see `player_moved` and `item_spawned`.

```
f32 x
f32 y
f32 z
f32 yaw
```

### 128 `container`

Owner only. Contents of an opened container, including fluid contents of pens and bottles. Container rows append exact fluid volume to the inventory item layout.

```
u64 container_id
string label
u16 count
# count times:
  u64 id
  u16 type
  u8  item_material
  u16 quality_x100
  u8  damage
  u32 weight_g
  u32 fluid_microlitres       # zero for solid items; authoritative quantity for water/ink
# optional heat trailer, same layout and row order as inventory (111):
# count times:
  f32 temperature_c
  u16 working_temperature_c
```

Inventory and container lists show a small circle only above ambient temperature:
grey through yellow (510 C) to red (1000 C and above). A light outline indicates
metal at or above its working threshold. Hovering shows the temperature and
whether it is hot enough to work; other crafting requirements still apply.

Ink content rows use presentation-only ID 0; they are not independently owned entities.
Pour commands identify the source container, never this synthetic row ID.

### 129 `container_closed`

Owner only. That container is no longer open (out of range, buried, destroyed, or picked up).

```
u64 container_id
```

---

## Sequence

1. Client connects TCP and sends `handshake`.
2. Server replies `handshake_ok` (or closes).
3. Client sends `login`.
4. On success: `login_ok`, `zone_snapshot` (nearby players only), `climate`, `inventory`, `skills`, `player_condition`. Nearby `chunk_data` follows in distance order, interleaved across joining players; the login-only `distant_terrain` follows those chunks. Clients must accept authoritative deltas interleaved with streaming. Other players within local AOI receive `player_joined`.
5. Walking loads/unloads chunks and refreshes player AOI (`player_joined` / `player_left` / `player_moved`). Chat goes to clients within 25 tiles; digs, drops, wall places and tree deltas go to affected chunk subscribers. Disconnect sends `player_left` to those who could see the player. The distant backdrop is not resent. `climate` is resent on a timer to every session.

### 130 `input_ack`

```
u32 sequence
f32 x, y, z, yaw
```

Owner-only authoritative pose after applying the latest input on the simulation
cadence. Duplicate/stale input sequences are ignored. Acknowledgements may skip
coalesced inputs. A new connection restarts the input sequence namespace.

### 131 `probe_reply`

```
u64 nonce
```

Matches an authenticated queue probe. Measures client-to-authority round-trip
latency independently of movement acknowledgements; it is not pure server time.

### 132 — pose_batch (server → client, version 19)

```
u16 count              # 1–256
repeat count:
  u64 entity_id
  f32 x
  f32 y
  f32 z
  f32 yaw
```

Rows have the same authoritative pose meaning as message 106. Sessions retain
one replaceable pose per entity and combine consecutive poses only when draining
output. Reliable lifecycle events stay ordered before subsequent poses; batches
never cross a removal/respawn event. Input acknowledgement 130 remains separate
and takes priority over replaceable poses within its output lane. One batch is
at most 6,152 bytes including framing. Clients accept both 106 and 132.

### 14 — durable command (client → server, version 20)

```
u8  command_id[16]     # random identity, retained unchanged for retries
u64 expected_revision  # latest message 133/134 revision; 0 bypasses the check
u16 inner_message_id
u8  inner_payload[]    # at most 8250 bytes including the inner ID (v41 documents)
```

Forage, crafting, dropping, placement, digging, selection and mutating context
acts must use this envelope. Movement, chat, probes, context queries, examine and
stop remain independent. The server hashes the exact translated request and
expected revision. Reusing an ID with different content is rejected. Terminal
results replay without executing gameplay again. Timed actions retain the ID
through reservation, completion, consumption and cancellation. Pending commands
from an earlier runtime are reported interrupted; they are never started again.

The client retains at most 32 durable commands in memory, waits for each admission acknowledgement before sending the next request,
and preserves its exact envelope through socket closure. It replays only after
receiving the world scope and current revision on a successful login. Commands
waiting behind it take the latest revision when first sent. A changed endpoint,
account, world UUID or world generation clears the queue. Process termination
loses this in-memory queue; there is no automatic new-ID replay after restart.

Within the same joined player life, the server may admit an older revision
across committed item-aging saves that only changed damage and decay timestamps.
It revalidates the action against current state and claims against the current
durable revision. Structural inventory changes, selection, mass, types and skills
still invalidate old input. The original revision remains part of the request
hash for exact reconnect replay. Clients must not let an older revision push or
acknowledgement overwrite a newer revision within the current login scope.

### 133 — command revision (server → client)

```
u64 player_entity_revision
```

Sent after the world scope on login. This revisions inventory and economic
state; movement sequences and ordinary physiology use separate schedules.

### 134 — command result (server → client)

```
u8  command_id[16]
u8  status             # 0 pending, 1 completed, 2 failed/rejected, 3 interrupted
u64 player_entity_revision
```

Pending is not terminal, but releases the next request for server admission. The
client retains accepted identities until terminal results arrive, including results
received out of order. Stop discards requests not yet sent for admission. Claimed
commands finish in the durable journal; successful economic completion commits
with its result. Admission, stale-revision and changed-content rejections do not
execute gameplay. A lost reply can be retried with the same ID and envelope.

### 135 — command world scope (server → client)

```
string world_uuid
u64 world_generation
```

Login sends 135 then 133 before condition/inventory and streamed terrain. Runtime
restart preserves this scope; explicit world replacement changes it.

### 136 — distant terrain page (server → client)

```
u64 revision
u16 stride
u16 samples_x
u16 samples_y
u32 offset             # row-major, a multiple of 1024
u16 count              # min(1024, samples_x * samples_y - offset)
repeat count:
  i32 height
  u8  material
u8 tree_occupancy[count]
```

The stride-16 overview includes both world endpoints. At most 1,048,576 sample
points are admitted. Each page has its own revision; the client rejects older or
duplicate pages and publishes a new overview only after all pages arrive.
Pages can span coarse-grid rows. A full page is 6,170 bytes including framing.

### 137 — chunk begin (server → client)

```
u64 stream_epoch
u8  chunk_payload[]    # message 117 payload, with zero walls/items/trees
```

Epochs increase for each snapshot begun by the world. The client replaces this
chunk's prior terrain/object snapshot, admitting it only within its resident
page budget. The server queues terrain before the chunk's object pages.

### 138 — chunk object page (server → client)

```
u64 stream_epoch
u32 offset             # number of preceding objects in this snapshot
u8  last               # 0 or 1
u16 chunk_x
u16 chunk_y
u16 wall_count
wall walls[wall_count]
u16 item_count
item items[item_count]
u16 tree_count
tree trees[tree_count]
```

Object records use the message 117 layouts. The three counts sum to at most 64;
a final empty page is valid. The client accepts only the active epoch and exact
next offset, stops after `last`, and rejects pages after unload or replacement.
At most 8,192 objects are accepted per snapshot, including shared wall seams.

TCP joins publish identity and player state before preparing terrain. Each world
continuation prepares one terrain, object or distant page for one session and
rotates between sessions. At most 81 chunk descriptors are retained per player.
Object cursors hold coordinates/revision/offset, not copied object snapshots.
A changed object chunk revision restarts the snapshot with a new epoch. Movement
replaces obsolete descriptors; disconnect removes them. Chunk begin/unload also
cancel obsolete frames still in the bounded outbox. Reliable lifecycle events
and streamed pages retain one ordered lane. Messages 117 and 121 remain decoded
for fixtures and local rendering tests; live TCP streaming uses 136–138.

## Version 21: server-defined expansion presentation

Action IDs are little-endian `u16` in context_act (12), context_menu (116),
action_started (119), and action_done (120), including durable command envelopes.
All ordinary ground-item records append render_parts after ox/oy; item_spawned
appends it after flags. Inventory records remain unchanged. Legacy items append
zero render parts. Labels include server-calculated chance and duration; clients
must not calculate eligibility, outcome, progress, temperature, growth or damage.

```
u16 part_count         # at most 1536; each part is 48 bytes
# part_count times:
  u16 model_type
  f32 x, y, z          # local metres relative to root item; y is height
  f32 scale_x, scale_y, scale_z
  f32 yaw
  f32 red, green, blue
  u8 target_kind       # 1 tile, 2 edge, 4 owning ground item
  u16 target_x, target_y
  u8 target_edge       # 0 horizontal, 1 vertical
```

For wall, fence, doorway and gate models (73–85), `scale_y` is a reveal fraction:
render the full-height model below that fraction of its height, without scaling
its features. Felled trees (type 22) also send a render part carrying their source tree scale
and heading; geometry is derived locally from the pine asset.
Other model types retain ordinary scaling. House wall and doorway
models are 2.8 m tall; roof sections start at 2.8 m.

The server sends plan markers, boundary frames, partial/completed construction,
roof sections, crop stages, heat and damage tints as descriptors. Picking maps to
the server-supplied target. A multi-tile plan remains one durable entity and can
appear in object pages for every intersecting chunk; clients deduplicate by ID.
Examine text reports temperatures, fuel, crop condition and construction totals.

### 139 `wall_removed`

Removes a migrated legacy wall from every subscriber of its edge. New building
sections use their owning item updates instead.

```
u8 kind                # 0 horizontal, 1 vertical
u16 x, y
```

See [expansion recipes](../docs/expansion-recipes.md) and
[gameplay and architecture](../docs/crafting-building-farming.md).


## Version 22: Mind and action queues

Version 22 appends Mind to message 112 and introduces message 140. Client and
server must upgrade together. Existing stored players default to Mind 1.0.

### 140 `action_queue`

```
u8 waiting_count
u8 waiting_capacity
```

Owner only. The server determines capacity from its stored Mind skill:
`min(10, max(1, 1 + floor(9 * mind / 100)))`. These are waiting slots in addition
to the action currently running. The server sends counts at join, enqueue,
dequeue, cancellation and committed skill updates. The client displays these
values and sends ordinary action requests; it cannot choose a capacity.

Admission retains the original durable command identity, request and activated
item identity. A queued command remains pending (command status 0). FIFO
execution rechecks the selected item and normal action requirements against
current world state. Invalid requests fail and the next queued request proceeds.
Storage commits finish before the next request runs. Stop (action 0) clears
waiting requests and stops the active action. Death, logout and region handoff
interrupt the queue; waiting work is not resumed after reconnect.

Stationary turns send movement intent with zero forward/strafe at the normal input cadence. Terrain commits and replica loads publish updated surface Z to affected players even while idle. Edge hover labels and Examine text use “tile edge” without cardinal orientation.


## Version 24: underground mining

Build the client and server together. Surface object/player data defaults to floor
identity zero; existing worlds retain terrain, inventory, buildings and players.
SQL migration 015 records each world's geology seed/version and immutable bedrock.
See [mining](../docs/mining.md) for gameplay and activation.

Context target kind **10** identifies a mine section: the existing `u64 id` is its
entity identity and `u8 edge` is the face (0 north, 1 east, 2 south, 3 west,
4 floor/support). Actions 700–708 are Open mine, Mine forward, Mine upward, Mine
downward, surface Prospect, Install support, Repair support, Remove support and
Clear rubble. Actions 710–716 search for iron, copper, tin, silver, gold, lead and
limestone respectively. Ordinary item ID 145 is the fixed mine section.

Every ground-item render descriptor now starts with this prefix, before the
version 21 `u16 part_count`. It applies to spawned items and every object-page
record, including legacy items with no render parts.

```
u64 mine_cell            # 0 surface; otherwise owning floor/section identity
f32 floor_z              # object ground elevation in metres
u32 light_remaining_ms   # 0 unlit; remaining fuel, counted down locally
u8 has_mine              # 0 ordinary item; 1 followed by the 22-byte geometry:
  f32 entry_floor
  f32 rise               # -1, 0, +1 metre across the 4m tile
  u8 direction           # 0 north, 1 east, 2 south, 3 west
  u8 status              # 0 solid excavation, 1 open, 2 rubble
  u8 open_faces          # bit per direction, connected passage
  u8 flags               # entrance=1, support=2, worn=4, collapse warning=8
  u16 mineral            # item type ID of this section's exposed material
  u16 face_mineral[4]     # exposed adjoining faces only
u16 part_count           # existing version 21 render parts follow
```

The inventory message appends `u32 carried_light_remaining_ms` after its item
records. A carried lit candle illuminates the player's floor while another tool
is selected. Skills append Mining and Prospecting, each encoded as the existing
`u16 skill_times_10`, for 13 skills / 26 bytes total. Player movement continues to
carry server-resolved world elevation; durable player checkpoints retain floor
identity separately.

Mine geometry is revisioned through the existing durable object updates and chunk
stream. No undiscovered cells, seed, vein coordinates, exact reserves or quality
ceilings are sent. Exposed-face examination uses reserve/quality bands;
prospecting returns a textual bearing, distance/depth band and skill-limited
quality estimate. Item quality itself remains visible as before.

## Animals (protocol 27)

Live animals use durable entity kind 5 and target kind 11 (the existing target
coordinates plus `u64 id`). They travel in bounded object pages/item-spawn frames
using the existing public render descriptor; genomes are never serialized.
Types 146–153 are wolf/wolf carcass, bear/bear carcass, horse/horse carcass,
dog/dog carcass; 154 is an animal feeder. Existing deer/rabbit type IDs stay unchanged.
Actions 740 feed/tame, 741 follow, 742 stay, and 743 attack use context actions.
Examine opens the animal panel. Feed and attack are timed and revalidate on completion.

### 15 `animal_command` (client → server)

Must be wrapped in the existing durable command envelope.

```
u8 operation          # 1 rename, 2 breed
u64 animal_id
u64 mate_id            # 0 for rename
string name           # 1–48 printable ASCII for rename; empty for breed
```

### 141 `animal_info` (server → client)

Only sent in response to a nearby player's Examine action. The server provides
descriptions filtered by the inspecting player's Animal Husbandry skill and checks
ownership/readiness again for commands. See `docs/animals.md` for information
unlocks. Below skill 20, mate candidates are not filtered by readiness.

```
u64 animal_id
u8 owner_controls
string description
u8 mate_count         # at most 32
repeat mate_count:
  u64 mate_id
  string label
```


## Automatic combat (protocol 30)

Client **16 — combat intent**: `u8 operation, u32 sequence, u64 target/item`.
Operations: 0 stop attacking, 1 target animal or player, 6 resume attacks, 7 equip right
hand, 8 equip left hand. Operations 2–5 are retired and rejected.
Item 0 unequips that hand. Either hand accepts any intact, directly carried item.
Moving an item between hands clears its previous hand; replacing an item leaves
the previous item in inventory. Only right-hand weapons attack and left-hand
shields provide shield protection; holding other items grants no combat bonus.
Operations 7/8 require the existing message-14 durable
command envelope. Other operations use session-local wrapping u32 sequence fencing;
movement and combat intents continue while a durable request is pending.

Server **142 — combat snapshot/phase**: `u8 actor_kind, u64 actor, u64 life,
u32 attack_sequence, u64 target, u8 phase, u8 stance, u32 remaining_ms,
u64 main_hand, u64 off_hand`. Actor kind: 0 player, 1 animal. Life is the player
combat-life fence, preserved across region handoff; animals use unique IDs and 0.
Phases: 0 idle, 1 ready/admitting, 2 wind-up, 3 recovery/resolving, 4 threatening,
5 chasing, 6 searching, 7 returning. Stance is always 0 (automatic attack); 1/2 are reserved legacy values.
Remaining time is measured when the owner creates the snapshot. Clients animate
from receipt and apply later authoritative changes; they never report hits.

Server **143 — committed outcome**: `u64 attacker, u32 attack_sequence, u64 target,
f32 damage, u8 guard_broken`. Hits carry the attacker's scheduled sequence.
These reliable outcomes follow durable storage and retain FIFO
ordering with lifecycle events. A target that dies is removed/respawned through the
existing lifecycle messages.

Items 155/156 are wooden spear/shield; crafting actions 317/318 create them.
The client maps context-menu action 743 (Attack), including repeat action, to
message 16 operation 1 with a fresh combat sequence. It does not enqueue an
inventory command or depend on its revision. The server retains action 743 for
legacy callers; it no longer performs timed-action damage. PvP uses the same wire messages and
requires no additional protocol version or SQL migration. Player targets retain
their current combat-life identity on the server; respawn ends existing attacks.
See [combat implementation and qualification](../docs/combat.md) in the docs directory.

Protocol 30 appends Weaponry and Defence to message 112 (18 u16 skill values).
Combat descriptions use reliable message 113 (log), including body part, miss,
damage, automatic blocks and deaths. Message 143 with zero damage is a miss; its
legacy guard_broken byte indicates that stamina limited automatic protection.

## Butchering skill (protocol 31)

Protocol 31 appends Butchering to message 112 (19 u16 skill values). Existing
characters default to 1.0. Client and server must both use protocol 31;
older handshakes are rejected. Other message layouts are unchanged.


## Terrain locomotion (protocol 32)

Message 112 appends Climbing after Butchering: 20 `u16 skill_times_100` values,
40 payload bytes. Existing characters start at 1.0. See [terrain movement](../docs/locomotion.md)
for thresholds, stamina, progression, fall damage, and lifecycle behavior.

### 144 `locomotion`

Owner only: `u8 mode`, followed by six `f32` values: normal walking speed (m/s),
uphill slowdown angle (degrees), climbing entry angle, climbing exit angle,
climbing surface speed (m/s), and exhausted walking speed (m/s).
Modes are 0 walking, 1 climbing, and 2 falling. Sent on login, handoff, respawn,
and movement-mode changes. The client selects the walking speed from current
stamina and predicts slopes from resident terrain. Existing moved/acknowledgement
messages carry authoritative Z; falling presentation must not ground that Z to
terrain. Remote poses already carry Z and use their existing interpolation.

Input expiry and zero-input packets stop voluntary movement, but climbing
stamina and falling continue on the regional motion clock. Diagonal input is
normalized. Physiology updates do not independently regenerate stamina during
climbing/falling or apply drowning damage to airborne players above water.

## Fishing additions (version 33)

Item IDs 157–168: metal hook, fishing rod, worms, trout, perch, eel, pike, carp,
mackerel, bass, cod and cooked fish. Craft actions 319/320 create hooks/rods;
tile actions 750/751 fish/gather worms. Use existing durable commands and action
queue messages. No fish entity or movement messages are introduced. Object-only
pages (138) carry no habitat payload; 137 carries it through the chunk format.


## Kingdoms (protocol 35)

Client **17 — civic command**: `u8 operation, u64 target, u64 argument, string text`.
Text is at most 192 bytes; names are valid UTF-8, at most 48 bytes, without control
characters. All mutations use the existing durable command envelope and actor
revision. Operations 0 (refresh) and 24 (inspect/refresh) are read-only.

Operations are: 1 found settlement (target inventory settlement writ, argument square side 10–128 tiles, text name); 2 place tower foundation; 3 place market foundation; 4 place mint foundation;
5 request membership (target settlement); 6 accept applicant (target player);
7 leave settlement; 8 declare outlaw (argument 0 self / 1 settlement);
9 affiliate (target kingdom); 10 begin departure notice; 11 announce tax
(target kingdom, argument percent); 12 rename (target kingdom, text name);
13 mint (target mint, argument coin count); 14 list goods (target market,
argument inventory item, text integer price); 15 purchase (target market,
argument stock item); 16 collect sale proceeds; 17 collect treasury parcel;
18 grant funds (target market, argument recipient settlement);
19 open court (target subject, argument case type 0–4, text proposal);
20 vote (target case, argument 0 oppose / 1 support); 22 repair own settlement civic structure;
25 collect royal income; 26 deposit treasury parcel (target market, argument
inventory item); 27 publish announcement; 28 set banner (target kingdom,
argument RGB colour, text emblem); 29 enable/disable guard service (target own
settlement, argument 1/0); 30 buy guard time (target local market, argument slot
1–10, text whole days 1–30); 31 contribute construction materials (target structure,
argument inventory material ID, text positive kilograms); 32 rebuild marker (target
settlement); 33 choose guard post while garrison is empty (target controlled refuge,
or 0 for original marker); 34 buy settlement writ (target nearby settlement trader;
price fixed at one spendable silver coin). Operations 21 and 23 are reserved and rejected:
there is no siege scheduling or defence-window operation.

Server **145 — civic state**: `string summary, u16 count`, then up to 256 rows:
`u8 kind, u64 id, u64 parent, f32 x, f32 y, f32 radius, u8 flags, string label,
string detail, f32 quality, u8 capacity, u8 guards_home, u8 guards_deployed,
u8 guards_incoming, u64 alarm_until_ms, u64 paid_until_ms, u64 guard_id`.
Defence fields default to zero where inapplicable. Coordinates and radius are in tiles. Record identity is the
**pair (kind, id)**. Flags: 0 lawful/active, 1 outlaw, 2 inactive. Kinds:
1 settlement, 2 tower, 3 kingdom, 4 person, 5 court, 7 market, 8 mint, 9 listing;
10 refuge, 11 deployment, 12 paid guard slot; 6 is reserved. Guard slots use IDs
1–10 and parent settlement ID, and are emitted only for the viewer's settlement.
Current responses include at most 176 civic records, 64 listings and 10 slots.

Items 169–175 are settlement marker, watchtower, market stall, mint, silver coin,
guard, and guard corpse. Guards use persistent animal species tag 6 but never
participate in ambient habitat spawning or husbandry.

### Settlement writs

Item type 176 is a settlement writ (0.1 kg, no decay); it has no crafting recipe.
Item type 177 is the starting-town settlement trader. World context action 762
buys a writ using civic operation 34. Inventory context
actions 760 (Use settlement writ) and 761 (Manage) open client UI; placement
is sent as civic operation 1. A bound writ offers Manage and cannot be reused. Civic refresh operation 0
accepts an inventory writ ID as target to include and prioritize its linked
settlement even when the holder belongs to another settlement. Writs are ordinary
transferable items; dropping, storing or stealing them preserves their link.
The free claim is 10×10. The server charges `side * side - 100` spendable silver
coins and atomically binds the retained writ to the new settlement. No founding
building materials or active tool are required. Existing record radii are retained.

Settlement markers (type 169, displayed as settlement tokens) are silver-coin
containers. Container command 22 deposits a dragged coin stack and stamps its
server deposit time; Open uses the existing context action. Action 401 is retired. The civic
worker consumes one coin per 30 real-world days, with a seven-day grace period,
in the same transaction as the renewal date. First founding and legacy adoption
start a fresh 30-day period. Expired settlements release claims and membership;
late deposits cannot revive a dissolved settlement. No protocol layout changes
or database migration are required. Recipe action 321 is unused.

## Death confirmation (protocol 36)

### 146 `player_died` (server → client)

No payload. Owner only. Show a modal titled “You died” with an OK button and
stop gameplay input. The player remains at the death location, with actions,
combat and movement blocked, until confirmation. Login resends this message
when a saved player is awaiting respawn.

### 18 `respawn` (client → server)

No payload. Sent when the player clicks OK. Only a dead player awaiting respawn
can act on it; repeated or unsolicited requests do nothing. The server selects
the existing default spawn and commits the corpse, inventory transfer and
respawn atomically. Storage failures retry using the existing recovery path.
Message 127 `player_respawned` closes the modal and applies the spawn position.
There is no spawn selection yet. Disconnecting before completion preserves the
pending choice for the next login.


## Boats (protocol 37)

### 147 `vessel_state` (server → client)

Fields, in order: `u64 id`, `u16 item_type` (187–191), `f32 x_metres`,
`f32 y_metres`, `f32 yaw_radians`, `f32 speed_metres_per_second`,
`f32 throttle`, `u8 flags`, `u8 damage`, `u64 helm_player`, `u8 passenger_count`.
Each passenger is `u64 player_id`, then `f32 local_x`, `f32 local_y`, `f32 local_z`
in metres. The tail is `f32 wind_x`, `f32 wind_y`, `f32 cargo_kg`,
`f32 capacity_kg`, `u8 passenger_capacity`, `u8 animal_count`, `u8 animal_capacity`.
Flags: bit 0 anchored, bit 1 rowing mode, bit 2 launched. Helm zero means vacant.
The packet is coalesced per vessel and contains the transform and passenger local
poses together. It is sent every 100 ms while moving or carrying an online passenger, and every
second while unoccupied and idle.

Normal object snapshots carry the persistent vessel and render parts for attached
animals/deck objects. Normal player lifecycle and appearance packets remain in
use. A player's absence from the latest vessel membership restores world-space
movement. Local poses use positive Y toward the bow, Z upward; world Y maps to
negative render Z. Cargo and animal location resolve through the vessel root.

Helm controls reuse the existing sequenced movement intents: forward changes
throttle and strafe steers. Look yaw is independent. Inputs older than 250 ms
supply no further throttle/steering changes; disconnect stops and anchors the ship.

### 148 `vessel_preview` (server → client)

`u16 confirm_action` (800–804), `u64 target_inventory_item`, `u16 vessel_type`,
`f32 x_metres`, `f32 y_metres`, `f32 yaw_radians`.
Preview requests use context actions 850–854 against the other selected log
component. Confirmation uses the returned action against the same target. The
server retains a 60-second preview and revalidates placement and materials before
consumption. Client-only preview geometry uses synthetic item ID zero.

### 149 `vessel_construction` (legacy, reserved)

`u64 vessel_id`, `u8 launched` (0/1), then the ordinary length-prefixed UTF-8
string containing stages and completed/remaining material contributions.

The server no longer emits this panel packet; Examine reports remaining
materials. The final construction contribution automatically completes the ship.

Context actions 805/807 continue construction and repair. 806 (launch),
808 (progress panel) and 818 (jump overboard) are retired. 810 boards at the
helm when vacant; 811 disembarks to shore or water. 812–817 and 819 control
helm, anchoring, propulsion and rowing;
820–825 open holds, 826–831 load holds, 832/833 open/load feed,
834/835 load/unload an owned animal, and 840 opens deck cargo/animals.
These retain the existing durable context-action command and repeat/queue path.


## Visible equipment and carrying (protocol 40)

All item type fields, including nested inventory/container rows, dropped items,
render parts, mine mineral IDs and vessel models are little-endian u16. Tree,
animal, material, wound, command and location kinds remain u8. IDs 0–241 retain
their meanings; wearables occupy 242–291 and production items 292–304.

Combat command 16 gains durable operations 9–18 in this order: head, torso,
left arm, right arm, left hand, right hand, left leg, right leg, left foot,
right foot. Target is the carried item identity, or zero to unequip. Operations
7/8 still address held hands independently. All operations 7–18 use the existing
message-14 operation identity, commit receipt and duplicate handling. Moving an
item clears its previous slot atomically. Each wearable accepts only its matching
slot. Inventory remains the authoritative item store; equipped identities are
references and must not be displayed or weighed twice.

### 150 `equipment` (server → client)

`u64 actor`, `u64 life`, `u64 appearance_revision`, followed by exactly ten rows
in the body-part order above. Each row is `u64 item_id`, `u16 item_type`,
`u8 material`, `u16 quality_x100`, `u8 damage`. An empty row is identity zero,
type 65535, material 255, quality zero and damage zero. The base is 164 bytes;
version 46 appends the accessory list described below.
These public snapshots contain only worn rendering information. Accept a newer
life, or a strictly newer revision within the same life. Resend on visibility
entry, committed equipment/condition changes, reconnect and region transfer.

### 151 `burden` (server → owner)

Four f32 values: `load_kg`, `full_speed_kg`, `immobile_kg`, `speed_factor`.
Speed factor is in [0,1]; maximum exceeds the full-speed limit. The server
publishes these values after inventory/Strength commits. Locomotion 144 supplies
already-scaled walking, exhausted and climbing speeds, including zero at overload.
The skills message now contains 27 u16 values (54 bytes); the final three are
Clothmaking, Leatherworking and Strength. Missing saved skills initialise at 1.

Recipes 1000–1009 produce materials/stations/mirrors; 1020–1069 produce worn
pieces. Context actions 1100–1104 gather bark, start tanning, collect a batch,
start drying and rotate a mirror. Batch quality, inputs, outcome seed and due
time persist in the station; collection consumes that batch in the same commit
that creates its output. Mirror orientation is included in its normal render part.


## Version 41: written documents and player trading

See [gameplay and persistence](../docs/written-documents.md). Writing is appended
as skill 28; message 112 has 28 u16 values (56 bytes). Existing skill/item IDs do
not change. The following commands are versioned by the coordinated handshake.

### 19 `document_command` (client → server)

```
u8 operation
u64 target_id
u64 auxiliary_id_or_page_or_count
string text                    # at most 8192 UTF-8 bytes
```

Operations: 0 read a page; 1 append text using the auxiliary pen; 2 sign a coin
promise (`copper,silver,gold`); 3 sign an item promise (`sample_id,min_ql,kg`);
4 refill target pen from auxiliary bottle; 5 append auxiliary loose paper to
target unfinished binding (version 42); 6 forge target contract onto auxiliary blank paper using the activated pen;
7 reserved (rejected: burn documents in a heat source); 8 make pulp using target water/container and auxiliary
fibre; 9 make ink using target charcoal and auxiliary water/container, filling
an empty carried bottle; 10 print target source at auxiliary
press onto the blank sheet ID in text; 11/12 preview operations 2/3; 13 begin a
whole-book print at auxiliary press; 14 process the next page of target press;
15 inspect print progress; 16 split auxiliary count from target coin stack;
17 hand-copy target document onto auxiliary blank paper (text is the page number,
default 1); 18 seal target book binding. Operation 17 on a contract follows the
existing forgery path. Whole-book printing (13) consumes an empty crafted binding.

Mutations 1–10, 13, 14 and 16–18 use the existing message-14 durable envelope.
The inner envelope bound is raised to 8250 bytes to accommodate a full page;
individual non-document command limits remain unchanged. Reads and previews do
not claim durable operations. The server authorizes possession, reachable storage
or membership of the current trade, then returns only permitted text.

### 20 `trade_command` (client → server)

```
u8 operation
u64 trade_id_or_peer_id
u32 offer_revision
u64 item_id
u32 coin_quantity             # zero means whole stack
```

Operations: 0 open with peer; 1 add/replace offer; 2 remove; 3 finalize;
4 accept; 5 cancel. Accept uses the durable envelope. Both acceptances must refer
to the frozen revision. Each participant has at most one trade session.

### 152 `document_view` (server → client)

```
u64 document_id
u16 page_number
u16 page_count
u32 manuscript_character_count
u16 document_quality_times_100
u8 mode                       # 0 reading, 1 contract preview
string permitted_text
string issuer_only_clue       # mode 0: empty for everyone else; mode 1: echoed "kind:terms" draft key
```

The page has at most 2,000 characters and 8 KiB; book count is at most 100 and
manuscript count at most 200,000. Preview text includes the canonical draft and
allowance explanation. Hidden text and contract provenance are never encoded.

### 153 `document_saved`

`u64 document_id` (zero when no finished document is exposed).

### 154 `trade_state`

```
u64 trade_id
u32 revision
u8 committing
string peer_name
side own
side other

side:
  u8 finalized
  u8 accepted
  u8 count
  repeat count:
    u64 item_id
    u16 item_type
    u16 quality_times_100
    u8 damage
    u32 offered_mass_grams
    u32 offered_coin_count
    u8 item_material
    gold_detail detail         # version 46, format below
```

Both sides together contain at most 60 root offers. Document previews use 152,
never embedded metadata on these entries. Both-finalized freezes editing;
committing also disables cancel while the transaction outcome is resolved.

### 155 `trade_closed`

`string message`. Clear the window and reservations. Interrupted-owner messages
instruct the player to reconnect and inspect the authoritative inventory.

### 156 `print_progress`

`u64 press_id, u16 completed_pages, u16 total_pages`. Zero total means no job.
The client requests the next page only while its writing desk is open and auto
printing is enabled; the server persists each completion independently.

### Version 42 document context controls

Material and binding actions use ordinary durable context commands (12), not an
editor: 1121 refill, 1122 Create/Ink, 1123 Create/Paper pulp, 1128 bind a page,
1129 finish binding. Action 1146 is retired; burn notes in a heat source. Both operand orientations are supported.
The server rechecks the activated item and materials after the timer. Recipe
1208 crafts binding 320 from thread and leather sheet. Bound page membership
uses the existing SQL table, appending one immutable page per transaction.

Client interaction actions: 1120 read; 1126 write; 1127 form contract; 1130 copy;
1124 print; 1145 resume printing; 1148 split coins. Copy/loose-page printing use
a small modeless context drop slot so inventory drag-and-drop remains usable.
Writing requires the activated auxiliary pen, including when signing a contract.
Document-saved replies no longer open an editor or reader automatically.

### 21 `pour_fluid` (client → server)

Sent inside the durable command envelope (14).

```
u64 source_id       # carried source container or carried loose fluid
u64 destination_id  # carried fluid container
u16 fluid_type      # water or ink; rejected if source changed type
```

Transfers as much fluid as fits, keeping the remainder in the source. Both roots
are committed atomically with normal owner/revision fences and trade reservations.
Different fluid types, solid-filled destinations, self-transfers and full targets
are rejected without consuming fluid. Same-fluid quality blends by volume.
Existing ink fields remain persisted as before; container views expose their
contents without allocating a new item identity. Water stays in ordinary contents.

### 22 `container_command` (client → server, protocol 44)

Payload: `op:u8`, `container_id:u64`, `item_id:u64` (little endian).
Op 0 closes the matching container (item ID is zero); op 1 stores the identified
carried item; op 2 takes the identified item from the container into inventory.
Store and take require the durable command envelope and the same currently open,
reachable container. Closing is a session request. Item identity is independent
of activation. Capacity, fluid, nesting, heating and settlement coin rules remain
server-authoritative. Committed changes refresh all open viewers, including ship
holds and carried containers. Clients ignore updates for closed windows.

### Crucible and automatic alloying

Item type 321 is a stone crucible; recipe action 1209 uses a metal chisel on
2 kg of rock. It uses the existing container messages and inventory expansion.
A loaded crucible may be stored in a heat source and retrieved whole; open it
in inventory to change its contents. Alloy actions 434 and 435 are retired.
Smelting and alloying are server-owned elapsed-heat reactions, scoped to each
container's direct contents; no new client command or recipe window is used.

## Protocol 45: locks

Append `u16 lockpicking_x100` after Writing in S_SKILLS (112). Legacy players
default to 1. New ordinary item types are lock, key, key_mold, and lockpicks;
recipes 1240–1243 produce a lock/key pair, picks, a mold, and a duplicate key.
Context actions 1250/1251/1252 fit, remove, and pick locks. No client-supplied
match identity grants access.

S_LOCK_EDGES (157) is a private collision-overlay snapshot:
`u8 reset`, `u16 count`, followed by `count` records of `u8 axis` (0 horizontal, 1 vertical),
`u16 x`, `u16 y`. Each frame holds at most 1024 edges. Reset=1 clears the
prior overlay before adding its edges; reset=0 appends a continuation page. An
empty reset clears the overlay. Pages are reliable, ordered, and contiguous.
These edges block this player in addition to ordinary physical walls/closed
doors. The server refreshes the overlay after key, lock, and subscription
changes and enforces the same restriction independently on movement.


## Version 46: Goldsmithing

Goldsmithing is the 30th skill (60 bytes in message 112). Item identities
326–337 and action identities 1300–1347 are appended; see
[gameplay and durability](../docs/goldsmithing.md). Old skills default to 1;
old equipment maps default to empty accessory lists.

`gold_detail` is a bounded structure, all little-endian:

```
u64 total_mass_microkilograms
u8 gem_count                  # 0–5
# gem_count rows, each 13 bytes:
  u8 socket                   # 0–4; 255 for one loose gem
  u8 species                  # 1 diamond, 2 ruby, 3 sapphire, 4 emerald, 5 amethyst, 6 topaz
  u32 gem_mass_microkilograms  # 200 per carat; positive
  u16 natural_quality_x100
  u16 cut_quality_x100         # zero for rough gems
  u8 gem_damage
  u16 setting_quality_x100     # zero for loose gems
```

Reject duplicate socket indices, mixed loose/embedded rows, invalid species,
quality above 100, damage above 100 or truncated structures. The legacy gram
weight is unchanged; this detail supplies precise display mass. Gem count zero
is allowed for ordinary rows in a mixed snapshot.

Inventory (111) and container (128) snapshots with gem metadata include all
ordinary heat rows (even at ambient temperature), then marker bytes `0x47 0x53`
and one `gold_detail` per item in row order. Snapshots without gem metadata may
omit this extension. Trade-state (154) offer rows always append material and
`gold_detail`; partial-coin offered mass retains its existing meaning.

Equipment (150) appends `u8 accessory_count`, followed by that many rows:
`u8 zone`, the same 14-byte item identity/type/material/quality/damage row as armor,
then `gold_detail`. Zones 0–5 are neck, left wrist, right wrist, left hand,
right hand and crown, capped at 3/4/4/5/5/1 entries respectively. Zones 6–7 carry
luxury main/off-hand appearances, one each. Total count is at most 24. Within a
zone, order is display priority. Reject duplicate item identities, invalid zones
or incompatible jewelry types. These public lists do not expose hidden jewelry.
Ground objects continue using existing render parts for their bodies and gems.

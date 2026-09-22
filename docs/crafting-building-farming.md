# Crafting, building and farming expansion

## Revised scope

This implementation extends the existing Erlang world and Vulkan client. Metal
recipes are material-parametric: every metal head, blade, nail, anvil, gate and
candleholder can use iron, steel, copper, tin, bronze, silver, gold or lead. Metal
components retain their material through assembly. Animals wander and remain
available for timed hunting; they do not flee. Packing dirt requires either the
existing stone shovel or a new metal shovel.

Single-storey buildings and storage are public. Beds and seating are decorative.
There are no upper floors, stairs, structural-collapse rules, breeding, ownership
permissions or deployment changes.

## Progression and controls

1. Forage grass for existing resources, planting material and wax. Forage rock
   for rocks, limestone and ores; iron ore has a 10% encounter roll followed by
   the existing skill chance. Other metal ores have smaller encounter bands.
2. Make a crude knife and existing stone tools. Use a crude knife on a stick for
   a fire drill or rope spindle. Join a stick and log for a campfire. Drop it,
   activate wood/peat/charcoal, choose Add fuel, then use the fire drill to Light.
3. Open the fire and drag ore from your inventory into its window. Drag material
   back into your inventory to retrieve it. Campfires reach iron smelting temperature from ambient in
   ten fueled minutes; furnaces take five. Every ore yields metal at 20:1 mass.
   A failed batch loses 10% of its remaining ore and retries after 60 seconds.
   Compatible metals in the same fire automatically alloy: 9 copper + 1 tin
   by mass makes bronze at 1085°C; 1 kg iron + 0.1 kg charcoal makes 1 kg
   steel at 1400°C (a furnace is required). Excess ingredients remain.
   These reactions use the fire's contents, never materials in your inventory.
   To isolate a batch, activate a metal chisel and right-click 2 kg of rock to
   craft a stone crucible through the normal timed Craft action. Open the
   crucible in inventory, load up to 20 kg of ores, metals and charcoal, then
   drag it into a fire. Its contents heat and smelt without mixing with the
   fire's loose contents or other crucibles. Retrieve the crucible to empty or
   change its batch. There are no alloy context-menu actions.
4. Join two distinct hot pieces of the same metal, totalling at least 1 kg, for
   the first small anvil. Excess survives. Drop an anvil, select hot metal, and
   right-click the anvil to forge. A large anvil requires 5 kg of iron-equivalent
   mass and supports both workstation sizes. Assemble blades/heads with the
   specified handle or shaft. Shears join two blades.
5. A proper crafting knife on a log makes the mallet head. Assemble it with a
   handle. A saw cuts planks; a chisel cuts bricks, cobblestones and paving slabs.
   Crush limestone with a rock, burn it into lime, then join lime and sand for
   mortar. Dig clay from low, wet dirt with a shovel.
6. Activate a mallet or metal hammer and right-click an edge for Build. Start
   a fence with one material pair, then Continue for each remaining pair.
   Plan on a tile starts a building; Add to building and Remove from building
   edit its footprint. Finish building creates its exterior frames. Choose a
   wall, window, doorway or door on each perimeter frame and continue it to completion.
   Timber and stone house walls, windows, doorways and wooden doors can only be
   built through a finished house plan. They cannot be started on arbitrary edges
   or continued as standalone objects. Standalone Build offers wooden, rock and
   stone fences, tall stone fortress walls, and wooden or metal gates; these
   boundary types cannot fill house-plan frames.
   House walls, windows and doorways reach 2.8 m, with roofs at the same height.
   Partial walls reveal the full model from the bottom up (25% shows the lower
   quarter), preserving feature and texture proportions. Plan and boundary
   markers use slim, 1.1 m stakes. Stone walls, windows and doorways are 0.32 m
   thick. Authored boundary frames replace the old white placeholder; only one
   border is drawn on each occupied edge.
   Roofs are built on each planned tile after the entire perimeter is complete.
7. Pack dirt with a shovel, then use a mallet/hammer to flatten it or Pave with
   20 kg of cobblestones or slabs. Rakes till grass or dirt directly; activate seeds/tubers
   and choose **Plant** directly from the context menu to plant that active stack.
   Use a rake to Tend. Harvest mature crops for produce and planting material.
   Planting uses up to 0.010 kg of seeds; smaller seed finds can plant a tile too.
   Failed planting preserves the seeds for another attempt.
8. Process flax/hemp into fibre, and fibre into rope or wicks with a spindle.
   Hunt rabbits/deer with a weapon, then butcher with a proper crafting knife
   for meat and pelts. Craft pelt rugs, furniture, storage, pots and candles.
   Put raw meat or dough into a fueled oven to cook meat or bake bread. Fill
   flower pots with soil, then plant flowers using the same crop lifecycle.

## Server rules

All durations, eligibility, rolls, tool compatibility, material consumption,
temperature, growth, damage, collision and persistence are server-owned. Client
commands carry action/target intents; supplied menu tokens do not grant access.
Completion revalidates the selected item, materials, range and target. Invalid
or cancelled actions produce no output or material loss. Failed crafting attempts
consume time, tool wear and 10% of attempted material. Failed construction and
paving attempts consume time and tool wear, and add 1 damage to each material
stack used by the attempt without reducing its weight. Normal item destruction
rules apply at 100 damage. Completed contributions survive. Partial material
stacks can be combined.

The catalogue uses 15-second small components, 20-second assemblies, 30-second
metal parts and 60-second heavy work. Construction starts and Continue take
8 seconds at Construction 1 with an effective tool quality of 1 and full stamina,
increasing to 16 seconds at empty stamina. Higher Construction and effective
mallet/hammer quality shorten both starting and continuing contributions. They drain
3 stamina per second while working, with regeneration only while resting. Ten
successful contributions take about two minutes including breaks to recover
stamina when it falls low, assuming a healthy, fed and hydrated player with
materials ready and beginner skill/tool quality. Better skill and tools speed
this up; failed attempts add time. This pace applies to walls, windows,
doorways, doors, fences, gates and roofs; tall stone walls still need twenty
contributions. Farming takes 15 seconds and hunting/butchering 30 seconds.
Existing stamina scaling applies.
Damage always takes exactly 30 seconds and deals 1–25 damage based on skill,
effective tool quality, target quality and material resistance. At 100 damage a
structure is removed, or a building position becomes an empty frame to rebuild.

Wooden fences require ten plank/small-nail pairs. Wooden walls/windows/doorways,
doors, gates and roofs require ten plank/large-nail pairs. Rock fences require
ten 20 kg rock/mortar pairs; stone equivalents use 20 kg bricks. Tall stone walls
require twenty pairs. Metal gates require ten metal/large-nail pairs. New storage
holds at most 60 direct contents and rejects nesting. Destroyed or decayed
containers spill contents atomically, preserving item identity and condition.

Construction starts at 1 and improves on completed building and Continue attempts,
including failures. Crafting planks and bricks also trains Construction alongside
their existing Carpentry or Masonry skill. Previews do not train Construction.
Building success uses the average of Construction and effective tool quality
against the structure difficulty, with material quality still affecting the odds.
The same average speeds contributions: `8s / (1 + (average - 1) / 50)`, with a
2-second minimum before stamina scaling. Tool damage and metal effectiveness
count through effective quality. Construction also determines built quality.

House plans require `floor tiles + exterior wall sections <= Construction`:
a 1x1 house needs skill 5, a 1x2 house needs 8, and a 2x2 house needs 12.
Creating, enlarging and finalizing a plan enforce the current player's skill;
oversized unfinished plans can still be reduced or removed. The entire footprint
must be level: every terrain corner must have the same height. This is checked
when planning, adding tiles and finalizing, so terrain changes cannot bypass it.
Fences and other standalone structures can still be built on slopes.
With a shovel or metal shovel active, hovering a tile edge shows its height
difference as `(3 up)` or `(3 down)`, reading away from the endpoint nearest the
player. One step is 0.1 m; level edges and tiles show `(flat)`. Hover range grows
by one tile for each ten Digging levels (10 = one tile, 100 = ten), using the
nearest adjacent tile for edges. Below level 10, readings cover the player's own
tile and its edges. Examine shows the same details with an active shovel at any
Digging level, within normal interaction reach. Without an active shovel neither
hover nor Examine adds these details. Tile flatness requires all four terrain
corners to have the same height.
Plans retain a hard limit of 256 orthogonally connected dry tiles, without overlaps
or holes. Perimeter edges are derived on the server; shared interior edges are
omitted. Frames and incomplete sections are passable. Complete walls and closed
doors/gates block server movement. Anyone can open and close a completed gate.
Destroyed perimeter sections can be rebuilt in their existing position.

Potatoes and flowers mature in 24 real hours; wheat, barley, flax, hemp, carrots
and onions take 48. All crops accumulate 2 damage per real hour, including after
maturity. Tending removes 25 damage. A crop dies at 100. Farming skill, seed
quality and crop condition determine harvest quality; skill and condition set
1–10 produce units, with planting material also returned. Wildlife discovery is
bounded to two live animals per chunk; wandering positions are server-owned.

## Metal tradeoffs

These are gameplay temperatures, not a metallurgy simulation. Density scales
forged part mass relative to iron; soft metals remain craftable but are less
useful and wear faster. Removed metal cools toward 20°C over ten real minutes.

- Iron: density 1.00; work 700°C, smelt 1200°C; effectiveness 1.00, wear 1.00.
- Steel: density 1.00; work 850°C, smelt 1400°C; effectiveness 1.30, wear 0.70.
- Copper: density 1.14; work 500°C, smelt 1085°C; effectiveness 0.65, wear 1.60.
- Tin: density 0.93; work 150°C, smelt 232°C; effectiveness 0.30, wear 2.50.
- Bronze: density 1.12; work 550°C, smelt 950°C; effectiveness 0.90, wear 1.20.
- Silver: density 1.33; work 500°C, smelt 962°C; effectiveness 0.50, wear 2.00.
- Gold: density 2.45; work 550°C, smelt 1064°C; effectiveness 0.35, wear 2.30.
- Lead: density 1.44; work 200°C, smelt 328°C; effectiveness 0.20, wear 3.00.

Bronze uses 0.9 kg copper and 0.1 kg tin. Steel uses 1 kg iron and 0.1 kg charcoal
at furnace temperature. Charcoal can be made by heating a log. Campfires max out
at 1300°C, furnaces at 1600°C, and brick ovens at 1200°C. Fuel exhaustion ends
heating; persisted batch seed/attempt counters prevent reconnect rerolls.

## Persistence, protocol and assets

Migration 013 adds transactionally unique construction claims and object
footprints. Existing item IDs, economic transaction fencing, region ownership,
command deduplication and lifecycle jobs are retained. Older player payloads
receive missing skills at level 1 on load and are upgraded on their next durable
snapshot; old wooden walls retain their model and usability, and convert to
progressive structures when damaged. Large building payloads are compressed.

Heating and crops persist timestamps and use bounded due jobs, including
unloaded-region catch-up. The scheduler discovers work; the owning region loads
and commits it through the normal fenced transaction path. Inventory changes,
world changes and lifecycle rescheduling commit together. Committed outcomes are
not rerolled on retransmission.

Protocol 25 requires a matching client and appends Construction to the skill list.
Existing player saves default the new skill to 1. Protocol 21 widened actions to
16 bits and added
server-defined menu groups and render parts with picking targets. Geometry,
material selection, held attachments, interpolation and generic menus remain
client presentation. Movement is reconciled from server poses; collision and
movement speed are not client gameplay decisions.

The [recipe reference](expansion-recipes.md) lists every catalogue recipe. The
[model manifest](required-models.md) lists every new asset key, placeholder,
dimensions, pivot, required states and legacy asset gaps. Regenerate both with
`python3 server/scripts/generate_expansion.py`. Replacement art can reuse the
stable presentation keys without changing recipes.

### Ground work and Paving

Paving governs success chance and skill gains for Pack dirt, Flatten,
Cobblestones and Slabs (actions 423–426). Tilling remains Farming; making
cobblestones and paving slabs remains Masonry. Existing players start Paving at 1.

Flatten requires packed dirt and levels all four corners to their average height,
rounded to the nearest decimetre, preserving the corner materials and bedrock.
It refuses already-level tiles and edits that would cut below bedrock. The terrain
edit, tool wear and skill gain commit atomically; failed attempts leave the ground
unchanged. Flatness is geometry, never a separate material or item type.

Packed dirt, paving and tilled soil render on the terrain itself. Growing crops
keep the tilled soil beneath them. Retired flattened-dirt records load as packed
dirt and are saved under that type on their next write; item ID 91 stays reserved.

Construction **Continue** is offered only with an active mallet or metal hammer,
a chosen section type, and contributions still remaining. Untyped boundary frames
require choosing a structure first; completed sections cannot be continued.

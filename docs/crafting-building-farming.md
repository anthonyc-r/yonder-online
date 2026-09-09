# Crafting, building and farming expansion

## Revised scope

This implementation extends the existing Erlang world and Ogre client. Metal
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
3. Select ore and choose Put selected item inside on the fire. Open the fire to
   retrieve material. Campfires reach iron smelting temperature from ambient in
   ten fueled minutes; furnaces take five. Every ore yields metal at 20:1 mass.
   A failed batch loses 10% of its remaining ore and retries after 60 seconds.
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
   wall, window or doorway material on each edge and continue it to completion.
   Roofs are built on each planned tile after the entire perimeter is complete.
7. Pack dirt with a shovel, then use a mallet/hammer to flatten it or Pave with
   20 kg of cobblestones or slabs. Rakes till dirt; activate seeds/tubers to Plant.
   Use a rake to Tend. Harvest mature crops for produce and planting material.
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
metal parts, 60-second heavy work and 30-second contributions. Farming takes
15 seconds and hunting/butchering 30 seconds. Existing stamina scaling applies.
Damage always takes exactly 30 seconds and deals 1–25 damage based on skill,
effective tool quality, target quality and material resistance. At 100 damage a
structure is removed, or a building position becomes an empty frame to rebuild.

Wooden fences require ten plank/small-nail pairs. Wooden walls/windows/doorways,
doors, gates and roofs require ten plank/large-nail pairs. Rock fences require
ten 20 kg rock/mortar pairs; stone equivalents use 20 kg bricks. Tall stone walls
require twenty pairs. Metal gates require ten metal/large-nail pairs. New storage
holds at most 60 direct contents and rejects nesting. Destroyed or decayed
containers spill contents atomically, preserving item identity and condition.

Plans are at most 256 orthogonally connected dry tiles, without overlaps or
holes. Perimeter edges are derived on the server; shared interior edges are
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

Protocol 21 requires a matching client, widens actions to 16 bits, and sends
server-defined menu groups and render parts with picking targets. Geometry,
material selection, held attachments, interpolation and generic menus remain
client presentation. Movement is reconciled from server poses; collision and
movement speed are not client gameplay decisions.

The [recipe reference](expansion-recipes.md) lists every catalogue recipe. The
[model manifest](required-models.md) lists every new asset key, placeholder,
dimensions, pivot, required states and legacy asset gaps. Regenerate both with
`python3 server/scripts/generate_expansion.py`. Replacement art can reuse the
stable presentation keys without changing recipes.

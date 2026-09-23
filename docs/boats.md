# Boats, shipbuilding, and sailing

Five vessels are available. Anyone can contribute to construction, board, and
repair. Fitted locks require a matching inventory key for piloting and cargo
access; passengers may board freely. Unlocked vessels remain public. Animal loading and unloading require the
animal's owner. These numbers are initial defaults in `yonder_vessel:spec/1` and
can be overridden with the `yonder` application's `vessel_specs` map.

## Choosing a vessel

- **Rowboat:** 2 people, 20 cargo items / 250 kg, rowing, up to 3 m/s,
  minimum depth 0.4 m.
- **Small Sailing Boat:** 4 people, 40 cargo items / 750 kg, lateen sail or oars,
  up to 4 m/s under sail, minimum depth 0.7 m.
- **Caravel:** 8 people, 2 animals, 120 cargo items / 3,000 kg, up to 6 m/s,
  minimum depth 1.5 m. Fastest vessel with good upwind handling.
- **Carrack:** 16 people, 8 animals, 360 cargo items / 12,000 kg, up to 4 m/s,
  minimum depth 2.5 m. Largest freight capacity.
- **Galleon:** 24 people, 6 animals, 240 cargo items / 8,000 kg, up to 5 m/s,
  minimum depth 3 m.

Passenger capacity includes the pilot and offline passengers. Cargo mass includes
animals, their reserved offspring, food, and loose deck objects. Passenger
inventories retain the ordinary player carrying rules. Each animal uses one
berth; pregnancy reserves another berth and its unborn offspring's mass.

## Building

Use a saw with logs to craft a keel and stem piece. Activate either component and
use it on the other, choose a vessel, and confirm its placement preview. Placement
checks the full hull, obstacles, map bounds, reach and the two
components again at confirmation. A rejected preview consumes nothing.

Activate a mallet or metal hammer and use **Continue shipbuilding** on the hull.
Work proceeds through framework, planking, fittings and rigging. The final
contribution completes the boat and makes its holds and controls available
automatically. **Examine** shows the remaining materials; construction uses the
normal right-click **Continue shipbuilding**, repeat and action queue controls.
Boats can be built on land, where they remain grounded until moved into water
with enough depth for their hull.

**One successful planking action fits one plank together with two large nails.**
The plank and nails are paired; nails are not separate construction clicks.
Every other action adds one component, or one standard 0.5 kg rope contribution.
Use the normal repeat action and action queue to continue working. Successful
contributions persist and can be shared between builders.

Materials, in addition to the initial keel and stem:

- Rowboat: 100 planks, 200 large nails, 10 ribs, 2 oars, 5 kg rope.
- Small Sailing Boat: 250 planks, 500 large nails, 20 ribs, 2 oars, 1 rudder,
  1 mast, 1 sail, 15 kg rope.
- Caravel: 600 planks, 1,200 large nails, 40 ribs, 1 rudder, 2 masts,
  3 sails, 40 kg rope.
- Carrack: 1,000 planks, 2,000 large nails, 70 ribs, 1 rudder, 3 masts,
  6 sails, 100 kg rope.
- Galleon: 1,400 planks, 2,800 large nails, 100 ribs, 1 rudder, 4 masts,
  8 sails, 120 kg rope.

Ribs, masts, rudders and oars also come from logs. Assemble a loom using the
existing woodworking pattern, then weave fibre into sailcloth at the loom.
Shears, 5 kg sailcloth and 1 kg rope produce a sail. Weaving is the new textile
skill; Construction controls fitting materials to vessels. Existing Carpentry,
Blacksmithing and Rope Making recipes provide their respective supplies.

Construction uses timed actions, stamina, tool wear, material quality and failure
rolls. Larger vessels are harder, without new minimum skill gates. Failure can
damage the attempted materials without removing successful previous work.
Unfinished vessels have no usable cargo holds and cannot sail.

## Boarding and controls

For testing, `yonder_debug:give(alice3, rowboat)` gives a complete boat item.
Drop it in clear space, then right-click the hull and choose **Board**. It is
already complete, including its holds; no construction materials are needed.
If the hull will not fit, the boat stays in inventory. Boats given before this
behaviour was added can be taken and dropped again to initialise them.

Approach a stopped boat from shore or swim alongside it and choose **Board**.
Boarding does not require a nearby shore. Small boats use fixed seats; large
ships allow walking on exterior decks, central stairs and raised platforms.
Cabins and holds are accessed through the context menu.

Boarding automatically occupies the helm if it is vacant and the boarder has
access (a matching key for a locked boat). Otherwise you join
as a passenger and can **Take helm** when it becomes available. Choose **Raise
anchor** to set off; the menu offers **Drop anchor** when the anchor is raised:

- **W/S** increase/decrease sail setting or rowing effort. Each mode remembers
  its own setting; rowing does not change the saved sail trim.
- **A/D** steer the hull. Looking around does not steer.
- **Leave helm** restores walking and stops the vessel while preserving sail trim.
- Small Sailing Boats offer **Use oars** and **Use sails**. Small-boat passengers
  can choose **Row / stop rowing**; a second rower improves thrust.
- Rowing consumes stamina. Exhausted rowers provide no thrust.

Wind is shown as the compass direction it comes from (for example, west or
northeast) and its speed. A prevailing breeze remains between weather fronts.
Sail thrust depends on wind
strength and heading. Lateen vessels stall within 45 degrees of directly upwind;
Carracks and Galleons stall within 60 degrees. Tack across the wind to make
upwind progress. Loaded vessels accelerate and travel more slowly.

Use **Drop anchor** while stopped. **Disembark** requires a stopped ship and
uses nearby safe shore when available, otherwise it leaves into the water.
Swimming drains stamina only while moving; floating still preserves stamina.
Disconnecting from the helm stops the
ship. Reconnecting finds the ship's current location; restart resumes anchored.

## Cargo, animals and condition

Use **Open hold** and drag items between your inventory and the hold window. Each fixed hold has at most 60 direct items;
containers cannot be nested inside holds. Slots and total mass are checked
atomically with transfers. Food continues to decay.

Ordinary drops and corpses stay attached to the deck. There are 60 ordinary loose
object places; death has separate admission so a full deck cannot discard a
corpse. Use **Deck cargo and animals** to access attached objects and animal
context actions.

While stopped beside shore, owners can **Load animal aboard** and **Unload
animal**. Animals remain visible in fixed berths and retain ownership, hunger,
health and pregnancy. Feed manually or open **Animal feed compartment** and
drag feed into its window. Feeding uses normal ration sizes and timestamps. New
breeding is disabled aboard. Existing pregnancies can deliver into their reserved
berth; dead animals remain aboard as recoverable carcasses.

Hull damage reaches disabled at 100 without sinking or spilling cargo. Use a
mallet or hammer and **Repair hull**: each successful contribution consumes one
plank and two large nails and restores one condition point. Ships follow the
existing condition curve with 90 days from pristine to disabled.

There are no currents, towing, naval weapons, sinking or wave-driven physics.

## Assets and implementation

All 19 models were generated with Meshy T2, smart topology, triangle topology,
textured GLB and 2K PBR textures. The initial generations used **285 credits**;
no paid replacements, remeshing or 8K textures were used. The service accepted a
15,000-triangle ceiling, so Carrack and Galleon requests use that ceiling instead
of the planned 25,000. Exact counts, references, task records and checksums are in
[the asset ledger](art/vessels/ledger.json).

The silhouettes are period-inspired; see the Royal Museums Greenwich
[Spanish galleon, 1588](https://www.rmg.co.uk/collections/objects/rmgc-object-66320).
Import normalizes waterline pivots and hull direction, separates sail panels for
furling, and supplies animated rowing oars. Shared deck geometry is authored in
`server/priv/vessel_decks.json`; the catalogue generator also regenerates its
Erlang and C++ references.

See [deployment and validation](boats-validation.md) for migration, builds,
checks and remaining validation limits.

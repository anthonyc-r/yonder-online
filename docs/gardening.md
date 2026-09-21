# Gardening

Gardening is skill 24, levels 1–100. Food and fibre crops remain Farming. Client and server must both use protocol 39 (48 skill bytes, with active contained-water IDs in inventory snapshots). Item IDs 198–241 and action IDs 900–943 are appended; no existing IDs change and no SQL migration is required.

## Playing

Forage on grass to find garden seeds and hedge cuttings alongside ordinary forage. Species follow your Gardening unlocks; quality and skill gains use Foraging. These finds share the normal forage cooldown and need no activated tool. Activate seeds and plant in a soil-filled pot, planter or prepared flower bed. Beds contain a small cluster sharing one genome and care state. Existing generic flower seeds grow wildflowers. Existing Farming flowers complete their old lifecycle; empty pots can then be planted through Gardening, and dead legacy flowers can be cleared.

Activate a watering can, right-click reachable water and choose **Fill**. The can holds up to 1 L as a water item with weight and quality, visible through **Open**; each watering uses 0.1 L. Barrels can also be filled at water, up to 100 L, when empty or already holding only water. Fill appears directly in the context menu, only at water with an active container that has room. Old watering-can charges convert to water contents on use. Weed with a metal rake and fertilise with compost. Plants mature in 24 real hours, or 48 hours for species unlocked at level 20 and above. Their first 72 hours after watering are safe, followed by 96 hours of deterioration. Resilience can extend the safe period by 25%. Wilted plants recover; dead plants must be cleared. Containers and beds survive. Watering is available once per 24 hours; repeated satisfied care consumes nothing and gives no skill. Weeding and compost improve quality without becoming additional lethal maintenance requirements.

Pick flowers without uprooting the plant. Flowers return in 24 hours. Growing seeds or successful hand-pollination replaces that flower harvest with a 48-hour seed cycle. Cuttings clone the parent, root in 24 hours and have a 48-hour parent cooldown. Collected pollen retains its donor; only another flowering plant of the same species can receive it.

Unlocks:

- 1: wildflowers, daisies, marigolds, pots, seed gathering and necessary care.
- 10: lavender, tulips, poppies, beds, compost, bouquets and wreaths.
- 20: sunflowers, bluebells, box hedges, cuttings and spherical topiary.
- 40: roses, privet hedges, pollen, spiral topiary and pressed displays.
- 60: lilies, rose hedges and hare topiary.
- 80: orchids and peacock topiary.

A potting bench turns cut flowers into bouquets, wreaths or pressed displays. Bouquets/wreaths need fibre; frames need a little plank. Compost bins turn discarded flowers, weeds or clippings into compost after 24 hours. Existing craft skills make planters, furniture, workstations and the ceramic watering can. Birdbaths, birdhouses and insect hotels attract existing client-side ambient wildlife within its existing population limits.

Hedges occupy real four-metre edges and establish in 48 hours. Young hedges are passable; established hedges retain collision when neglected. Trimming restores their existing shape. Freestanding topiary supports unlocked sphere, spiral, hare and peacock shapes. Lift fixed gardens with a shovel and activate the lifted plant to replant it on a suitable tile or edge; its identity, genome and clocks survive the move. Pots use normal pickup and storage.

Helpful care is public. Settlement members may manage communal plants. Unclaimed gardens are public. Outsider taking incurs theft (−5 alignment); destructive changes incur destruction (−15). Menus label offences, and the transaction checks the current claim and membership again. Existing repeated-offence handling, crime history and guard alarms apply.

Carried containers have a **+** button in the inventory. Expand one to see its
contents inline, including water quality, weight and litres; **−** collapses it.
The displayed contents update after filling, watering or draining. Water has a
droplet icon. Double-click water inside any reachable container to activate it
for the **Water** action, just like an inventory item. It stays in its container
and each watering consumes 0.1 L. Water cannot be taken into loose inventory;
**Drop** drains it into the ground and removes it. Activate seeds or a
cutting and choose **Plant** directly from the context menu. Hedge cuttings choose
their own species; keep a shovel and the required soil in your inventory.

## Implementation

`yonder_gardening` owns elapsed-time state, scheduling and render descriptions. `yonder_garden_genetics` owns deterministic six-locus paired-allele inheritance (three pigment loci, size, resilience and bloom quality), with 1% mutation per inherited allele. `yonder_garden_actions` owns validation and pure transaction plans. Genetic potential is immutable during care. Successful pollination persists the offspring genome immediately; replay never rolls again.

Versioned state lives on existing item payloads. Existing lifecycle jobs wake only at bounded transitions. Inventory/container settlement catches up lazily. Economic transactions include resource use, wear, skill gains, parent changes, products and civic effects. Ground read locks protect unchanged targets during failed attempts. Durable construction claims arbitrate occupied edges. Client prediction recognises established hedge boundaries.

Plant render parts carry inherited size and colour. Gardening flower/display ORM alpha stores a petal mask, so the shader tints petals while preserving leaves. Existing surface textures form beds; containers and plants remain separate geometry. Weather and accelerated calendar days do not affect the real-time lifecycle.

## Art and local validation

The separate kit manifest is [art/gardening/manifest.json](art/gardening/manifest.json). Sources remain under `tools/gardening/source`; references, prompts, task IDs, credit records, checksums and four-angle reviews are retained under `docs/art/gardening`. Staging and promotion use `--kit gardening`. Runtime GLBs are imported as YMS with 512-pixel small-asset textures and 1,024-pixel large-asset textures.

Local preview commands: `--asset-preview garden` (complete landscape), `--asset-preview gardening` (kit and joined edges), `--asset-preview garden-density`, and `--asset-preview items --preview-focus 'held:watering can'`. `YONDER_PERF_GARDEN=baseline` and `YONDER_PERF_GARDEN=gardening` select matched 288-plant fixtures in `yonder_render_perf`.

See [art/gardening/validation.md](art/gardening/validation.md) for measured results. Deployment is separate.

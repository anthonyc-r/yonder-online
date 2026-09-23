# Goldsmithing

Goldsmithing creates cosmetic, tradable luxury goods with no protection or other
stat bonuses. Activate a lapidary tool and right-click a carried rough gemstone
for **Cut and polish gem**. Activate hot gold or silver and right-click an anvil
for the eight luxury bodies. Activate a cut gem and right-click a luxury item to
choose an empty named setting; carry intact jeweler's pliers. All fabrication,
cutting and setting uses the normal timed action bar, completion validation,
skill gain and tool wear. Both new tools are forged through Blacksmithing on an
existing anvil, with no gems or Goldsmithing prerequisite.

Cutting succeeds with 70% remaining mass and a cut quality capped by natural
quality and Goldsmithing. A failed cut loses 10% of current mass. Finished stones
cannot be recut. Setting failure leaves the socket empty and adds 5 gem damage;
ordinary damage rules eventually destroy the stone. Successful settings consume
the loose stone atomically, add its mass to the host, preserve host quality, and
record separate setting craftsmanship. Settings cannot be removed, replaced or
recovered from a destroyed host. Empty and partly filled bodies are usable.

Ring, necklace, bracelet and goblet have one socket; sceptre and ornate mirror
have three; crown and ornate chair have five. Chairs and goblets are decorative.
Ornate mirrors share the existing reflection and rotation behavior. Geometry is
shared between gold/silver bodies and six colored gem appearances. Gem display
size follows the cube root of carat weight, bounded to 35–100% of each authored
bezel size (maximum reached at approximately 5 carats).

## Discovery

Every reserve-consuming mining swing, including entrance excavation, can yield
an additional gem. For fraction `f` of a cell's original reserve, probability is
`1 - 0.5^(f / 20)`. Thus 20 fully mined tiles give 50% probability of at least one
find, regardless of reserve sizes or swing subdivision. There is no guaranteed
drop. Existing partly excavated cells only earn remaining opportunities;
collapse clearance, exhausted cells and foraging do not roll. The separate
Masonry quarry action has no geological reserve and keeps its existing rewards.

Cell outcomes are SHA-256-derived from frozen geology seed, geological cell and
extracted-reserve offset, with separate domains for discovery, species, quality
and weight. Mining skill, depth, tool quality and mineral never enter those rolls.
Ore, gem, tool wear, reserve and player updates commit with the same revision checks
and durable command receipt. No item can escape a failed transaction.

Diamond, ruby, sapphire, emerald, amethyst and topaz have equal probability.
Natural quality is uniform over 1–100 independently of mass and species. Rough
mass follows a truncated log-normal distribution: median parameter 1 carat,
log-space standard deviation 1.1, bounds 0.1–50 carats. One carat is 0.0002 kg;
mass is rounded to microkilograms (0.005 carat). Gemstones are individual,
non-combinable and non-splittable.

Configure the application environment `goldsmithing` map with `tiles_for_half`,
`median_carats`, `log_sigma`, `min_carats`, and `max_carats`. Parameters must be
positive, with ordered bounds, minimum at least 0.005 carat, maximum at most
5000 carats and sigma at most 10. Impractically narrow truncation fails explicitly
instead of looping forever. Default configuration needs no save migration.

## Wearing and persistence

Context actions wear jewelry on neck, either wrist, either hand, or head, remove
it, and **Display first**. Newly worn items go first. There is no accessory-count
limit beyond inventory limits. Armor slots and protection are unchanged.
Visibility is capped at three necklaces, four bracelets per wrist, five rings per
hand and one crown. Clothing can naturally occlude jewelry; crowns expand over
head armor. Sceptres use ordinary held-item slots.

Durable `gem` and `gem_settings` item maps survive normal inventory, nested
storage, trade, drop, death and region persistence. Settings include species,
natural/cut quality, exact mass, damage and setting quality. Host mass includes
embedded stones. Worn references are ordered lists in `equipment.accessories`;
normal equipment cleanup removes unavailable, stored, transferred, destroyed or
broken items. Public snapshots only contain the bounded visible subset, plus
luxury details for the two held slots.

Protocol **46** appends skill 30, item IDs 326–337, crafting IDs 1300/1301 and
1310–1317, cutting 1320, settings 1330–1334 and accessory actions 1340–1347.
Deploy client/server together. Existing item/action identities do not change;
old players default to Goldsmithing 1 and empty accessories. Exact mass uses an
additional trailer, leaving legacy gram and bulk-weight fields unchanged. See
[wire format](../protocol/messages.md#version-46-goldsmithing).

## Assets and validation

The [twelve reviewed references and batch manifest](art/goldsmithing/README.md)
produced twelve Meshy T2 Smart Topology textured GLBs with triangle topology,
using exactly **180 approved credits**, with no replacement generations.
The imported geometry shares neutral metal textures across gold/silver bodies
and neutral gem textures across six species. Tools retain wood, abrasive and iron
regions. Runtime textures are reduced to 512px for small items and 1024px for the
large props. Local import corrections orient each front, curve the necklace,
and place the mirror reflection inside its arched opening.

[fittings.json](art/goldsmithing/fittings.json) defines socket centers, orientation
and maximum bezel size. Run `client/scripts/generate_goldsmithing_fittings.py`
after changing it to update both server world parts and client attachments.
The staging/promotion scripts accept `--kit goldsmithing`. Source hashes,
triangle counts, visual review and runtime checks are retained with the manifest.

Run server EUnit, `python3 server/scripts/test_goldsmithing_integration.py`, the
existing mining/economy fixtures, client build and CTest. The new PostgreSQL
fixture covers mining, failed commit, competing miners, replay, reload, cutting,
forging, setting, wearing, nested storage and trade in one flow. Unit tests cover
fixed-seed distribution, weight/quality, failure losses, occupied sockets,
unbounded private lists, bounded appearance, cleanup and unchanged armor.
Client protocol tests check exact gem mass, zero cut quality, malformed details,
invalid accessory slots, duplicate identities and per-zone rendering bounds.

Implementation verification: 635 server EUnit tests, 22 client CTests, client
build and four PostgreSQL integration fixtures pass. The Goldsmithing fixture
also races two settings against one ground socket and checks the losing player
keeps their gemstone. The 65-case final-model capture suite covers both outfits,
eight animation clips, mirrors and a 50-avatar crowd with zero Vulkan validation
errors. See [recorded checks](art/goldsmithing/implementation-validation.json).

Reproduce visual checks with `client/scripts/capture_equipment.py --goldsmith
--output <empty-directory>` using the Python runtime with Pillow. Compare
`YONDER_PERF_EQUIPMENT=equipped` and `YONDER_PERF_EQUIPMENT=goldsmith` with
`yonder_render_perf`. The latter uses the same five armor families plus 24
accessories and 32 embedded gems per avatar. Capture all 30 metal, gem and tool
variants with `client/scripts/capture_goldsmithing_items.py --output <empty-directory>`.

The final 50-avatar crowd benchmark at 2560×1600 on Radeon Pro 5700 XT measured
16.55ms baseline / 16.49ms adorned median and 17.07ms / 17.17ms p95 with vsync.
The adorned scene draws 5.85M triangles versus 0.87M baseline; shadow GPU time
increases from 1.68ms to 4.51ms. Tiny avatar jewelry/gem attachments receive
lighting but skip shadow casting; crowns and held sceptre bodies retain it.
These measurements do not establish performance on other GPUs.

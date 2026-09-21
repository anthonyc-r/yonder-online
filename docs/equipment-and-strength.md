# Equipment and Strength implementation

> **Avatar update:** The supplied grey-suit character and eight clips now replace the old body. Four fitted prototypes have been migrated to it. See [the avatar guide](art/avatar/README.md) for the editable source, checks and remaining customisation work.

> **Plan update:** The Meshy garment trial was rejected in close-up review.
> Previous visual acceptance is superseded. Follow [the current plan](equipment-plan.md); no further Meshy garment generation is planned.

Protocol 40 uses 16-bit item identities and adds owner carrying state and public,
life/revision-fenced worn appearance snapshots. See `protocol/messages.md` for
wire layouts and durable slot commands. Worn/held slots reference inventory
identities; they do not create extra inventory objects or extra mass.

The appended catalogue defines 50 pieces across everyday clothing, padded
cloth, leather, chainmail and plate. Clothmaking sews cloth with needles and
shears; Weaving spins and weaves. Leatherworking scrapes pelts, gathers bark
with knives, tans hides, dries leather and cuts/stitches leather pieces.
Blacksmithing makes needles, rings, shaped armour plates and mirror plates.
Carpentry assembles vats, racks and mirrors. The generated recipe catalogue
lists exact materials, tools and quality requirements.

New recipes cap rolled quality by skill and the mass-weighted effective quality
of every consumed ingredient. Failures retain existing 10% attempted-material
loss and tool-wear rules. Tanning and drying persist input quality, skill,
start/due times and outcome seed before processing. Collection removes the
batch and creates its product in one fenced transaction. Due-state processing
uses the existing bounded lifecycle queue, including after restart.

Armour acts on the struck body part after blocking. Intact quality-100 default
materials reduce incoming damage by 0%, 20%, 35%, 50% and 65%. The quality factor
is `0.5 + 0.5 * quality / 100`; condition and metal effectiveness multiply it,
with an 85% ceiling. A struck wearable uses ordinary equipment wear. Falls and
drowning retain their environmental paths. Broken references are removed with
committed inventory changes. Corpse contents retain the same item identities.

Strength uses the existing diminishing skill increment. Validated walking and
climbing distance, including deck-relative movement, accumulates metres times
load intensity. The movement path only accumulates a number. Existing condition
updates admit coalesced skill transactions; existing checkpoints retain the
fraction. A commit subtracts only the effort included in its snapshot, leaving
movement accrued while the write was pending. Skills and new speeds publish
after commit. Swimming, falling, blocked movement and passive vessel motion do
not train it.

Capacity, full-speed and overload interpolation follow the approved formula.
Seven inactive days precede 0.1/day mathematical decay, applied on load and at
most hourly online. Strength below 20 is unchanged by decay; values above 20
cannot decay through it. Legacy timestamps initialise at upgrade. Clock rollback
cannot create elapsed decay or move its accounting timestamp backwards.

Configure the `yonder` application environment `strength` map with
`comfortable_kg` (15), `maximum_kg` (60), `training_metres` (100), `grace_days` (7),
`decay_per_day` (0.1), and `decay_floor` (20). Capacity must exceed comfortable
load. `inventory_background_ms` defaults to 60000: background aging checks are
coalesced through existing condition updates. Timestamp-only aging remains lazy
until a visible state change; elapsed-time calculation retains its original
reference timestamp and fractional damage. Actions still settle inventory
immediately, and elapsed aging is unchanged. No new player timer or offline
scan is used.

Mirrors persist orientation in the ordinary item payload and render part.
Reflections reuse avatar assembly and the scene with a reflected, cropped view,
clipping and reversed winding. At most two front-facing mirrors within eight
metres use 512×1024 targets refreshed up to 30 Hz. First-person models and
recursive mirror surfaces are excluded. Water uses its material/sky shading in
reflections rather than the main camera's screen-space refraction buffers.

The art release gate remains open. The Meshy trial cost exactly 60 credits, but
its visual acceptance was superseded after close-up review. The proposed
390-credit batch is cancelled from the current plan; no further paid generation
is planned. Four body-derived fitted prototypes (linen and padded torsos, left
and right mail gloves) now establish the replacement workflow. The user accepted
the prototype direction. The supplied higher-detail avatar and migration of the
four designs are now implemented; the complete 50-piece wardrobe and final art
acceptance remain open.
Vulkan captures batch outfits and poses in one resident client session. See
`equipment-plan.md` and `art/equipment/fitted/README.md` for current evidence and
limits. Release still requires full-outfit validation, the 50-equipped-avatar
GPU benchmark and resolution of the strict server movement-latency failures.

# Kingdoms, settlements and law

## Playing

Right-click a **settlement writ** in your inventory and choose **Manage**. There is no
top-bar Kingdoms button. Territory shows nearby claims, their five-tile
buffers, square guard coverage, and a claim preview at your position. Settlements,
Kingdom, Markets, Courts, Construction, Refuge and Towers provide the corresponding actions. The server
checks membership, office, distance, resources and current state before committing.

New settlement claims default to **10 × 10 tiles** (40 × 40 metres), free of charge.
When using a writ, choose a name and a square claim from 10 to 128 tiles per side.
Larger claims cost **1 silver coin per tile of area beyond 100**: 12 × 12 costs 44
silver; 20 × 20 costs 300. The price is shown before placement. Existing claims
keep their original sizes. New claims must leave at
least five tiles between claims on at least one axis, including diagonal placement.
The five-tile buffers may overlap; they do not require ten tiles of separation.
Claims are communal: taking within another settlement's claim is theft. Market
stock, seller proceeds and official funds remain protected against residents too.
Membership requires an application and acceptance by the settlement leader.

Buy a settlement writ for **1 silver coin** from the **settlement trader** in the
starting town (Starter refuge). Approach the trader and right-click **Buy settlement
writ (1 silver coin)**. Players obtain coins by trading with other players; no
starter coin grant is added. Writs cannot be crafted. Right-click the purchased writ
and choose **Use settlement writ** to
name and size the claim, then place it at your position. Choose dry, unoccupied
surface ground; flatness is not required. Founding needs no hammer, brick or mortar.
The writ remains a normal physical item: it can be dropped, stored, taken, traded
or stolen. Its settlement link survives every transfer. It stays in inventory
after founding and becomes linked to the settlement, with **Manage**
opening its management UI. Coins, the writ binding and the claim commit together;
a rejected placement spends nothing. The writ cannot found another settlement.
Settlement membership and leadership still govern permissions; possessing a writ
does not confer leadership. Existing residents can use Manage on a newly purchased
writ to access their settlement.

### Decay protection

Ground items and the contents of containers inside a settlement claim decay
**75% slower**: they take four times as long to age. Protection follows the claim
boundary, regardless of ownership, and remains through the upkeep grace period.
Founding and dissolution timestamps split offline aging correctly; protection
does not apply retroactively before founding or continue after dissolution.
Picked-up items resume their normal inventory decay rate.

Player-built walls, fences, gates and house walls/roofs now age using their item
type's normal decay lifetime, with the same reduction inside a claim. Each house
section uses its own position, so a building crossing a boundary is protected
only where it lies inside. Existing structures begin aging when first processed;
they do not acquire retrospective damage. Ruined walls return to empty frames,
ruined roofs disappear, and standalone structures disappear. Starter-town
fixtures and civic facilities retain their separate maintenance rules.

Watchtower maintenance also ages at a quarter rate inside claims: a tower
continuously protected has 120 real-world days between repairs instead of 30.
Attack damage, tool wear, crop growth/damage, cooking and fuel consumption are
unchanged. Coins and writs remain exempt from decay.

### Monthly upkeep

The writ price includes the first **30 real-world days after founding**. Each
renewal costs **1 silver coin every 30 real-world days**, regardless of claim size.
Activate a stack of spendable silver coins, right-click your **settlement token**
(the marker at the founding site), and choose **Put selected item inside**. The
token is a physical container; coins can be inspected or withdrawn through Open.
Only spendable silver coins can be deposited. Funds are consumed automatically at
each renewal. Manage on the writ shows the token balance and next payment date.

An unpaid settlement keeps its claim for a **seven-day grace period**. Paying
within that period renews it from the original due date. After the grace period,
the settlement dissolves: its claim is released, residents become independent,
and its guards retire. Buildings and physical items remain. The old writ records
the dissolved settlement and cannot be reused. Deposits made after expiry cannot
revive it. Existing settlements receive a fresh 30-day period on first adoption.
Maintenance catches up after downtime and does not charge the same renewal twice.

Activate a mallet or metal hammer for other construction. Leaders place tower, market and
mint foundations; any resident can deliver required materials within reach using
**Construction**. Contributions cannot be withdrawn, and unfinished structures
can be destroyed. Required totals:

- Settlement founding: writ, plus the displayed coin price for a larger claim.
- Watchtower: 2,000 kg brick, 200 kg mortar, 100 kg planks.
- Market stall: 30 kg planks, 0.5 kg large nails.
- Mint: 200 kg brick, 20 kg mortar, 20 kg metal.

Towers belong to settlements. They cover a square extending 40 tiles (160 metres)
in each direction. Touching squares connect, including corner touches; uncovered
holes remain uncovered. Each functioning tower supports `floor(quality / 10)`
guards, from zero to ten, added at most once per ten minutes. Quality below 10
provides no guards. New quality averages the existing crafting-quality roll for
each incorporated contribution, weighted by mass; towers use masonry skill.
Existing towers retain their intrinsic quality (previously 50, giving five slots).
Damage and ordinary repair do not change quality. Guards patrol, respond to crime and attack outlaws and
hostile wildlife. They require no recurring food, equipment or currency upkeep.
Tower repair costs 20 kg brick and 2 kg mortar. Severe damage or thirty days
of effective decay without repair disables protection (120 real-world days when
continuously inside settlement claims); ruined towers remain repairable.

## Optional settlement guard service

There are no free settlement watchmen. A kingdom member's settlement leader can
enable paid guards in **Settlements**. Any resident can prepay at a completed local
market, selecting one of ten guard slots and buying 1–30 days per transaction.
The default server-configurable price is one silver coin per slot per real-world
day (`guard_price`). All fees become physical public treasury coins at that market;
there is no royal share, teleportation, automatic wallet debit or refund.

Each funded slot recruits/replaces one guard, at most one per home per ten minutes.
**Survivors stay when funding expires; empty expired slots receive no replacements.**
Renewal extends the same slot and cannot create an extra guard. Disabling the service
stops new payments without cancelling purchased time. Recruitment pauses during
alarms, capture, or destruction of its guard post. Rebuild a destroyed marker at
its original location with 200 kg brick and 20 kg mortar.

The ten-slot limit is shared across the settlement. A controlling leader may house
an empty garrison at a conquered refuge fort using **Refuge**, or use its original
marker. Choosing a fort does not move the settlement claim. Leaving the sponsoring
kingdom, outlaw status or loss of the chosen fort ends service and recalls guards.

## Automatic kingdoms and leadership

Three lawful settlements, each with at least three active residents, and six
operational towers with capacity for at least one guard must remain connected for
seven real days. Adding settlements or towers does not reset a qualifying network. Formation then happens
automatically; there is no founding button or owner. Each member settlement keeps
its own leader. A distinct account counts as active after seven days of residency
and meaningful economic activity on three days in the preceding fourteen days.
Movement, login and selecting an inventory slot do not establish activity.

Leadership follows the leading settlement's leader. The settlement's score is
active population multiplied by a network-centrality bonus of up to 50%. Centrality
uses shortest paths through connected functioning towers, weighted by other
settlements' active populations. A further multiplier of up to 20% rewards broad
participation: established active residents must contribute on two distinct days
within fourteen days, with at least three qualifying contributors. Completed civic
construction credits its original delivery dates; repairs count only after hostile
damage, excluding damage by the same settlement or kingdom. Work volume does not
multiply credit. Failed foundations and unnecessary repairs do not count.
A challenger must exceed the incumbent by 10%
for seven days, with daily reviews. Ineligible leadership is reconsidered by
settlement maintenance. Population matters more than a tiny settlement's location.

Kingdom identity persists when towers are lost or the network fragments. Kingdoms
never automatically merge. A connected independent settlement may affiliate; a
member may give seven days' departure notice. Thirty days without any active,
protected settlement dissolves a kingdom. Initial names follow the capital;
leaders can publish a name, banner emblem/colour and announcement.

## Physical trade and funds

Mints turn silver metal into coins at 100 coins per kilogram. Coins do not decay.
Stalls hold goods and continue offering them while sellers are offline. Prices
are whole coins. Purchases transfer goods and physical coins atomically.

Kingdom sales tax defaults to 5%, is capped at 10%, and changes after 24 hours'
notice. Integer carry prevents rounding from eliminating tax on small trades.
Twenty percent of tax becomes the reigning leader's earned royal income; the
rest belongs to the kingdom treasury. Seller, royal and treasury stacks remain
at the market where the sale occurred. A change of office does not confiscate
previously earned personal income.

The current leader can collect treasury coins as a parcel, physically transport
it, and deposit it at another market of the same kingdom. Treasury grants become
seller proceeds for the recipient settlement's current leader, held at that
market for collection. Treasury parcels cannot be spent directly. Taking protected
coins through ordinary looting incurs theft; stolen coins are then spendable.

## Crime, outlaws and courts

Assault costs 10 alignment, theft 5, destruction 15, and killing 40. Repeated blows
against the same victim/structure within sixty seconds are one assault/destruction
offence. Killing another player always harms alignment, including self-defence
and killing outlaws. Killing guards also has a cost. Hunting wildlife is exempt.
Lawful self-defence may exempt assault, but never killing.

A player may declare outlaw status or reach it at alignment −100. Settlement
crime burden accumulates using its established active population at the time of
each offence, with a denominator floor of five. Recruitment and expulsion do not
retroactively dilute that burden. An outlaw settlement loses kingdom affiliation;
all its residents become hostile to lawful towers. Its own towers defend residents
against outsiders. Personal or settlement outlaw status requires a court pardon
to reverse; historical events remain recorded.

Established lawful lawkeepers can open public 72-hour proceedings. Required lawful
supporters fall from ten at Lawkeeper 1 to one at Lawkeeper 100. Judge and accused
cannot support a personal pardon. Same-settlement supporters are permitted.
Leader replacement, resident expulsion and kingdom identity changes also need a
majority of the affected established residents/member settlements. An experienced
lawkeeper cannot waive that majority. Pardons restore a lawful baseline and do
not grant immunity to later offences. Recent personal offences and court outcomes
are visible in the panel; the complete event ledger remains in PostgreSQL.

## Attacks and capture

**Attacks are allowed at any time.** There is no declaration, advance notice,
defence window, or offline immunity. Law and alignment consequences still apply.

After all guards are defeated, members of one rival settlement must remain within
two tiles of the tower for fifteen uninterrupted minutes. Every other present
player contests the hold, including another attacking settlement. Guards do not
respawn while a valid capture hold is underway. Leaving, a defender's arrival,
a runtime restart, or a simulation gap resets progress. Offline time never counts.
Capture transfers the tower to the occupying settlement, not an entire kingdom.

## Reinforcements and the starter refuge

An attack, theft or structural-damage incident alarms the nearest defending home
for three minutes after the last incident. Homes cooperate within their settlement
or kingdom; independent settlements coordinate through their players. Up to four
guards travel to an alarm, at most one per donor home. Donors retain two guards,
must be unalarmed, and must connect within two friendly tower links. Travellers
reserve their original slots. Routing and collision continue without observers;
there is no teleportation or offline catch-up movement. Journeys expire after five
minutes and return when alarms end, links fail or allegiance changes.

The starter refuge has eight central guards, four quality-40 towers with four
guards each, and destructible walls with open entrances. Neutral guards have 1.5×
normal health and attack, refill one per home per quiet minute, and repair structures
after thirty quiet minutes. A central capture transfers the refuge and its remaining
neutral towers; previously captured towers retain their owners. Conquered towers
use ordinary rules, and the fort has no free neutral replenishment.

New accounts and default respawns continue at the refuge after conquest. It is a
world site, not an extra population-bearing settlement. Homes, storage, guards and
newcomers have no invulnerability. The Refuge panel shows its current controller.

Bootstrap searches bounded candidate footprints near the map's default spawn and
preserves existing structures and terrain. If none is suitable, the service logs a
warning and requires `application:set_env(yonder, starter_refuge, {X,Y})`; default
spawning continues without a refuge until a valid site is configured. Tests can
explicitly set `starter_refuge` to `disabled`. A created site's identity is durable
and bootstrap never recreates it or automatically moves it after capture.

## Upgrade and verification

Stop the server, run `python3 scripts/world_admin.py migrate` from `server/`, then
restart with matching protocol-35 client and server builds. Migrations 019 and 020 are
additive: civic records, event history, guard species, contributions, refuge identity
and rebuilt marker mappings. Existing settlements start without paid service; tower
quality backfills from its authoritative structure. Deployment records and paid
expiry times survive restarts.
It preserves the existing world. No production/development migration is performed
by the integration tests.

Civic mutations share the existing fenced PostgreSQL inventory transaction and
idempotency receipt. Civic rules are serialized per world on database workers;
movement owners never run these queries synchronously. Maintenance is bounded to
eight combat homes and eight travel/maintenance records per operation. Network evaluation is bounded to 512 towers,
member/child collections to 256 records, and the civic cache to 64 MiB. These are
initial implementation limits, not a claim of large-world load qualification.

Run from the repository root:

```sh
(cd server && rebar3 compile && rebar3 eunit)
python3 server/scripts/test_civic_integration.py
python3 server/scripts/test_combat_integration.py
python3 server/scripts/test_fishing_integration.py
cmake --build client/build -j4
ctest --test-dir client/build --output-on-failure
client/build/bin/yonder_client --civic-demo --frames 5 --screenshot /tmp/kingdoms.bmp
```

The civic integration test uses a disposable PostgreSQL database and exercises
claim separation with rollback, automatic formation, minting, concurrent purchase
replay, tax conservation, physical treasury transport, resident theft, court
quorum, pardons, retained crime history, paid slot expiry and renewal, treasury
payments, refuge bootstrap and conquest, reinforcement slot reservations, blocked
and unobserved travel, live panel recovery and automatic
unscheduled capture with an interrupted hold. Pure tests also
cover capture interruption and restart fencing, population, centrality and delayed
succession. Defaults can be tuned through the `yonder` application's `kingdoms`
configuration map; see `yonder_civic:cfg/1` for keys.

# Written documents, promises and trading

This release requires **protocol 43 on both endpoints** and additive SQL migration
**022_documents.sql**. Deploy the server and client together. Implementation does
not deploy the release or migrate a running production service.

## Making and using materials

The catalogue appends item IDs 305–320 and Writing as skill 28; previous IDs retain
their meaning. Rebuild generated catalogue metadata with
`python3 server/scripts/generate_expansion.py` from the repository root.

Crafting follows the game's normal interaction: activate one item, right-click
the other, and use the existing **Create** or **Craft** submenu. Actions take time,
show the ordinary progress bar, and consume materials on the server. There is no
writing desk, material-crafting window or binding dashboard.

- Activate water (including water inside an expanded container) and right-click
  fibre, or activate fibre and right-click water: **Create → Paper pulp**.
  0.1 kg fibre plus 0.4 L water produces 0.5 kg pulp using Clothmaking. A filled
  carried water container can also be activated as the water source.
- Activate a paper mould and right-click pulp: **Craft → paper**. Each 0.01 kg
  pulp produces one 5 g sheet using Clothmaking. Craft the mould with a crafting
  knife, 0.2 kg plank and 0.02 kg fibre.
- Activate water and right-click charcoal, or charcoal and right-click water:
  **Create → Ink**. Carry 0.01 kg charcoal, 0.01 kg dough, 0.08 L water and an
  empty ink bottle. The action makes 100 mL ink using Writing and fills the empty
  bottle. Failed pulp/ink attempts consume 10% of the ingredients and train the
  relevant skill. Missing ingredients do not consume anything.
- Craft an ink bottle from 0.2 kg clay using Pottery. Blacksmithing makes a nib
  from hot metal on an anvil; Carpentry makes a body from 0.02 kg plank; Writing
  assembles the nib, body and 0.005 kg wax. These are ordinary context recipes.
- Expand a pen, ink bottle, watering can or barrel in inventory and drag the fluid
  row onto another carried fluid container (its row, icon or expanded contents).
  The destination fills and any remainder stays in the source. Loose fluid can
  also be dragged into a container. Pens hold 2,000 microlitres; bottles 100,000.
  Pens are fluid containers: they can hold water, but writing requires ink.
  Empty the water into another container before adding ink. Different fluids
  never mix; matching fluid quality blends by volume. Small amounts display in
  mL to three decimals, including the last microlitre. Ink ages inside its vessel.
  **Refill** remains a shortcut when activating an ink bottle against a pen.
- Carpentry makes bookcases and presses. Bookcases hold up to 60 items and spill
  their contents when destroyed. Books and unfinished bindings are documents,
  not general-purpose containers. A press with an unfinished job cannot be moved.

Activate a pen, right-click inventory paper and choose **Write**. The small paper
editor contains the append-only text field and **Finish**. Existing text is
read-only. **Form contract** instead opens a simple promise form with the player's
name, coin or item terms and **Finish**. There is no repeated promise or allowance
preview. **Finish** submits the terms for server validation; a rejected promise
returns a normal error with the applicable limits and leaves the form editable.
**Read** opens only the text, with page navigation for books.
Finishing starts the normal timed action, then closes the editor after a successful
save. Crafting, copying and binding do not open a reader automatically.

Drafting is free. A committed character, including a space or line break, consumes
one microlitre. The server normalizes NFC and enforces 2,000 Unicode scalar values
and 8 KiB UTF-8 per page. Appends cannot change a committed character, including
by joining a combining mark onto the previous submission. Signed notes cannot be
edited. To dispose of a note, activate it, right-click a campfire, furnace or
brick oven, and choose **Put selected item inside**. Fuel and light the fire as
usual. Paper, contracts, reference copies, books and bindings start burning at
230°C; an undamaged item burns away after about 60 seconds above that temperature.
Existing damage shortens that time. Hot items keep taking damage until they cool
below ignition, including while carried or offline. There is no instant destroy
command. Ordinary legibility damage and destruction rules still apply.

Writing speed improves with Writing and effective pen quality. Ordinary writing
quality depends on paper and ink, without a Writing skill cap. Pen wear and
Writing training scale with committed character count; dividing a passage into
submissions provides no extra Writing progression.

Activate thread and right-click a leather sheet: **Create → book binding**.
The Leatherworking recipe consumes 0.02 kg thread and 0.1 kg leather. The physical
binding is item 320. Activate that binding and right-click written paper, or
activate the paper and right-click the binding, then choose **Bind**. Each action
consumes one loose sheet and appends it as the next page. **Read** on the binding
allows inspection of the current order. **Finish binding** seals its 1–100 pages
into a book; further binding is disallowed. Contracts cannot be bound. Original
passage qualities and page damage are preserved. Each insertion is an atomic,
bounded transaction and the unfinished binding survives reconnects.

Activate a pen and right-click a written document: **Copy**. A small drop slot
appears beside the context click and stays open while dragging from inventory.
Drop blank paper into it to start copying. For a book, set the page number first;
handwriting copies one page per action. Copying a contract uses the existing
forgery rules and penalty, without a separate forge window or success disclosure.
Copies preserve obscured text and consume the pen's actual ink.

Activate a document and right-click a placed press: **Print**. For a loose page,
drop blank paper into the compact slot; bottled ink is consumed. Contracts print
as clearly marked reference copies. For a whole book, carry an empty binding,
one blank sheet per page and enough bottled ink. The press reserves these
materials, snapshots permitted source text privately and processes bounded page
jobs through the normal action bar. **Esc** stops further requests; **Resume
printing** on the press continues the persisted job after interruption or reconnect.
Only the completed book is exposed. Destroying the press loses the unfinished job.

Coin stacks use their context menu's **Split coins** quantity field; activate one
stack and right-click another of the same metal to combine. No coin conversion
or fixed exchange rates are introduced.

## Legibility and decay

For a document with `n` characters, including all pages of a book, the material
requirement is QL 1 up to 50 characters: a short note is readable with QL 1 paper,
pen and ink at Writing 1. From 50 to 200 characters it rises linearly as
`1 + 9 × (n − 50) / 150`, reaching QL 10. Above 200 characters it follows
`10 + 40 × clamp(log(n / 200) / log(100), 0, 1)`, reaching QL 50 at 20,000
characters. Writing skill and pen quality affect speed, not legibility.
Appending or binding uses the total length rather than granting a new short-note
allowance for each passage or page. A passage's effective
quality is its paper/ink minimum reduced by damage. Characters are masked in
proportion to its shortfall using a persisted seed and character position. Opening
or reconnecting cannot reroll the mask. Whitespace remains intact.

Only filtered page text is sent over document-view messages. Item snapshots,
container transfers and trade offers never carry manuscript plaintext or private
contract information. The legal template ignores low issuance quality for
legibility, but damage can obscure it. Promise limits do not change with aging.

Ordinary-item lifetime is multiplied by `0.25 + 1.5 × quality / 100`:
QL 1 gives 26.5%, QL 50 gives 100%, and QL 100 gives 175% of the former lifetime.
Existing accelerating damage, settlement protection, spilling and civic/crop/coin
exceptions remain. Paper, ink, books and the new tools/furniture use the existing
14-day generic item baseline. Ink ages independently of its bottle or pen.
Migration 022 records `quality_decay` in `yonder_rule_epochs`. Elapsed time before
that timestamp uses the former rule; later time uses the quality multiplier,
including offline aging. Never rewrite that timestamp during an upgrade.

## Contracts and forgery

The editor begins “I, <name>, promise to give the holder of this note no less than
…”. Drop an example item to promise its generic type/material, then enter minimum
quality and total kilograms; the example is neither consumed nor reserved.
Alternatively enter whole copper, silver and gold coin counts. The client does
not impose skill or material limits. On **Finish**, the server checks the current
authoritative Lawkeeper skill, paper and ink and validates all terms, then checks
again at completion. Rejection consumes no paper or ink and explains the current
quality and applicable coin or item limits in the error message.

Issuance quality is exactly the minimum of effective paper quality, effective ink
quality and the issuer's civic Lawkeeper skill. Signing trains that same civic
record. Immutable private metadata stores issuer identity, displayed name,
issuance skill, quality and terms.

Allowances at the balance anchors are:

- QL 1: 100 copper, 1 silver, 0 gold; 20 kg at minimum QL up to 10.
- QL 10: 1,000 copper, 10 silver, 0 gold; 40 kg at QL up to 20.
- QL 20: 5,000 copper, 50 silver, 0 gold; 80 kg at QL up to 40.
- QL 40: 10,000 copper, 100 silver, 1 gold; 160 kg at QL up to 50.
- QL 50: 100,000 copper, 1,000 silver, 10 gold; 1,000 kg at QL up to 70.
- QL 100: 1,000,000 copper, 10,000 silver, 1,000 gold; 10,000 kg at QL up to 100.

Interpolate linearly through QL 50. Above that use `t²`, where `t=(QL-50)/50`,
between the QL 50 and 100 endpoints. Round each coin limit down. Mixed promises
must satisfy `sum(amount / metal_limit) <= 1`; zero-allowance metals cannot be
included. These are document limits, **not exchange rates**. Existing prices,
taxes and upkeep remain silver-denominated. Mints produce the selected metal's
coins at 0.01 kg per coin. Split stacks through Materials; activate one stack and
combine with another matching stack using its ordinary context action.

IOUs have no guaranteed value. Repayment is a voluntary trade of the note for
goods or coins. There is no automatic redemption, enforcement or trust score.

To forge, carry a fully readable contract, activate a pen and supply blank paper.
Effective paper and ink quality must meet the source's issuance quality. One
attempt produces one handwritten copy, consumes ink and paper, trains Writing
and records a five-point forgery offence atomically. Probability is
`clamp(0.005, 0.95, 0.5 × (Writing/50)² × 40^(-(issuanceQL-10)/90))`.
It is 50% at Writing 50 versus QL 10 and 5% at Writing 100 versus QL 100.
A successful copy is indistinguishable. A failed one stores a stable clue that
only the named issuer can read. No public authenticity flag, provenance or
success/failure response exists. Completed retries use the saved command receipt,
so they cannot reroll the copy or charge materials/alignment twice.

## Player trade and recovery

Right-click a nearby player and choose **Trade**. Both windows show both offers.
Drag inventory items into your side; enter a coin count for a partial stack or
zero for the whole stack. Other items trade whole, including container contents.
Use **Read document** on either offer to inspect permitted page text. Gifts may
have an empty side.

Each change clears both Finalize checks and increments the offer revision. Both
players must finalize before Accept enables. Frozen offers cannot change; cancel
and begin another trade to revise them. Both players must accept the same
revision. Items stay owned by their original player until the atomic exchange
commits. Reservations block transfer, consumption, editing and equipment changes;
container reservations cover their contents. Decay or combat invalidates the
trade, while the underlying damage still happens. Closing, disconnecting, dying,
leaving reach or changing region ownership cancels an uncommitted session.

Admission bounds a trade to 60 offered roots and 256 affected entity rows, with a
conservative byte check before Finalize and an exact 128 KiB transaction check.
The dedicated SQL projection compares both player snapshots and item revisions,
locks entity identities in order, and uses both ownership fences, including the
adjacent-region case. Both owners hold checkpoint reservations until resolution.
No inventory publication precedes commit. Owner loss discards the volatile trade;
recovery loads either the committed exchange or the unchanged inventories from
PostgreSQL. Random session IDs prevent stale windows from matching a new trade
after a restart. Durable command IDs protect final acceptance and mutations from
network replay.

Private pages, membership and saved print sources live in separate SQL tables.
Binding and print admission have a document-specific 128-row ceiling; ordinary
transactions retain their existing limit. Per-page print completion uses ordinary
limits. The player trade ceiling is enabled only for the dedicated two-player
transaction shape.

## Validation

Run from `server/`:

```sh
rebar3 compile
rebar3 eunit
python3 scripts/test_documents_integration.py
python3 scripts/test_documents_tcp.py
python3 scripts/test_command_integration.py
python3 scripts/test_civic_integration.py
python3 scripts/test_expansion_integration.py
python3 scripts/test_death_integration.py
```

Run from the repository root:

```sh
cmake --build client/build -j6
ctest --test-dir client/build --output-on-failure
```

The document integration fixture upgrades a populated schema-21 world and runs local and adjacent-region exchanges,
partial gold stacks, ordered binding, restart/resume of printing, Lawkeeper
signing and forgery persistence against disposable PostgreSQL. It also discards a
committed cross-region trade acknowledgement, exercises supervised owner recovery,
and verifies SQL receipt replay and rejection of stale transactions without duplication. The two TCP
clients write and replay a note, preview it through a trade, complete a cross-region
exchange and disconnect/reconnect during an uncommitted offer. The actual ImGui
mouse test drags into the trade window and exercises the Finalize/Accept gates,
including attempts to drop into frozen offers. These fixtures never use a player
database. EUnit covers character/byte limits, material limits, probability anchors,
mask persistence, ink depletion/aging, container reservations, coins and decay.

Validation recorded on 2026-09-22:

- Server compilation and all 577 EUnit tests passed.
- The complete client build and all 22 CTest targets passed; protocol, inventory
  drag/drop and asset-preview checks were rerun after the final UI/model edits.
- Disposable PostgreSQL document fixtures passed for local, adjacent-region and
  lost-acknowledgement recovery scenarios, including the populated-world migration,
  context-menu material crafting, incremental binding, interrupted printing and
  handwritten copying, finite fluid transfers and trade reservations.
- The two-client TCP walkthrough passed, including durable writing replay,
  document previews, partial gold exchange, fluid-transfer replay after reconnect
  and disconnect/reconnect cancellation.
- Command recovery, civic transactions, expansion transactions, death recovery,
  asynchronous economy/transfer checks and the two-layout combat TCP test passed.
- `git diff --check` passed. No production database or deployment was changed.

The printing press, bookcase, book, fountain pen and ink bottle now use imported
Meshy T2 Smart Topology models with matching inventory icons. See the
[writing asset record](art/writing/README.md) for polygon budgets, previews,
generation provenance and renderer validation. Other writing items retain their
procedural models and icons.

Material shortages are validated by the server and name the missing ingredient,
required quantity and available quantity (for example, 0.010 kg of dough for ink).
Failed validation consumes nothing and starts no crafting action.

# Written documents, promises and trading

This release requires **protocol 41 on both endpoints** and additive SQL migration
**022_documents.sql**. Deploy the server and client together. Implementation does
not deploy the release or migrate a running production service.

## Making and using materials

The catalogue appends item IDs 305–319 and Writing as skill 28; previous IDs retain
their meaning. Rebuild generated catalogue metadata with
`python3 server/scripts/generate_expansion.py` from the repository root.

- In the writing desk's Materials tab, 0.1 kg fibre and 0.4 L water make 0.5 kg
  pulp using Clothmaking. Activate a paper mould on 0.01 kg pulp to make one
  5 g sheet using Clothmaking.
- Craft a mould with a crafting knife, 0.2 kg plank and 0.02 kg fibre. Craft an
  ink bottle from 0.2 kg clay using Pottery.
- An empty ink bottle, 0.01 kg charcoal, 0.01 kg dough and 0.08 L water make
  100 mL ink using Writing. Material attempts use ordinary crafting success,
  quality rolls and training; failed attempts lose 10% of the ingredients.
- Blacksmithing makes a nib from hot metal on a small anvil. Carpentry makes
  a pen body from 0.02 kg plank. Writing assembles a nib, body and 0.005 kg wax
  into a fountain pen. Generated recipes list exact tool and material requirements.
- Ink bottles hold 100,000 microlitres and pens hold 2,000. Refilling transfers
  actual remaining volume and mixes effective ink quality by volume. Water is
  not accepted as ink. Ink has its own 14-day base decay clock inside the vessel.
- Carpentry makes bookcases and presses. Bookcases are ordinary containers with
  the existing 60-item limit; destroying one spills its contents. Books are not
  containers. An unfinished press cannot be picked up until its job completes.

Activate a pen, right-click paper and choose **Write** or **Form contract**.
**Read** opens the same writing desk. Its slots accept inventory drag-and-drop.
Drafting is free. A committed character, including a space or line break, consumes
one microlitre. The server normalizes NFC and enforces 2,000 Unicode scalar values
and 8 KiB UTF-8 per page. Appends cannot change a previously committed character,
including by joining a combining mark onto the previous submission. Signed notes
cannot be edited. The explicit Destroy action removes a held document.

Writing speed improves with Writing and effective pen quality. Ordinary writing
quality depends on paper and ink, without a Writing skill cap. Pen wear and
Writing training scale with committed character count; dividing a passage into
submissions provides no extra Writing progression.

In **Bind & print**, add written loose pages in order, removing and re-adding a
page to change its position. Binding 2–100 pages costs 0.1 kg leather sheet and
0.02 kg thread, trains Leatherworking, consumes the sheets and fixes their order.
Contracts cannot be bound. The original per-passage qualities and each page's
existing damage remain relevant after binding.

Select a placed press through its context menu. Printing a loose page consumes a
blank sheet and bottled ink. A contract becomes a prominently marked reference
copy with no bearer-note semantics. Whole-book printing consumes all fresh paper,
ink and binding materials when admitted, snapshots the source privately, then
commits one bounded page job at a time. Closing the desk pauses further page
requests after the current page. Return to the press and choose **Resume printing**;
the job survives disconnects and server restarts. Only a finished book becomes an
inventory item. Destroying the press loses the unfinished job and its materials.
Copies contain only the source text that was readable when printing began;
obscured characters cannot be recovered by using better printing materials.

## Legibility and decay

For a document with `n` characters, including all pages of a book, the material
requirement is `10 + 40 × clamp(log(n / 200) / log(100), 0, 1)`. It is QL 10 up to
200 characters and QL 50 from 20,000 characters onward. A passage's effective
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
Alternatively enter whole copper, silver and gold coin counts. Preview displays
the authoritative quality and allowance before signing.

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

- Server compilation and all 568 EUnit tests passed.
- The complete client build and all 22 CTest targets passed; protocol, inventory
  drag/drop and asset-preview checks were rerun after the final UI/model edits.
- Disposable PostgreSQL document fixtures passed for local, adjacent-region and
  lost-acknowledgement recovery scenarios, including the populated-world migration.
- The two-client TCP walkthrough passed, including durable writing replay,
  document previews, partial gold exchange and disconnect/reconnect cancellation.
- Command recovery, civic transactions, expansion transactions, death recovery,
  asynchronous economy/transfer checks and the two-layout combat TCP test passed.
- `git diff --check` passed. No production database or deployment was changed.

The printing press, bookcase, book, fountain pen and ink bottle now use imported
Meshy T2 Smart Topology models with matching inventory icons. See the
[writing asset record](art/writing/README.md) for polygon budgets, previews,
generation provenance and renderer validation. Other writing items retain their
procedural models and icons.

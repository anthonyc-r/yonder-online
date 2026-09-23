# Locks, keys, and lockpicking

Activate a lock and right-click a chest, cupboard, completed door/gate, or
completed boat, then choose **Lock**. A target accepts one lock. Anyone may fit
one, even without its key. Barrels, shelves, bookcases, open doorways, fires,
unfinished structures, and individual ship holds cannot be fitted with locks.
Ship holds use their boat's lock.

Carry a matching key directly in your inventory for implicit access. The key
need not be activated. A key inside a container does not count. Normal access
leaves the lock attached. **Remove lock**, available to key holders, returns the
same lock to inventory. Locked portable containers can be taken and carried
away without a key, but their contents remain protected.

Door keys are checked for each player in both directions. Key holders retain
normal open/close controls; players without a matching key cannot pass even if
someone else has opened the door. Container access and item transfers are also
checked separately for each player, including already-open windows.

Passengers may board locked boats without keys. Only key holders can take the
helm or use cargo, including holds, feed compartments, and loose deck cargo.
Keyless boarding does not claim an empty helm. Passenger rowing remains usable
with an authorized helmsman. Losing the helmsman's last matching key releases
the helm and stops/anchors the boat. Existing animal ownership checks still apply.

## Making locks and keys

Use the normal activated-item Craft menu and progress bar. Quantities below are
iron-equivalent for metal recipes; existing metal densities and working
temperatures apply. Both anvil sizes support these recipes.

- Hot metal on an anvil: **Lock and key**, Blacksmithing difficulty 20,
  30-second base duration, 0.55 kg metal. Produces a 0.50 kg lock and its 0.05 kg
  key together. Each lock has its own permanent match identity.
- Hot metal on an anvil: **Lockpicks**, Blacksmithing difficulty 10,
  15 seconds, 0.05 kg metal.
- Activate a key and right-click clay: **Key mold**, Pottery difficulty 10,
  15 seconds, 0.10 kg clay. The original key remains unchanged.
- Hot metal on a key mold: **Key**, Blacksmithing difficulty 10,
  15 seconds, 0.05 kg metal. Molds are reusable and take one damage on each
  completed casting attempt. Duplicate keys always match the same lock;
  their quality does not change that match.

Normal failure losses, quality rolls, stamina scaling, and anvil wear apply.
No standalone key recipe can invent a match: casting requires a valid mold.
Locks, keys, molds, and lockpicks cannot be combined into stacks.

## Picking

Activate lockpicks and choose **Pick lock** on the locked target. Minimum
Lockpicking is `max(1, ceil(lock quality / 2))`: a quality-80 lock requires
skill 40. The menu shows the required skill and success chance.

Attempts take a base 30 seconds, adjusted by stamina. Success uses the normal
skill formula with the average of Lockpicking and effective pick quality against
the lock's quality. Completed attempts train Lockpicking and wear the picks on
success or failure. Failure leaves the lock unchanged. Cancellation or a changed
lock/activated tool gives no skill or wear.

Success removes the actual lock into the picker's inventory, preserving its
identity, material, quality, condition, and original key match. No key is created.
The recovered lock may be fitted elsewhere without a key. Surviving locks spill
when their host is destroyed. Normal item decay applies while fitted.

## Storage and deployment

Requires matching protocol **45** client and server builds. New item IDs and
recipe/action IDs are append-only. Existing players receive Lockpicking 1;
existing objects remain unlocked. No SQL migration or backfill is required.

Fitted locks have ordinary durable item rows parented to their host. Host
payloads store references separately from accessible contents; building-section
locks are parented to the building root. Fitting, recovery, paired crafting,
destruction, and retries use existing atomic transactions and revision checks.
The server supplies private collision overlays without exposing lock-match IDs.

Validation commands:

- From `server/`: `rebar3 eunit` and `rebar3 compile`.
- From the repository root: `python3 server/scripts/test_locks_integration.py`
  and `python3 server/scripts/test_locks_tcp.py` (disposable PostgreSQL clusters).
- `cmake --build client/build -j 4` followed by relevant `ctest` checks.

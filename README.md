# Yonder Online

Locks, duplicate keys, and blacksmith-crafted lockpicks use ordinary context actions.
Door access is private to each key holder; boat passengers board freely while the
helm and cargo require keys. Requires matching **protocol 45** builds. See
[locks and keys](docs/locks-and-keys.md) for recipes, rules, and validation.

Container storage uses drag-and-drop between inventory and an open container.
Open views refresh after committed changes. Requires matching **protocol 45**
client and server builds; no database migration is needed.

Sandbox MMORPG for PC and Mac. The Erlang server is authoritative; the custom Vulkan client renders replicated state and sends player input.

## Layout

- `server/` — Erlang/OTP 29, rebar3, Ranch TCP
- `client/` — C++17, CMake, Vulkan 1.2 / MoltenVK
- `editor/` — C++17, CMake, SDL2 + Dear ImGui map editor
- `web/` — Rails 8 site (downloads) at [yonder.tonyo.tech](https://yonder.tonyo.tech)
- `protocol/messages.md` — shared binary protocol
- `docs/map-format.md` — crafted `.ymap` terrain files

## Website

Landing page and client downloads. Puma binds **127.0.0.1:3001** so it does not clash with Teacher Planner on 3000. Download buttons link to GitHub Releases on [anthonyc-r/yonder-download](https://github.com/anthonyc-r/yonder-download/releases).

```bash
./web/scripts/deploy.sh
```

## Writing, contracts and player trade

Activate items and right-click their counterparts to craft paper, finite ink and fountain pens; write permanent pages, bind books and
reproduce them at a printing press. Transferable IOUs use civic Lawkeeper skill
and player trust. Nearby players can trade through two Finalize/Accept gates,
including partial copper, silver and gold stacks. Ordinary item decay now scales
with quality. This release requires matching **protocol 46** builds and additive
migration **022**. See [controls, recipes, balancing and recovery](docs/written-documents.md).

## Boats and sailing

Build Rowboats, Small Sailing Boats, Caravels, Carracks and Galleons from a keel
and stem. Fit components one at a time; each planking action consumes **one plank
and two large nails together**, with repeat actions and the action queue supported.
Sail with other players, carry cargo and transport owned animals on larger ships.
Requires matching protocol **37** builds and additive migration **021**. See
[boat gameplay](docs/boats.md) and [migration and validation](docs/boats-validation.md).

## Kingdoms and settlements

Buy a **settlement writ** for 1 silver from the trader at the starting town, then
right-click it to found a settlement or **Manage** it. Keep silver in the settlement
token for upkeep: 1 coin every 30 real-world days, with a seven-day grace period.
Buildings and ground items (including stored contents) inside the claim decay 75% slower.
The default 10×10 claim is free; larger claims cost silver. Settlement management
provides settlement claims, guard towers, automatic kingdom
formation, leadership, physical markets, tax funds and courts. Claims have a
five-tile exclusion buffer; towers project square coverage. Towers can be attacked
and captured at any time, without scheduling or a declaration.

This update requires protocol **35** on both client and server and additive
migrations **019–020**. See [kingdom rules, controls and verification](docs/kingdoms.md).

## Fishing

Protocol 33 adds craftable rods and hooks, automatic bait, Fishing progression,
river/lake/sea species, cooking, and client-only ambient schools. Apply migration
018 and explicitly classify existing water habitats without resetting the world.
See [fishing gameplay, upgrade and verification](docs/fishing.md). Build client,
server and editor together.

## Ambient birds and insects

Shared ambient inland birds, gulls, butterflies, midge swarms, and small crawling
beetles, ladybirds and ants on bark and leaves use the existing
world clock and terrain streams. They add no server entities, simulation ticks,
network messages, or database work. Enable **Ambient birds** and **Ambient insects**
in Graphics; both default to on. This is a client-and-shader update with no
protocol or world migration. See [ambient wildlife](docs/ambient-wildlife.md).

## Combat

Protocol 31 adds the Butchering skill and requires matching client/server builds.
Protocol 30 introduced single-target PvE auto-attacks, Weaponry/Defence skills,
automatic weapon/shield protection and named combat chat. Every animal fights back.
Player-versus-player combat now uses the same Attack menu and automatic combat rules,
including across region boundaries.
See [combat controls and qualification status](docs/combat.md). Rebuild client and
server together; existing worlds are preserved. Hosting tiers remain unqualified.

## Server

Requires Erlang/OTP 27+, rebar3, Python 3, and a running PostgreSQL server.

### Build

```bash
cd server
rebar3 compile
rebar3 eunit   # optional
```

### Terrain update (protocol 23)

Build client, server and editor together. Tiles now span **4 m × 4 m** and each dig
lowers its nearest corner **10 cm**. Walking speed and character/tool sizes stay
in metres; construction pieces span the larger tiles. Stationary turns replicate,
and terrain edits update the height of stationary players.

Stop the server and run `python3 scripts/world_admin.py migrate` from `server/`
before restarting. Migration **014** preserves terrain and bedrock elevations,
including existing edits, while widening storage to 32-bit decimetres. It does
not reset players or world progress. Map format **3** writes these units; formats
1 and 2 remain readable with conversion.

Clay is a separate ground material generated on shallow banks near water. “Dig
clay” requires a clay tile. To add deposits to an existing authored map, regenerate
it with the editor and use the explicit world preparation/publishing workflow
below; restarting keeps the current map and its materials.

### First-time local setup

Run these commands in your normal terminal (Terminal on macOS), not inside the
Erlang shell. Commands below assume you start in the project root.

`createdb` is a command-line tool supplied with **PostgreSQL**, not a script in
this repository or part of rebar3. `createdb yonder` creates an empty database
named `yonder`; PostgreSQL must be running before you use it.

On macOS with Homebrew, install PostgreSQL if you do not already have it, then
start it:

```bash
brew install postgresql@18             # skip if already installed
brew services start postgresql@18
export PATH="$(brew --prefix postgresql@18)/bin:$PATH"
pg_isready -h 127.0.0.1                # should report "accepting connections"
```

The `export` makes PostgreSQL commands available in the current terminal. To
keep them available in new terminals, add that line to `~/.zshrc`. If you already
use a different PostgreSQL installation, start that installation instead.

The server listens on `127.0.0.1:4000` and uses PostgreSQL for accounts, players,
terrain, items and walls. Configure `PGHOST`, `PGPORT`, `PGUSER`, `PGDATABASE` and
`PGPASSWORD` for both the server and administrative commands. Defaults are
localhost:5432, your OS username, and database `yonder`; explicit `{postgres,
#{connection => ...}}` application configuration overrides these defaults.

Compile the server, create the database, apply its schema, and prepare the
initial world:

```bash
cd server
export PGHOST=127.0.0.1
rebar3 compile
createdb yonder
python3 scripts/world_admin.py migrate
python3 scripts/world_admin.py prepare development priv/maps/default.ymap
```

The `prepare` command prints JSON containing a `world_id`. Copy that UUID and
replace `WORLD_UUID_FROM_PREPARE` below with it (do not type the placeholder
literally). Publishing makes this prepared world available to the server:

```bash
python3 scripts/world_admin.py publish WORLD_UUID_FROM_PREPARE
rebar3 shell
```

Leave this terminal running while you play. To connect your built client, open
another terminal in the project root and run:

```bash
./client/build/bin/yonder_client 127.0.0.1 4000 alice alice
```

The first login with a new username creates the account. If you have not built
the client yet, follow the Client build instructions below.

### Subsequent local runs

With PostgreSQL running and the initial setup complete, start the game server
from the project root:

```bash
cd server
rebar3 shell
```

You do not need to create the database or prepare/publish a world on every run.
Apply any new schema migrations explicitly when updating the project.

### Reset the local world and player data

After regenerating `server/priv/maps/default.ymap`, import it explicitly; restarting
alone keeps the existing database world. This resets characters, inventories,
skills, positions and world changes. Login accounts/passwords remain usable;
characters start fresh on their next login. The old world and its player records
remain inactive in PostgreSQL, with a database archive for recovery.

1. Disconnect local clients and stop the local server with `q().` in its Erlang
   shell. Run the following commands in a normal terminal, starting at the project
   root. Use your local PostgreSQL credentials from the setup above (never a
   production database).

   ```bash
   cd server
   export PGHOST=127.0.0.1 PGPORT=5432 PGDATABASE=yonder
   rebar3 compile
   python3 scripts/world_admin.py migrate
   python3 scripts/world_admin.py list
   python3 scripts/world_admin.py prepare development priv/maps/default.ymap
   mkdir -p data/backups
   ```

2. From `list`, copy the `id` and `generation` of the **active** `development`
   world. From `prepare`, copy the new `world_id`. Substitute those values for
   the three uppercase placeholders below:

   ```bash
   python3 scripts/world_admin.py reset OLD_WORLD_UUID OLD_GENERATION NEW_WORLD_UUID \
     "data/backups/local-reset-$(date +%Y%m%d-%H%M%S).dump"
   python3 scripts/world_admin.py list
   python3 scripts/world_admin.py ready
   rebar3 shell
   ```

   The reset writes the archive before activating the replacement. Ensure
   `pg_dump` is on `PATH` (see the Homebrew setup above). If reset reports an
   uncertain outcome, inspect `list` before retrying. The new world should be
   active and the old world inactive. Reconnect the client using your existing
   login to create a fresh character at the new map's spawn.

### Example migration
```bash
rebar3 compile
python3 scripts/world_admin.py migrate
python3 scripts/world_admin.py ready
rebar3 shell
```

### Common setup errors

- **`createdb: command not found`**: PostgreSQL's command-line tools are missing
  from your terminal's `PATH`. Use the Homebrew install and `export` commands
  above; `command -v createdb` shows where the command is installed.
- **Connection refused / server not responding**: start PostgreSQL and check
  `pg_isready -h 127.0.0.1` before retrying.
- **Database `yonder` already exists**: skip `createdb yonder`; do not delete the
  database. Continue with migrations. If a world is already set up, use
  `python3 scripts/world_admin.py list` to inspect it before preparing another.
- **Role does not exist / password authentication failed**: your PostgreSQL
  installation uses different credentials. Set `PGUSER` and, if required,
  `PGPASSWORD` to an existing PostgreSQL user's credentials in the terminal
  where you run both the administrative commands and `rebar3 shell`.

`world_name` in the server configuration selects the published world (default
`development`). Startup checks the schema and loads that world; it never imports,
migrates, resets or deletes data. Existing Mnesia data is left untouched. There is
no legacy-data migration path. See [PostgreSQL operations](docs/postgresql-foundation.md)
for backup, restore and explicit archived resets.

Runtime economic calls, recovery, decay and logout use bounded asynchronous
PostgreSQL completion. Detailed terrain and object chunks load on demand;
protocol 21 retains reconnect-safe commands and paged streaming and adds server-defined crafting/building/farming presentation. The Mnesia adapter
and dependency have been removed. See the [implementation programme](docs/implementation-programme.md)
for verification and the separate hosting qualification gates.

From the shell, a second player without another GUI:

```erlang
yonder_bot:run("bob", "bob").
```

Give items to a logged-in player (inventory updates in the client):

```erlang
yonder_debug:give(alice, rock).
yonder_debug:give(alice, rock, 40.0, 1.0).
yonder_debug:give(alice, stew).
yonder_debug:give(alice, stew, 1.0).
yonder_debug:hurt(alice, right_arm, 20).
yonder_debug:hurt(alice, left_leg, scratch, 2).
yonder_debug:hurt(alice, left_leg, bite, 12).
yonder_debug:hurt(alice, torso, water, 20).
yonder_debug:set_condition(alice, hunger, 80).
yonder_debug:set_condition(alice, temperature, 80).
yonder_debug:kill(alice).
yonder_debug:set_hour(12).
yonder_debug:set_hour(0).
yonder_debug:set_moon(new).
yonder_debug:set_moon(full).
yonder_debug:set_date(1, 1, 13).
yonder_debug:weather(rain).
yonder_debug:weather(rain, 40).
yonder_debug:weather(rain, 255).
yonder_debug:weather(wind).
yonder_debug:weather(alice, rain).
yonder_debug:weather(alice, fog, 20).
yonder_debug:weather(alice, wind, 40, 220).
yonder_debug:weather(clear).
yonder_debug:weather(natural).
```

For player-centred weather, arguments are **player, kind, radius in tiles,
intensity (1–255)**. Omitting intensity uses 180: `weather(alice2, rain, 100)`
changes the radius to 100 tiles, so the rain at the centre stays equally heavy.
To compare strengths while keeping the same area:

```erlang
yonder_debug:weather(alice2, rain, 48, 5).
yonder_debug:weather(alice2, rain, 48, 100).
yonder_debug:weather(alice2, fog, 48, 5).
yonder_debug:weather(alice2, fog, 48, 100).
yonder_debug:weather(alice2, wind, 48, 5).
yonder_debug:weather(alice2, wind, 48, 100).
```

The same calls work on the deployed node. For first-time PostgreSQL provisioning,
fresh-world setup, deployment, backups and recovery, follow the
[deployment guide](docs/deployment.md). Once provisioned, deploy from the project root:

```bash
./server/scripts/deploy.sh
```

The script defaults to `debian@server`, builds on Linux, backs up the old
installation and database, applies migrations explicitly, and starts the game
under systemd using saved PostgreSQL credentials. It does not re-import worlds
or migrate old Mnesia data. Use `--prepare-only` to build and check database
connectivity without stopping the running game.

After deployment, attach a remote console (do not use `attach`; that hijacks the daemon’s stdin):

```bash
ssh -t debian@server '/opt/yonder/bin/yonder remote_console'
```

Do **not** type `q().` — that stops the game node. Leave with **Ctrl-G**, then `q`, then Enter. `./bin/yonder ping` from `/opt/yonder` checks that the release is up.

Or, with the server already listening:

```bash
python3 scripts/slice_check.py alice
```

## Client

The game client uses a custom Vulkan renderer, with MoltenVK on macOS, SDL2
for windows/input and Dear ImGui for the HUD. The minimum GPU feature level is
Vulkan 1.2 with timeline semaphores. See [client build and testing instructions](client/README-vulkan.md).

```bash
cmake -S client -B client/build -DCMAKE_BUILD_TYPE=Release
cmake --build client/build -j
./client/run.sh
# Offline rendering fixture:
./client/run.sh --demo --frames 180 --resize-test --screenshot /tmp/yonder.bmp
# Local authoritative server:
./client/run.sh 127.0.0.1 4000 alice alice
```

The normal client retains login, inventory, crafting/context actions, chat,
combat, containers, movement prediction and paged world streaming. Rendering
extracts immutable mesh instances from the replicated world. Compute shaders
select frustum visibility and tree LODs and populate indirect draws. Three sun
shadow cascades have independent GPU visibility lists. Mesh and texture uploads
are staged into device-local memory; timeline completion controls retirement.

Package using `client/macos/package.sh`, `client/windows/package.ps1`, or
`client/linux/package.sh`. The macOS package includes the Vulkan loader and
MoltenVK. Windows and Linux use the installed graphics driver's Vulkan runtime.
The standalone [renderer lab](client/vulkan/README.md) remains an independent
stress fixture.

## Asset preview

Run `./client/preview.sh` for offline model inspection using the game renderer.
Switch between a mine with mineral faces, complete furnished houses, the item
catalogue, and crop patches at four growth stages;
search assets, fly around, adjust lighting, and reload replacement models.
See [asset preview controls and replacement workflow](docs/asset-preview.md).

## Map editor

Standalone native app (independent of the game client). Craft a map, save a `.ymap`, point the server at it.

```bash
cmake -S editor -B editor/build -DCMAKE_BUILD_TYPE=Release
cmake --build editor/build -j
./editor/build/bin/yonder_map_editor server/priv/maps/default.ymap
```

New map sets width and height independently (default 512×512). Generate fills the canvas from seed and sliders; then paint height and material, click spawn, and save. Format: [`docs/map-format.md`](docs/map-format.md). Restart the server to load a new file.

Generated coastlines keep an open-water margin around the map. Rivers adds connected lowland channels and tributaries leading to existing water; Lakes controls separate basins. The number of available river routes depends on the terrain. Regenerate to apply generator changes to an existing map.

Run the generator regression checks with `ctest --test-dir editor/build --output-on-failure` after building the editor.

## Vertical slice

1. Start the server (`rebar3 shell` in `server/`).
2. Launch two clients (or one client and `yonder_bot:run/2`).
3. Forage sticks, craft a wall, drop an item, place the wall on an edge.
4. Restart the server: walls, ground items, and skills persist.


The crafting, building and farming expansion uses protocol 21 and SQL migration
013. Build the server and client together; older clients are rejected at the
handshake. See [gameplay, metal variants and persistence](docs/crafting-building-farming.md),
[recipe reference](docs/expansion-recipes.md), and [required model manifest](docs/required-models.md).
Regenerate the catalogue and presentation metadata with
`python3 server/scripts/generate_expansion.py`. Gameplay values are emitted only
into Erlang; client metadata contains asset names and dimensions. Deployment is
separate from building and testing these changes.


### Underground mining (protocol 24)

Persistent tunnels, finite mineral deposits, prospecting, maintained supports and
cave-ins are enabled by default. The additive
SQL migration is `015_mining.sql`; build client and server together. See
[the mining guide](docs/mining.md) for gameplay, configuration and verification.
Surface ore foraging and existing smelting recipes remain available.

Terrain walking, automatic climbing, stamina exhaustion, and fall damage are described in [terrain movement](docs/locomotion.md). Protocol 32 requires matching client and server builds; existing saves upgrade without SQL changes.

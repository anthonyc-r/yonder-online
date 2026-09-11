# Yonder Online

Sandbox MMORPG for PC and Mac. The Erlang server is authoritative; the Ogre3D client is a dumb renderer and input sender.

## Layout

- `server/` — Erlang/OTP 29, rebar3, Ranch TCP
- `client/` — C++17, CMake, Ogre 14.5
- `editor/` — C++17, CMake, SDL2 + Dear ImGui map editor
- `web/` — Rails 8 site (downloads) at [yonder.tonyo.tech](https://yonder.tonyo.tech)
- `protocol/messages.md` — shared binary protocol
- `docs/map-format.md` — crafted `.ymap` terrain files

## Website

Landing page and client downloads. Puma binds **127.0.0.1:3001** so it does not clash with Teacher Planner on 3000. Download buttons link to GitHub Releases on [anthonyc-r/yonder-download](https://github.com/anthonyc-r/yonder-download/releases).

```bash
./web/scripts/deploy.sh
```

## Combat

Protocol 31 adds the Butchering skill and requires matching client/server builds.
Protocol 30 introduced single-target PvE auto-attacks, Weaponry/Defence skills,
automatic weapon/shield protection and named combat chat. Every animal fights back.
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

Requires CMake 3.16+ and a C++17 compiler. Ogre 14.5 is fetched and built on first configure (slow).

Socket reads and queued writes run on a dedicated client worker, independently
of rendering. The render thread still decodes messages with bounded budgets and
applies world updates, including one terrain message per frame. Incoming raw
bytes have a 16 MiB limit to absorb loading stalls; outgoing bytes retain their
64 KiB limit. Sustained overload beyond those bounds still disconnects. Closing
or reconnecting joins the worker and discards the old connection's bytes.

Surface walking predicts locally and reconciles sequenced server positions by
replaying recent inputs. Prediction uses the default normal/exhausted speeds and
loaded wall, closed construction-section and tree collisions, with at most 250 ms
of speculative movement. Mining movement remains server-driven. Held inputs
refresh at 20 Hz on the socket worker; direction changes and stops are immediate
on its next wakeup. Focus loss, chat, respawn and reconnect clear held inputs.
A full second without fresh application input sends a stop rather than walking
indefinitely through a frozen frame.

### Build

```bash
# macOS: Homebrew cmake, or a portable cmake under tools/
cmake -S client -B client/build -DCMAKE_BUILD_TYPE=Release
cmake --build client/build -j
```

### macOS app

`client/build/bin/Yonder.app` is a portable client (Ogre, SDL, assets). It does not include the Erlang server. Package a zip for other Macs:

```bash
./client/macos/package.sh
# dist/Yonder.app and dist/Yonder-macos.zip
```

The Finder icon is generated from `client/macos/Yonder.png`. The first time on another Mac, right-click the app and choose Open (ad-hoc signed; not notarized).

### Windows zip

Windows packages are built on GitHub Actions (Ogre does not cross-compile from macOS). Run **Actions → Package Windows client**, then download the `Yonder-windows` artifact.

Unzip and run `Yonder/Yonder.exe`. SmartScreen may warn on the first launch (unsigned); choose More info → Run anyway. Double-click connects to the public server and shows the login screen; pass `host port username password` to skip that screen.

On a Windows machine with VS 2022 and CMake:

```powershell
.\client\windows\package.ps1
# dist/Yonder and dist/Yonder-windows.zip
```

### Linux archive

Run **Actions → Package Linux client**, then download the `Yonder-linux` artifact.
Client changes also trigger this workflow automatically. It builds on Ubuntu
22.04 x86-64 and checks the relocated archive with Mesa software rendering.

Extract the artifact zip to get the tarball, then:

```bash
tar -xzf Yonder-linux-x86_64.tar.gz
./Yonder-linux/Yonder
```

The login screen defaults to the public server. Requires Ubuntu 22.04 or newer,
an X11 desktop or XWayland, and OpenGL 3.3 graphics drivers. Ogre, SDL2, plugins,
and assets are bundled; the system C/C++ runtimes and graphics drivers come from the
host. Settings and logs live in `~/.yonder`. Other distributions and native
Wayland are not yet validated.

To build on Ubuntu:

```bash
sudo ./client/linux/install-deps.sh
./client/linux/package.sh
# dist/Yonder-linux and dist/Yonder-linux-x86_64.tar.gz
./client/linux/check-package.sh dist/Yonder-linux-x86_64.tar.gz
```

Linux packaging uses `client/build-linux` by default; override with
`YONDER_BUILD_DIR`. The checker runs the real executable's `--smoke-test` mode
under Xvfb, from a path containing spaces and an unrelated working directory,
with a read-only package and isolated settings. It checks library resolution,
initialization, five rendered login-screen frames, and clean shutdown without
connecting to the server.

### Run

For local development, start the server first, then:

```bash
./client/build/bin/yonder_client 127.0.0.1 4000 alice alice
```

Args: `host port username password`. First login with a new username registers the account. The macOS `.app` connects to the public server and shows a login screen; pass all four args to skip that screen.

On macOS, the default 1280×720 window renders the **3D scene at 1280×720** while
rendering the **UI at native Retina resolution (2560×1440)**. A compositor
upscales only the world, then draws the HUD with a font rasterized at native
density. UI zoom (`[` / `]`) controls logical size independently of density;
saved panel positions and sizes migrate when display density changes. Reflections
follow the lower scene resolution. Resizing changes both targets proportionally.
VSync and 4× MSAA remain enabled. Non-Retina windows use direct scene rendering.

### Rendering performance checks

Build the optional checks with the existing Release configuration:

```bash
cmake -S client -B client/build -DCMAKE_BUILD_TYPE=Release -DYONDER_BUILD_PERF_TESTS=ON
cmake --build client/build --target yonder_tree_picking_test yonder_render_benchmark -j
ctest --test-dir client/build --output-on-failure
# macOS OpenGL benchmark; pass the directory containing Ogre's renderer and codec plugins.
./client/build/bin/yonder_render_benchmark ./client/build/_deps/ogre-build/lib/macosx
# Also exercise steep slopes and all five blended terrain materials:
./client/build/bin/yonder_render_benchmark ./client/build/_deps/ogre-build/lib/macosx --slopes
# Isolate tree contact shadows on sand and check shadow-depth precision:
./client/build/bin/yonder_render_benchmark ./client/build/_deps/ogre-build/lib/macosx --shadows
```

The picking check compares the tree acceleration structure with exhaustive triangle
intersections. The offline benchmark opens a temporary window and walks a fixed route
through 324 trees with shadows, foliage, and water reflections enabled. It reports
mean, 95th-percentile, and worst frame/update times after warmup, then exercises tree
removal, stump updates, terrain edits, unloading, and snapshot reset. It writes an Ogre
log and screenshot to the system temporary directory and never connects to a server.
Compare runs on the same machine and framebuffer resolution; these synthetic timings are
not a substitute for profiling the live map and chunk streaming.

Use `--forest` for dense woodland: **one tree per tile**, 9,216 trees across nine
chunks, in a 1280×720 window at content scale 1. After 45 warmup frames it measures
240 stationary frames and 240 walking frames separately, with VSync off and
4× MSAA. Output includes the actual framebuffer dimensions, frame-time
percentiles, and average triangles/draw batches. Screenshots are captured after
timing to avoid GPU readback stalls contaminating subsequent frames. On macOS,
`--forest-retina` repeats this scene at content scale 2 (2560×1440 on Retina)
for comparison with the old default. Other modes keep their existing resolution.

```bash
./client/build/bin/yonder_render_benchmark ./client/build/_deps/ogre-build/lib/macosx --forest
./client/build/bin/yonder_render_benchmark ./client/build/_deps/ogre-build/lib/macosx --forest-retina
```

The separate `yonder_display_test` runs the production client and HUD offline in
a one-tree-per-tile forest. It verifies native single-pixel UI detail, world and
reflection dimensions, MSAA, mouse coordinates, saved layout scaling, repeated
resize, and copy orientation/colour against direct rendering. It reports frame
times with the HUD included and writes `yonder-display.png` in the system temp
directory. Run it from a temporary working directory: it uses a local
`display-test-config` fixture instead of your saved client settings.

```bash
cmake --build client/build --target yonder_display_test -j
# From a temporary directory, using absolute paths:
/path/to/yonder-online/client/build/bin/yonder_display_test /path/to/yonder-online/client/build/_deps/ogre-build/lib/macosx
# Force a non-Retina window on macOS to check the direct-rendering path:
/path/to/yonder-online/client/build/bin/yonder_display_test /path/to/yonder-online/client/build/_deps/ogre-build/lib/macosx --standard
```

Tree detail distances are specified in metres, independently of tile size:
high detail to 12 m, medium detail to 28 m, low-detail meshes to 80 m, then baked
cards. Hysteresis retains the previous level near a boundary; meshes can remain
to 88 m while leaving. Tree count, picking and collision geometry are unchanged.

For atmospheric rendering, run the same executable with `--atmosphere`:

```bash
./client/build/bin/yonder_render_benchmark ./client/build/_deps/ogre-build/lib/macosx --atmosphere
```

This renders a fixed lake and mountain scene in clear daylight, moonless/moonlit
night, sunset, fog, rain, wind, levels 5 versus 100, and returning clear weather. It checks climate fog
uniforms after actual draws (including water reflections), verifies clear-air
visibility and dark nighttime fog, and saves `yonder-atmosphere-*.png` captures in
the system temporary directory. Fog colour and height parameters are custom climate
uniforms; do not bind them to Ogre's `ACT_FOG_*` auto constants, which use a different
packing and can replace them with a material pass's white fog defaults.

Use `--distant` to render a 3 km valley through the coarse distant mesh and a
streamed 3×3 window of detailed chunks. It captures daylight, sunset, and night
views, then unloads and reloads an edge of the window. The check verifies the
textured shader path and reads back the mesh to check that fine/coarse boundary
samples meet. Captures are named `yonder-distant-*.png` in the system temporary
directory. Distant surface shading adds broad meadow/mineral colour variation
from 40–220 m and gradually filters fine bump detail over 60–320 m.
Unloaded forest also uses a mipmapped occupancy texture to shade unresolved
canopies independently of terrain patch size. It preserves clearings and uses
about 341 KiB for an 8192-tile map, with no additional terrain triangles or draw
calls. The fixed 4096-card budget reserves distant silhouettes and fills the
transition ring with up to 48 cards per leaf. `--distant` also captures an elevated
forest before/after canopy shading and checks mipmaps, empty occupancy, zone
reset, stable geometry/draw counts, and comparative frame times.

Use `--trees` to compare pine billboards from front, diagonal, and side views,
cross the mesh/card transition, and check nighttime and distant occupancy cards.
It verifies visible crowns, needle coverage across mipmap levels, and bark
brightness across the mesh/card boundary, and saves `yonder-tree-card-*.png` in
the system temporary directory.
Pine cards face each render camera and use a 512×1024 silhouette baked once from
the shipped mesh at startup, with alpha coverage preserved in its mipmaps.
Their lighting uses a vertical proxy normal and the mesh's roughness, without
additional backlighting that would make distant trunks glow through the forest.

Use `--streaming` to repeatedly load and unload a 256-tree chunk beside a dense
forest on a 512×512 map. It reports chunk application, peak and total update
times, and peak frame time including chunk application. It also compares cold
and cached distant tree rebuilds, verifies that remote loads leave nearby trees
alone, and checks cached placement against a full rebuild after seam edits,
chunk replacement/unloading, occupancy changes, and zone reset. Chunk streaming
invalidates tree placement only around changed ground; distant cards reuse their
GPU object and cache planting positions across changes to the loaded area.
Ground sampling uses cached corner coverage, and unchanged terrain seams retain
their height, normal, and material data. Distant terrain reuses its GPU buffers.
The scenery refresh can defer one frame after chunk construction so the two
uploads do not stack; continuous arrivals still make progress every other frame.

Use `--water` with the same benchmark to check water transparency. It renders the
production shader against contrasting backgrounds at depths from 0.25 to 50 metres,
viewed overhead and at a low angle. The checks require transparent shallows and
progressively obscure the lakebed, with less than 3% transmission at 5 metres and
less than 0.5% at 15 metres. Water absorption uses depth in metres and the refracted
viewing angle; deep-water transparency must not have a fixed minimum. The same
check uses a uniform reflection texture to verify that its edges do not brighten
relative to its centre as the projected reflection coordinates change.

### Controls

| Input | Action |
|-------|--------|
| WASD | Move |
| Left-click drag | Look around |
| Hover | Highlight the tile, edge, wall, item, or player under the cursor |
| Right-click | Ask the server for actions on the highlighted thing, then show that menu |
| Enter | Open chat, or send if already typing |
| Esc | Close chat or menu, or quit |
| 0 | Activate the hand (no item) |
| 1–9 | Activate inventory slot |
| Click / double-click inventory row | Highlight / activate that item (double-click again for the hand) |
| Drag inventory item onto a body hand | Move the item from inventory into that hand; either hand accepts any intact carried item |
| Drag held item back to inventory | Put it away (also available by right-clicking the hand slot) |
| Right-click inventory row | Actions for that item (uses the activated item) |
| Top bar Inventory / Skills | Toggle those windows |
| I | Toggle inventory list |
| K | Toggle skills list |
| F / C / G / R / Q | Shortcuts: forage (highlighted tile, within one tile), craft, drop, place, dig (dig needs an activated shovel) |

## Map editor

Standalone native app (not the Ogre client). Craft a map, save a `.ymap`, point the server at it.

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

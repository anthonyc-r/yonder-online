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

## Server

Requires Erlang/OTP 27+ and rebar3.

### Build

```bash
cd server
rebar3 compile
rebar3 eunit   # optional
```

### Run

```bash
cd server
rebar3 shell
```

Listens on `127.0.0.1:4000` and uses PostgreSQL for accounts, players, terrain,
items and walls. Configure `PGHOST`, `PGPORT`, `PGUSER`, `PGDATABASE` and
`PGPASSWORD` for both the server and administrative commands. Defaults are
localhost:5432, your OS username, and database `yonder`; explicit `{postgres,
#{connection => ...}}` application configuration overrides these defaults.

Before the first run, create the database and explicitly prepare a world:

```bash
createdb yonder
python3 scripts/world_admin.py migrate
python3 scripts/world_admin.py prepare development priv/maps/default.ymap
python3 scripts/world_admin.py publish WORLD_UUID_FROM_PREPARE
rebar3 shell
```

`world_name` in the server configuration selects the published world (default
`development`). Startup checks the schema and loads that world; it never imports,
migrates, resets or deletes data. Existing Mnesia data is left untouched. There is
no legacy-data migration path. See [PostgreSQL operations](docs/postgresql-foundation.md)
for backup, restore and explicit archived resets.

The PostgreSQL cutover is still being hardened: runtime economic calls currently
wait for storage and the world retains the complete map. These are not capacity
claims. The Mnesia adapter and dependency have been removed; gameplay fixtures
and the TCP/callback load harnesses all use PostgreSQL.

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

The same calls work on the deployed node. Before deploying, provision PostgreSQL,
apply schema migrations explicitly, and prepare/publish the configured world.
The game daemon needs the same database connection settings as the administrative
commands. See [deployment status and prerequisites](docs/deployment.md).
`server/scripts/deploy.sh` still builds, stops, extracts and restarts directly;
it does not provision PostgreSQL, migrate schemas, drain sessions or implement
rollback. Those deployment improvements remain pending.

After deployment, attach a remote console (do not use `attach`; that hijacks the daemon’s stdin):

```bash
ssh -t debian@51.195.216.102 '/opt/yonder/bin/yonder remote_console'
```

Do **not** type `q().` — that stops the game node. Leave with **Ctrl-G**, then `q`, then Enter. `./bin/yonder ping` from `/opt/yonder` checks that the release is up.

Or, with the server already listening:

```bash
python3 scripts/slice_check.py alice
```

## Client

Requires CMake 3.16+ and a C++17 compiler. Ogre 14.5 is fetched and built on first configure (slow).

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

### Run

For local development, start the server first, then:

```bash
./client/build/bin/yonder_client 127.0.0.1 4000 alice alice
```

Args: `host port username password`. First login with a new username registers the account. The macOS `.app` connects to the public server and shows a login screen; pass all four args to skip that screen.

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
Compare runs on the same machine and window resolution; these synthetic timings are
not a substitute for profiling the live map and chunk streaming.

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

Use `--distant` to render a 1.5 km valley through the coarse distant mesh and a
streamed 3×3 window of detailed chunks. It captures daylight, sunset, and night
views, then unloads and reloads an edge of the window. The check verifies the
textured shader path and reads back the mesh to check that fine/coarse boundary
samples meet. Captures are named `yonder-distant-*.png` in the system temporary
directory. Distant surface shading adds broad meadow/mineral colour variation
from 40–220 m and gradually filters fine bump detail over 60–320 m.

Use `--trees` to compare pine billboards from front, diagonal, and side views,
cross the mesh/card transition, and check nighttime and distant occupancy cards.
It verifies visible crowns in the rendered image and needle coverage across
mipmap levels, and saves `yonder-tree-card-*.png` in the system temporary directory.
Pine cards face each render camera and use a 512×1024 silhouette baked once from
the shipped mesh at startup, with alpha coverage preserved in its mipmaps.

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
| Click inventory row | Activate that item (click again for the hand) |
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

## Vertical slice

1. Start the server (`rebar3 shell` in `server/`).
2. Launch two clients (or one client and `yonder_bot:run/2`).
3. Forage sticks, craft a wall, drop an item, place the wall on an edge.
4. Restart the server: walls, ground items, and skills persist.

# Yonder Online

Sandbox MMORPG for PC and Mac. An authoritative Erlang server persists the world
in PostgreSQL; a C++ client renders it with Vulkan / MoltenVK.

This README covers development, diagnostics and releases. Run shell commands from
**the repository root** unless a block explicitly changes directory. Erlang
commands belong in the running server's console, including the final `.`.
Build client and server from the same revision when changing the wire protocol.

- [Client: run, preview and debug](#client)
- [Map generation and editor](#map-generation-and-editor)
- [Server: setup, world administration and debug commands](#server)
- [Server tests and load tools](#server-tests-and-load-tools)
- [Website](#website)
- [Launcher](#launcher)
- [Packaging, deployment and publishing](#packaging-deployment-and-publishing)


## Screenshots

![screen 1](./screenshots/1.jpg)
![screen 2](./screenshots/2.jpg)
![screen 3](./screenshots/3.jpg)
![screen 4](./screenshots/4.jpg)


## Repository

- `client/` — C++17, CMake, SDL2, Dear ImGui and Vulkan 1.2; MoltenVK on macOS.
- `server/` — Erlang/OTP, rebar3, Ranch TCP and PostgreSQL.
- `editor/` — native map editor and command-line `.ymap` generator.
- `shared/` and [protocol/messages.md](protocol/messages.md) — shared definitions and wire protocol.

## Client

Requires CMake 3.24+, a C++17 compiler, Git, Python 3.9+, Vulkan headers/loader,
and `glslangValidator` (or `glslang`). The GPU must support Vulkan 1.2,
tessellation and timeline semaphores. Use a Vulkan SDK on macOS/Windows;
macOS also needs MoltenVK. On Ubuntu, install build dependencies with
`sudo ./client/linux/install-deps.sh`. CMake fetches the remaining dependencies,
including the pinned Slang shader compiler.

### Build and run

```bash
./client/run.sh                             # Configure, build and open the client
./client/run.sh 127.0.0.1 4000               # Connect to your local server
./client/run.sh 127.0.0.1 4000 alice alice   # Also supply test credentials
```

Development builds default to `127.0.0.1:4000`; packaged clients use their bundled
server settings. For a local game, complete [server setup](#first-time-local-setup)
first. The first login with a new username creates an account. Positional
credentials are convenient for local test
accounts but are visible in your shell history and process list.

To build all targets, including checks and performance fixtures, or launch without
rebuilding:

```bash
cmake -S client -B client/build -DCMAKE_BUILD_TYPE=Release
cmake --build client/build -j
./client/build/bin/yonder_client 127.0.0.1 4000
./client/build/bin/yonder_client --help
```

`YONDER_BUILD_DIR` selects another build directory for the wrapper;
`YONDER_BUILD_TYPE=RelWithDebInfo` enables debug symbols. Set `VULKAN_SDK` before
configuring if CMake cannot find the SDK. See
[client build and renderer reference](client/README-vulkan.md) and
[shader development](client/src/render/shaders/README.md).

### Offline previews and captures

These run without a game server or account:

```bash
./client/preview.sh                         # Furnished building preview
./client/preview.sh items
./client/preview.sh mine
./client/preview.sh farming
./client/preview.sh equipment
YONDER_SETTINGS_DIR=/tmp/yonder-render-check ./client/run.sh --demo --validation \
  --frames 180 --resize-test --screenshot /tmp/yonder.bmp
```

`--help` lists all preview scenes and focus options. `YONDER_SETTINGS_DIR` isolates
settings and HUD layout; `--render-scale 0.5` tests FSR 2 at 50% render scale.
`--validation` requires the Vulkan validation layers.

For deterministic trailer clips, install FFmpeg (or use a Python environment with
`imageio-ffmpeg`):

```bash
./client/render-trailer.sh --output /tmp/yonder-trailer
./client/render-trailer.sh --help
```

The default exports six 1080p H.264 clips. Use `--shots forest-walk sailing` to
select shots, or `--codec prores` for editing footage.

### Tests, GPU diagnostics and performance

After building all targets:

```bash
ctest --test-dir client/build --output-on-failure
./client/debug-gpu.sh 127.0.0.1 4000
./client/debug-gpu.sh --help
python3 client/scripts/render_perf_suite.py --label local --output /tmp/yonder-perf \
  --cases forest walk water
```

The GPU wrapper builds with debug symbols and enables validation. It prints a
temporary report directory containing client/frame logs, build metadata and shader
binaries. `YONDER_GPU_TRACE_DRAWS=1` adds draw tracing;
`YONDER_GPU_CAPTURE=1` requests a Metal capture on macOS.
The performance suite renders offline at 2560×1440 and writes logs, CSV traces and
a JSON summary; add `--captures /tmp/yonder-perf-images` for screenshots.

Graphical checks such as `client/build/bin/yonder_gpu_test` and
`client/build/bin/yonder_client_integration_test` run separately from CTest and
require a display and validation layers. On macOS pass the Vulkan loader dylib
as their first argument; configure `VK_DRIVER_FILES` and `VK_LAYER_PATH` for your
SDK as described in the [client reference](client/README-vulkan.md#checks).

## Map generation and editor

Requires CMake, a C++17 compiler and zlib. The GUI build fetches SDL2 and Dear ImGui.
Build both tools:

```bash
cmake -S editor -B editor/build -DCMAKE_BUILD_TYPE=Release
cmake --build editor/build -j
ctest --test-dir editor/build --output-on-failure
```

### Generate a development map

Generated maps are local data; `server/priv/maps/default.ymap` is ignored by Git
and is **not included in a fresh checkout**.

```bash
mkdir -p server/priv/maps
./editor/build/bin/yonder_map_generator server/priv/maps/default.ymap 512 512 1
```

Arguments are `OUTPUT.ymap WIDTH HEIGHT TERRAIN_SEED`. Dimensions are in 4 m tiles;
512×512 is 2.048 km square. Generating or saving a map does not replace the running
world: import it through [world administration](#world-administration).

### GUI editor

```bash
./editor/build/bin/yonder_map_editor server/priv/maps/default.ymap
```

To create an editable map, choose dimensions, **New map**, then **Generate**;
adjust terrain/materials and spawn, then save. Large maps use a bounded preview
and **Export full map** to write the full terrain. Maps exported by the standalone
generator also open as read-only overviews; create a new map to edit terrain.

The GUI executable also has noninteractive commands for generating and inspecting
small, editable maps:

```bash
./editor/build/bin/yonder_map_editor --generate /tmp/yonder-editable.ymap 512 512 1
./editor/build/bin/yonder_map_editor --check /tmp/yonder-editable.ymap
```

For command-line generation without GUI dependencies, use a separate build:

```bash
cmake -S editor -B editor/build-headless -DCMAKE_BUILD_TYPE=Release -DYONDER_BUILD_EDITOR=OFF
cmake --build editor/build-headless --target yonder_map_generator -j
```

### Large maps and saved history

The checked-in canonical history is for a 32,000×32,000 tile (128 km square) world.
This export is much larger than the development map; choose a separate output:

```bash
./editor/build/bin/yonder_map_generator /tmp/yonder-128km.ymap 32000 32000 1 \
  --history-from server/priv/history/yonder.yhistory
```

Use `--history HISTORY_SEED auto` to generate history at the map's default site
density, or supply an explicit site count. `--save-history /tmp/candidate.yhistory`
saves a reusable asset and text chronicle; adding `--history-only` skips map export.
Saved history must match the map dimensions. Preserve the canonical asset; see
[its README](server/priv/history/README.md) and
[terrain settings manifest](server/priv/history/yonder.manifest.json).

## Server

Use Erlang/OTP 29 and rebar3 to match the CI toolchain, plus Python 3 and PostgreSQL
with its command-line tools (`createdb`, `pg_dump`, `pg_restore`, `pg_isready`).
The local server binds `127.0.0.1:4000` by default.

### First-time local setup

On macOS, if PostgreSQL is not already installed and running:

```bash
brew install postgresql@18
brew services start postgresql@18
export PATH="$(brew --prefix postgresql@18)/bin:$PATH"
pg_isready -h 127.0.0.1
```

Keep PostgreSQL's `bin` directory on `PATH` in subsequent terminals too. If using
another installation, start it and use its tools instead.

Server and administration tools read `PGHOST`, `PGPORT`, `PGUSER`, `PGDATABASE`
and `PGPASSWORD`. Defaults are `127.0.0.1:5432`, your OS username, database `yonder`
and an empty password. Explicit application `postgres.connection` configuration
overrides these server defaults. Local settings are in
[server/config/sys.config](server/config/sys.config).

First [generate a development map](#generate-a-development-map), then:

```bash
export PGHOST=127.0.0.1 PGPORT=5432 PGDATABASE=yonder
# Set PGUSER and PGPASSWORD here if your PostgreSQL installation needs them.
(cd server && rebar3 compile)
createdb yonder
python3 server/scripts/world_admin.py migrate
python3 server/scripts/world_admin.py prepare development server/priv/maps/default.ymap
```

Copy the `world_id` from the JSON output and replace `WORLD_UUID_FROM_PREPARE`
below with that UUID:

```bash
python3 server/scripts/world_admin.py publish WORLD_UUID_FROM_PREPARE
(cd server && rebar3 shell)
```

Leave the shell running and launch a local client in another terminal. `world_name`
in the server config selects the published world (`development` by default).
Startup checks the schema and loads that world; it does not migrate or import it.

### Subsequent runs

With PostgreSQL running, start the server:

```bash
(cd server && rebar3 shell)
```

When an update adds migrations, stop the server, compile, migrate and check schema
readiness before restarting:

```bash
(cd server && rebar3 compile)
python3 server/scripts/world_admin.py migrate
python3 server/scripts/world_admin.py ready
(cd server && rebar3 shell)
```

Exit a **local development** Erlang shell with `q().`. Keep the same PostgreSQL
environment in the terminal used to start the server.

### World administration

Run these in a normal terminal, using the intended database credentials:

```bash
python3 server/scripts/world_admin.py --help
python3 server/scripts/world_admin.py list
python3 server/scripts/world_admin.py ready
mkdir -p server/data/backups
python3 server/scripts/world_admin.py backup "server/data/backups/world-$(date +%Y%m%d-%H%M%S).dump"
```

`ready` checks schema readiness; `list` shows published and prepared worlds.
`prepare NAME MAP` imports an inactive candidate. Use `publish UUID` for the
initial world; replace an existing world with the archived reset below.
`restore ARCHIVE NEW_DATABASE` restores into a new database and refuses an existing
one. `--pg-bin /path/to/postgresql/bin` can precede the subcommand if tools are not
on `PATH`.

To **reset a local development world**, disconnect clients and stop the server,
regenerate the map, and run:

```bash
python3 server/scripts/world_admin.py list
python3 server/scripts/world_admin.py prepare development server/priv/maps/default.ymap
mkdir -p server/data/backups
```

From `list`, take the active world's `id` and `generation`; from `prepare`, take
the replacement `world_id`. Substitute them for the three placeholders:

```bash
python3 server/scripts/world_admin.py reset OLD_WORLD_UUID OLD_GENERATION NEW_WORLD_UUID \
  "server/data/backups/local-reset-$(date +%Y%m%d-%H%M%S).dump"
python3 server/scripts/world_admin.py list
python3 server/scripts/world_admin.py ready
```

Reset archives the database before activating the replacement. Characters,
inventories and world progress start fresh on next login; accounts remain usable,
and old world records stay inactive. Inspect `list` before retrying an uncertain
reset. Restart the server only after checking the active world.

### Gameplay debug console

Run in `rebar3 shell` with `alice` logged in. Replace `alice` with your test
username; atom, string and binary usernames are accepted.

```erlang
%% Inventory: type, optional quality, optional weight.
yonder_debug:give(alice, rock).
yonder_debug:give(alice, rock, 40.0, 1.0).
yonder_debug:give(alice, crude_knife).
yonder_debug:give(alice, stew, 80.0).

%% Conditions, damage and movement.
yonder_debug:set_condition(alice, hunger, 80).
yonder_debug:set_condition(alice, temperature, 50).
yonder_debug:hurt(alice, right_arm, 20).
yonder_debug:hurt(alice, left_leg, scratch, 2).
yonder_debug:hurt(alice, left_leg, bite, 12).
yonder_debug:hurt(alice, torso, water, 20).
yonder_debug:kill(alice).
yonder_debug:set_speed(alice, 5).
yonder_debug:set_speed(alice, 1).

%% Clock and climate.
yonder_debug:set_hour(12).
yonder_debug:set_hour(0).
yonder_debug:set_date(1, 1, 13).
yonder_debug:set_moon(full).
yonder_debug:set_moon(new).
yonder_debug:season(winter).
yonder_debug:temperature(20).
yonder_debug:temperature(natural).
yonder_debug:weather(rain, 100).
yonder_debug:weather(alice, rain, 48, 100).
yonder_debug:weather(alice, fog, 48, 5).
yonder_debug:weather(alice, wind, 40, 220).
yonder_debug:weather(clear).
yonder_debug:weather(natural).

%% Connect a second player without another GUI.
yonder_bot:run("bob", "bob").
```

`give` defaults to quality 40 and the item's usual weight. `set_speed` accepts
0.1–20× foot travel; `1` restores normal speed, and logout/restart clears it.
For local weather, arguments are **player, kind, radius in tiles, intensity
(1–255)**. Omitting intensity uses 180; the third argument changes area, not
strength. `weather(natural)` restores natural weather. These commands also work
in a deployed node's [remote console](#deployment-diagnostics).
See [yonder_debug.erl](server/src/yonder_debug.erl) for all exported helpers.

### Common setup problems

- **Missing PostgreSQL commands:** add your installation's `bin` directory to `PATH`.
- **Connection refused:** start PostgreSQL and check `pg_isready -h 127.0.0.1`.
- **Database already exists:** skip `createdb`; inspect `world_admin.py list` before importing again.
- **Role/password errors:** set `PGUSER` and `PGPASSWORD` consistently for administration and the server.
- **Map missing:** generate it first; restarting the server never imports a changed `.ymap`.

## Server tests and load tools

```bash
(cd server && rebar3 eunit)
# Full Python suite, including isolated database/gameplay fixtures:
python3 -u -m unittest discover -s server/scripts -p 'test_*.py' -v -f
# Bounded TCP workload with its own local server and database:
python3 server/scripts/tcp_load.py --local-fixture --players 10 --seconds 10 \
  --output /tmp/yonder-tcp.json
# Database transactions, administration and backup/restore checks:
python3 server/scripts/pg_integration.py --pg-bin "$(pg_config --bindir)" \
  --output /tmp/yonder-pg.json
```

Database fixtures require the PostgreSQL server binaries, including `initdb` and
`pg_ctl`. Set `PG_TEST_BINDIR` if they cannot be discovered through `pg_config`.
The TCP local fixture and PostgreSQL integration script use temporary clusters;
the latter retains its data/log directory for debugging.

To load an **already-running server** while playing:

```bash
python3 server/scripts/live_load.py --host 127.0.0.1 --players 20 --seconds 60
# Live host; defaults to 100 bots, joining every 0.5 s, walking for 300 s each:
python3 server/scripts/live_load.py --host yonder-server
```

This creates ordinary `load_*` accounts that remain in that world. Run one copy
at a time; Ctrl-C stops the bots. The script prints its results directory and
stops on errors. Use each tool's `--help` for scenarios, duration and output options.
`server/scripts/slice_check.py` is a compatibility alias for `tcp_load.py` and
requires the same arguments, including an explicit target and output path.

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

Listens on `127.0.0.1:4000`. Base terrain is `server/priv/maps/default.ymap` (see `{map_file, ...}` in `config/sys.config`). Player digs, walls, and items live in `server/data/mnesia` and survive restarts.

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

The same calls work on the deployed node. After `server/scripts/deploy.sh`, attach a remote console (do not use `attach`; that hijacks the daemon’s stdin):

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

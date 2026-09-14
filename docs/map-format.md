# Yonder map file (`.ymap`)

Crafted terrain imported explicitly into PostgreSQL using `world_admin.py prepare`, then published. Normal server startup reads the published database world, not this file. The Vulkan client never reads this file; it still gets heights and materials through `chunk_data`. Sea level is **not** stored here — it remains `yonder_map:water_height/0` (0 = mean sea level).

Little-endian throughout. Unknown sections are skipped so later object lists (trees, plants, animals) can be added without breaking old files.

## Header

| Offset | Type | Field |
|--------|------|--------|
| 0 | `u8[4]` | Magic `YMAP` |
| 4 | `u16` | Version (`3`) |
| 6 | `u16` | Width in tiles (`1…65535`) |
| 8 | `u16` | Height in tiles (`1…65535`) |
| 10 | `f32` | Spawn X (tile units) |
| 14 | `f32` | Spawn Y |
| 18 | `f32` | Spawn yaw (radians) |
| 22 | `u32` | Section count |
| 26 | | Sections |

Width and height are independent. They need not be square or a multiple of the 32-tile chunk size. `0` is invalid. Spawn is clamped into `(0.05, W − 0.05) × (0.05, H − 0.05)` on load.

The importer streams terrain into canonical chunks without constructing a whole-world corner map. Runtime terrain uses bounded packed-page residency. Fishing habitat backfill is an offline administrative operation with a whole-map classification grid; format limits are not supported hosting limits.

Version `1` files use signed 16-bit centimetre heights; version `2` uses signed 16-bit half-metres. Both remain readable: loaders convert to decimetres (`round(cm / 10)` or `old_height * 5`). Version `3` writes signed 32-bit decimetres, preserving the full −1 km … 10 km range. Tiles are 4 m × 4 m.

## Section

| Offset | Type | Field |
|--------|------|--------|
| 0 | `u32` | Type |
| 4 | `u32` | Payload size in bytes |
| 8 | `u8[size]` | Payload |

### Type 1 — `TERRAIN`

Required. Exactly one. Payload length must be `9 × (W+1) × (H+1)`.

Dense corners, row-major: `y` from `0` to `height` inclusive, inner `x` from `0` to `width` inclusive. Each corner is:

| Type | Field |
|------|--------|
| `i32` | Surface height (10 cm steps), −10000…100000 (−1 km … 10 km) |
| `u8` | Material (same IDs as the wire: 0 grass, 1 dirt, 2 sand, 3 peat, 4 rock, 5 clay) |
| `i32` | Rock floor (10 cm steps), −10000…100000, `≤` surface height |

Painting material `rock` should set rock height equal to the surface. Metres = `height * 0.1`.

### Type 2 — `TREES`

Optional. Tree entities placed by worldgen (or later, the editor). Payload:

| Type | Field |
|------|--------|
| `u32` | Count |
| then, count times: | |
| `u32` | Id (stable, unique, ≥ 1) |
| `u8` | Type (`0` pine) |
| `u8` | Stage (`0` sprout … `3` mature, `4` stump at runtime). Worldgen writes mature. |
| `u16` | Tile X |
| `u16` | Tile Y |
| `u16` | Offset X in `[0, 1)` as `ox * 65536` |
| `u16` | Offset Y in `[0, 1)` as `oy * 65536` |
| `u8` | Yaw (`0…255` → radians `yaw * 2π / 256`) |
| `u8` | Scale (`128` = 1.0) |

These are source-file tree IDs, not the typed 64-bit runtime IDs. Import allocates durable typed tree identities; the file layout remains unchanged. Each record is 16 bytes after the count. Tile must lie in `[0, width) × [0, height)`. Duplicate ids are invalid. **At most one tree per tile**; duplicate tile coordinates are invalid. `ox` / `oy` jitter the trunk on that tile so adjacent trees are not a lattice. Loaders that do not understand type 2 still skip the section.

### Type 3 — `FISHING_HABITAT`

Optional, at most one. Exactly `W × H` bytes, row-major tiles (no extra corner
row/column). Values: 0 unclassified, 1 river, 2 lake, 3 sea. Invalid values,
duplicate sections and incorrect lengths are rejected. Editor overrides and
generator provenance use the same labels. Legacy files may omit this section;
world preparation classifies their terrain administratively.

Runtime storage packs four tile labels per byte into fixed 32×32 chunk pages;
this is separate from the nine-byte terrain corner format. Habitat-only admin
imports leave terrain and world entities intact. See [fishing](fishing.md).

Types `4` and up are reserved. Loaders must skip them.

Clay deposits are generated in shallow water and along low banks within three tiles of water. The editor can also paint clay directly. Regenerate to add deposits to an existing map; loading a legacy map preserves its materials.

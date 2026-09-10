# Imported item models

The client ships 76 supplied item models, converted from the optimized GLBs.
`client/assets/model-manifest.json` maps source filenames to item types, records
source checksums, and lists the generated meshes, texture maps and bounds.
`client/src/ImportedModels.h` is generated from the same manifest data.

The originals and optimized GLBs remain outside the repository. The game ships
YMS meshes with embedded colour textures and separate normal and metallic /
roughness textures. Original texture resolution limits remain 512 pixels for
small items and 1024 for larger props. Runtime mipmaps reduce distant aliasing.

## Reimport

Install Pillow and NumPy in a Python environment, then run from the repository:

```sh
python client/scripts/import_item_models.py '/path/to/Models Optimized'
cmake --build client/build --target yonder_client yonder_render_benchmark -j 4
```

The importer reads current dimensions from `ExpansionVisuals.h`. Building panels
and ground pieces fit their slots; other meshes retain their proportions. All
world meshes have a ground-centred pivot. Tools whose long axis is X or Z are
rotated upright for the existing held attachment. The importer explicitly maps
`Metal Sikcle` to `metal_sickle`, `Spindle` to `rope_spindle`, `Wooden Mallet` to
`mallet`, and `Candle Holder` to `candleholder`.

Loose hand tools use a separate resting pose: their broad side lies against
the ground, their heading stays stable across reloads, and their actual vertices
determine ground clearance on slopes and mine floors. Held tools remain upright.
Fire drills retain their already horizontal base-board pose.

The building-plan model is an upright edge border. It retains its original
proportions at a 4 m width; the client places it around exposed plan tile edges
and omits shared interior edges. Single-tile plans use the same border placement.

Rabbit, deer, wolf, bear, horse and dog skins retain the supplied movement clips. Animation sampling
includes ancestor transforms and inverse bind matrices. Network position
updates advance movement animation without restarting its phase. No additional
idle, attack or death clips are fabricated; carcasses use their separate models.

Single items share loaded meshes. Composite building descriptions stamp the
same geometry with their server-supplied transforms. Texture materials retain
damage and heat tinting; metal variants tint only the metallic portions of a
texture. Picking and outlines use the imported triangles, including skinned
animal vertices. Missing models retain the procedural rendering path.

## Verification

```sh
./client/build/bin/yonder_render_benchmark ./client/build/_deps/ogre-build/lib/macosx --models
./client/build/bin/yonder_render_benchmark ./client/build/_deps/ogre-build/lib/macosx --expansion
ctest --test-dir client/build --output-on-failure
```

`--models` checks all imported world and held meshes, textures, animation,
composite construction states, picking and resource cleanup. Gallery images
are written to the operating system's temporary directory as `yonder-models-*.png`.
This fixture runs offline and does not change saved worlds or accounts.

The regular Mac and Windows packaging steps copy the entire assets directory,
including these models and the item shader. A server deployment is not needed.

## Felled pine

`Felled Pine.glb` uses 605 vertices and 476 triangles, so its geometry is retained.
The texture optimizer caps its colour, normal and metallic/roughness maps at
1024 × 1024, reducing the GLB from 5,267,848 to 1,660,020 bytes. The original is
kept untouched. `client/assets/felled-pine-optimization.json` records checksums
and texture changes; the runtime ships `model_felled_pine.yms` and its two maps.

The importer points the tree along -Z with its cut end at Z=0, fits the trunk to
the standing pine's 0.56 m diameter, and retains the 14.55 m fallen-tree length.
The world renderer uses its vertices for terrain contact and picking, retaining
the server's tree scale and heading. The existing derived mesh remains a fallback.

To reimport just this asset after texture optimization:

```sh
python client/scripts/import_item_models.py '/path/to/Models Optimized' --only felled_pine
```

## Timber wall

`Timber Wall.glb` replaces the type-77 placeholder with 561 vertices and 259
triangles. Its three 2048 × 2048 textures are optimized to 1024 × 1024, reducing
the GLB from 5,770,744 to 1,705,596 bytes without changing its geometry.
`client/assets/timber-wall-optimization.json` records source and output checksums.

The importer fits it to 4 × 2.8 × 0.16 m with a ground-centred pivot, matching
the wooden house windows and doorways. Construction uses the existing wall
clipping path, retaining full-size features as the built height increases.
The render fixture verifies its textures, slot dimensions and picking at partial
and complete stages, and saves `yonder-timber-wall.png` in the temporary directory.

```sh
python client/scripts/import_item_models.py '/path/to/Models Optimized' --only timber_wall
```

## Animated husbandry animals

`Bear Animated.glb`, `Dog Animated.glb`, `Horse Animated.glb` and
`Wolf Animated.glb` use the existing 30 Hz skin-animation importer. The new wolf
replaces the static export. Their meshes contain 548, 552, 546 and 764 triangles
respectively. Each retains its supplied rig and movement clip. Runtime movement
updates reuse the scene node and preserve animation phase.

The texture optimizer resamples their 2048-pixel colour maps to 1024 pixels in
linear colour space and encodes opaque colour as JPEG. It verifies that geometry,
rigs and animation buffer views are unchanged. The four GLBs shrink from
21,601,912 to 1,221,600 bytes (94.3%). Runtime assets contain embedded colour and
small neutral normal/roughness defaults because these exports have no such maps.
The superseded static wolf's large texture files are removed.

Originals are in `/Users/tony/Downloads/Animals`; optimized copies are in
`/Users/tony/Downloads/Animals Optimized`. To reproduce with a new destination:

```sh
python client/scripts/optimize_model_textures.py '/path/Animals' '/path/Animals Optimized'
for animal in bear dog horse wolf; do
  python client/scripts/import_item_models.py '/path/Animals Optimized' --only "$animal"
done
```

[animal-optimization.json](../client/assets/animal-optimization.json) records
original and optimized checksums, texture dimensions, sizes and validation.
The dedicated `YONDER_RENDER_ANIMALS=1` fixture checks skin deformation, scene
node reuse, animation phase continuity and cleanup for all six species. The full
76-model fixture also passes. Imported felled-pine grounding uses the trunk's
radial envelope at the cut end, excluding flexible branches from ground support.

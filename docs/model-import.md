# Imported item models

The client ships 70 supplied item models, converted from the optimized GLBs.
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

Rabbit and deer skins retain the supplied movement clips. Animation sampling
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

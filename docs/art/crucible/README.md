# Stone crucible

Type 321, crafted by action 1209. The Meshy T2 smart-topology model uses a
600-triangle target chosen for this small open vessel; the delivered mesh has
662 triangles. Generation cost 15 credits. The reference was generated with
the built-in imagegen tool; its full prompt and Meshy settings are recorded in
[generation.json](generation.json).

The source GLB is kept under the ignored `tools/crucible/source/` directory.
Texture optimization preserves geometry and reduces the GLB from 8,147,848
to 599,488 bytes. Runtime assets use 512-pixel PBR maps and a 64-pixel icon.
The imported mesh keeps the hollow interior, thick rim, pouring notch and
closed bottom. Four-angle renders are in `review/`.

To reimport locally:

```sh
python3 client/scripts/import_item_models.py tools/crucible/optimized --only crucible
/Applications/Blender.app/Contents/MacOS/Blender --background --factory-startup --python client/scripts/render_item_icons.py -- --only crucible
```

Validation: all 610 server tests and the four client checks (construction
geometry, Vulkan assets, world state, asset preview) pass. The client builds;
a focused 120-frame Vulkan crucible preview reports zero validation errors.

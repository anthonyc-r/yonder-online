# Asset preview

Launch the offline model inspection tool from the project root:

```bash
./client/preview.sh             # building field
./client/preview.sh mine
./client/preview.sh items
./client/preview.sh farming
./client/preview.sh boundaries
```

This uses the real client renderer and assets, with no server or database.
Switch scenes in the panel. Press **F** or click **Free flight** to capture the
mouse, then use WASD to fly in the direction you look, including up or down.
Press **Esc** (or F again) to release the mouse for the panel. Holding right
mouse also enables flight temporarily. Q/E move vertically and Shift accelerates.
The camera has no gravity or collisions; it can fly through walls and terrain. Search and select an exhibit to move
close to it. Adjust the time of day and inspection lamp to check lighting.

The fixed scenes include a supported underground gallery with all seven geological
deposit types in its rock faces and mining equipment; complete furnished timber
and stone houses with doors, windows, paving floors and procedural pitched roofs; and a spaced
catalogue of all active dropped item types. Roofs start visible and can be hidden
for interior inspection. The mine starts looking down the supported passage.
Select an entry labelled “in rock” to face that deposit; **Tunnel overview**
returns the camera inside the passage after a close-up or flying through rock.
Mineral seams use the same face metadata and renderer as the live game. The preview generates complete pitched roofs with a ceiling, gable ends,
staggered shingles and ridge caps. Gables sit back at the wall line with timber
boards, grain, bracing and thick edge trim beneath the overhang.
Adjust pitch, overhang and cedar/slate/clay
finish in the panel. These generated roofs currently belong to the preview;
the live server still uses its existing per-tile roof descriptors. Retired type 91
and the procedural mine-section item are omitted from the dropped catalogue.

The farming scene has eight crop rows (wheat, barley, flax, hemp, carrot,
onion, potato and flowers) and four growth columns (15%, 40%, 70%, 100%).
Each tilled patch has nine plants. These are the game's existing crop meshes
scaled as the server scales growing crops, rather than separate stage models.
Search and select a crop/stage to inspect the centre of its patch.

The **Boundaries & fences** scene shows wooden, rock and stone fences, tall
stone walls, timber and stone walls, both window and doorway types, wooden
doors, wooden and metal gates, boundary frames, and the legacy wooden wall.
Modern types each have three connected panels and a corner return at completed
height. Select a type for a close-up. The building panel also links directly to
these examples.

## Replace a model

The panel shows the runtime asset directory and selected imported model path.
Use **Open asset folder** to open that directory. Replace an existing `.yms`
and its textures, then click **Reload assets**. This reloads models and textures
and rebuilds the fixtures while preserving the camera and lighting settings.
The button is disabled while models are loading. Missing model files use the
client's fallback geometry; detailed load failures are printed to the terminal.
A file being present does not guarantee it decoded successfully.

For source GLB replacements, use the existing import pipeline first, for example:

```bash
python3 client/scripts/import_item_models.py /absolute/path/to/glbs --only chair
```

The source directory should contain a GLB named for the existing slot, such as
`chair.glb`. See [model import](model-import.md) for requirements. The importer
updates runtime files and generated metadata; changes to model mapping or
material constants require rebuilding/restarting the client. Replacing geometry
or texture bytes for an existing slot can use **Reload assets** immediately.
This first version does not import files via drag and drop or author worlds.

For a reproducible capture:

```bash
./client/preview.sh building --frames 180 --screenshot /tmp/building.bmp
```

For repeatable close-up inspection and screenshots, pass an exhibit label:

```bash
./client/preview.sh building --preview-focus 'wooden door'
./client/preview.sh building --preview-focus shelf
```

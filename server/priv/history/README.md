# Yonder's canonical history

`yonder.yhistory` is the fixed history asset for the 32,000 × 32,000 tile world
(128 km square). It contains 8,192 places across 2,000 years, including cities,
towns, hamlets, outposts, farms, castles, monasteries and mines.

`yonder.manifest.json` records the exact terrain settings, chronology, counts and
SHA-256 checksums. Load the asset with the map generator's `--history-from` option
or the editor's **Use saved history** action. Regenerate the terrain using those
settings, then apply the saved history. New candidates belong at a different path.

The archive uses compressed YHAS version 2 with an unchanged YHIS version 1
payload. The map embeds that payload and the server installs it once during
world preparation. Structures, caches and documents become ordinary persistent
game objects. Server restarts do not generate history or refill loot.

Document revision 2 replaces the books' and papers' editorial introductions with
dated accounts in their writers' voices. Only those 16,384 text bodies changed;
the world's geography, events, names, item positions and damage remain fixed.
Prepared worlds keep their existing saved documents.

See [world history workflow](../../../docs/world-history.md) and
[format specification](../../../docs/world-history-format.md).

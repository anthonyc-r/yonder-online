"""Reliability of the small tool chain between a first camp and sawn storage.

Keep the bill, time, quality, skill awards and failure damage of each recipe.
This explicit list leaves advanced crafts and saved unfinished recipes alone.
The two legacy fittings (shaft/handle) live in yonder_craft.erl.
"""

RELIABILITY = {
    256: ("fire_drill", 75.0),
    257: ("campfire", 75.0),
    259: ("rope_spindle", 75.0),
    260: ("mallet_head", 75.0),
    261: ("mallet", 75.0),
    295: ("rope", 75.0),
    2021: ("campfire", 75.0),
    258: ("plank", 35.0),
    262: ("small_anvil", 35.0),
    263: ("large_anvil", 35.0),
    286: ("metal_saw_blade", 35.0),
    287: ("metal_saw", 35.0),
    1708: ("storage_crate", 35.0),
}


def apply(recipes):
    seen = set()
    for index, recipe in enumerate(recipes, 256):
        action = recipe.get("action", index)
        if action in RELIABILITY:
            product, minimum = RELIABILITY[action]
            assert recipe["product"] == product, (action, recipe["product"])
            recipe["min_chance"] = minimum
            seen.add(action)
    assert seen == RELIABILITY.keys(), RELIABILITY.keys() - seen

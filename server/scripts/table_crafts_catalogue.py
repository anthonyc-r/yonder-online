"""Append-only everyday table crafts (500–507)."""

ITEMS = [
    ('wooden_spoon', .025, 'pine', (.04, .012, .20)),
    ('reed_table_basket', .23, 'none', (.32, .14, .24)),
    ('clay_salt_cellar', .25, 'stone', (.10, .09, .10)),
    ('ceramic_mug', .30, 'stone', (.13, .12, .10)),
    ('folded_napkin', .085, 'none', (.16, .035, .12)),
    ('berry_bread', .30, 'none', (.23, .055, .18)),
    ('mushroom_bread', .36, 'none', (.24, .07, .18)),
    ('metal_tankard', .30, 'iron', (.15, .16, .12)),
]

def append(item, recipe):
    for name, kg, material, size in ITEMS:
        item(name, kg, material, name, size)
    action = 2000
    def craft(product, tool, material, kg, **kw):
        nonlocal action
        recipe(product, tool, material, kg, action=action, weighted_quality=True, **kw)
        action += 1
    # Foraged sticks have no wood material; use the spoon's default pine.
    craft('wooden_spoon', 'crude_knife', 'stick', .025, difficulty=1)
    craft('reed_table_basket', 'crude_knife', 'reeds', .20, skill='weaving',
          difficulty=5, extra=[('fibre', .03)])
    craft('clay_salt_cellar', 'hand', 'clay', .25, skill='pottery', difficulty=8)
    craft('ceramic_mug', 'hand', 'clay', .30, skill='pottery', difficulty=12, ms=20000)
    craft('folded_napkin', 'sewing_needle', 'garment_cloth', .08,
          skill='clothmaking', difficulty=15, ms=20000, extra=[('thread', .005)])
    craft('berry_bread', 'crude_knife', 'bread', .20, skill='foraging', difficulty=8,
          extra=[('blackberry', .10)], preserve_freshness=True)
    craft('mushroom_bread', 'crude_knife', 'bread', .20, skill='foraging',
          difficulty=20, ms=20000,
          extra=[('cooked_mushroom', .10), ('onion', .05), ('culinary_herbs', .01)],
          preserve_freshness=True)
    craft('metal_tankard', 'metal', 'small_anvil', .30, skill='blacksmithing',
          difficulty=45, ms=45000, forge=True, hot=True)
    assert action == 2008

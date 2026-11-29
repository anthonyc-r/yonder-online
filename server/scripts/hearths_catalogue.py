"""Append-only hearth, courtyard and leisure items (483–499)."""

ITEMS = [
    ('rushlight', .15, 'none', (.05, .38, .05)),
    ('clay_lamp', .41, 'stone', (.18, .10, .14)),
    ('seed_pouch', .22, 'none', (.14, .18, .09)),
    ('reed_creel', 1.6, 'none', (.48, .35, .25)),
    ('wooden_plate', .3, 'pine', (.28, .025, .28)),
    ('heather_bundle', .23, 'none', (.17, .35, .12)),
    ('tackle_box', .8, 'pine', (.36, .20, .23)),
    ('terracotta_planter', 6, 'stone', (.60, .50, .60)),
    ('pottery_amphora', 4.5, 'stone', (.55, .85, .40)),
    ('metal_lantern', .71, 'iron', (.24, .40, .24)),
    ('stone_hearth', 42, 'stone', (1.4, 1.0, .85)),
    ('embroidered_cushion', .92, 'none', (.55, .14, .45)),
    ('framed_tapestry', 2.35, 'none', (.95, 1.6, .25)),
    ('carved_game_board', 1.12, 'pine', (.75, .07, .55)),
    ('clay_relief', 2, 'stone', (.50, .60, .12)),
    ('stone_owl', 8, 'stone', (.42, .70, .36)),
    ('carved_die', .03, 'pine', (.045, .045, .045)),
]

def append(item, recipe):
    for name, kg, material, size in ITEMS:
        item(name, kg, material, name, size)
    action = 1900
    def craft(product, tool, material, kg, **kw):
        nonlocal action
        recipe(product, tool, material, kg, action=action, weighted_quality=True, **kw)
        action += 1
    craft('rushlight', 'crude_knife', 'reeds', .1, skill='weaving', difficulty=1,
          extra=[('wax', .04), ('wick', .01)])
    craft('clay_lamp', 'hand', 'clay', .3, skill='pottery', difficulty=5,
          extra=[('wax', .1), ('wick', .01)])
    craft('seed_pouch', 'crude_knife', 'fibre', .1, skill='weaving', difficulty=3,
          extra=[('fibre', .1), ('rope', .02)])
    craft('reed_creel', 'crude_knife', 'reeds', .2, skill='weaving', difficulty=8,
          extra=[('reeds', 1.3), ('rope', .1)], ms=20000)
    craft('wooden_plate', 'crude_knife', 'log', .3, difficulty=5, inherit_material=True)
    craft('heather_bundle', 'crude_knife', 'heather', .2, skill='weaving', difficulty=1,
          extra=[('fibre', .03)])
    craft('tackle_box', 'mallet', 'plank', .7, difficulty=20, ms=25000,
          extra=[('rope', .05), ('leather_sheet', .05)], inherit_material=True)
    craft('terracotta_planter', 'hand', 'clay', 6, skill='pottery', difficulty=25, ms=30000)
    craft('pottery_amphora', 'hand', 'clay', 4.5, skill='pottery', difficulty=30, ms=30000)
    craft('metal_lantern', 'metal', 'small_anvil', .6, skill='blacksmithing',
          difficulty=30, ms=30000, forge=True, hot=True, extra=[('wax', .1), ('wick', .01)])
    craft('stone_hearth', 'metal_chisel', 'rock', 20, skill='masonry', difficulty=40,
          ms=60000, extra=[('rock', 20), ('mortar', 2)])
    craft('embroidered_cushion', 'sewing_needle', 'garment_cloth', .3,
          skill='clothmaking', difficulty=25, ms=30000, extra=[('fibre', .6), ('thread', .02)])
    craft('framed_tapestry', 'sewing_needle', 'garment_cloth', 1.2,
          skill='clothmaking', difficulty=40, ms=45000,
          extra=[('plank', 1), ('rope', .1), ('thread', .05)], tools=['mallet'])
    craft('carved_game_board', 'crafting_knife', 'plank', 1, difficulty=40, ms=45000,
          extra=[('rock', .12)], inherit_material=True)
    craft('clay_relief', 'hand', 'clay', 2, skill='pottery', difficulty=40, ms=45000)
    craft('stone_owl', 'metal_chisel', 'rock', 8, skill='masonry', difficulty=60, ms=60000)
    craft('carved_die', 'crude_knife', 'stick', .03, difficulty=5)
    assert action == 1917

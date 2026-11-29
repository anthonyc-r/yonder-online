"""Append-only provisions, carrying gear, weapons and collectibles (465–482)."""

FURNISHINGS = [
    ('berry_nut_ration', .2, 'none', (.18, .07, .14)),
    ('date_nut_ration', .3, 'none', (.20, .075, .15)),
    ('mushroom_salad', .32, 'none', (.24, .08, .20)),
    ('vegetable_salad', .32, 'none', (.24, .08, .20)),
    ('herbed_fish', .32, 'none', (.30, .07, .14)),
    ('travel_ration', .5, 'none', (.25, .10, .18)),
    ('woven_satchel', 1.3, 'none', (.40, .48, .18)),
    ('leather_satchel', 1.2, 'none', (.42, .36, .18)),
    ('tool_roll', .63, 'none', (.48, .12, .22)),
    ('waterskin', .42, 'none', (.25, .38, .10)),
    ('wooden_bucket', 1.7, 'pine', (.34, .48, .34)),
    ('quarterstaff', 1.2, 'pine', (.055, 1.8, .055)),
    ('metal_spearhead', .35, 'iron', (.065, .28, .025)),
    ('metal_spear', .58, 'iron', (.075, 2.05, .045)),
    ('metal_buckler', 1.35, 'iron', (.42, .08, .42)),
    ('carved_hare', .1, 'pine', (.10, .14, .08)),
    ('carved_deer', .25, 'pine', (.20, .26, .10)),
    ('model_rowboat', .6, 'pine', (.42, .10, .18)),
]

def append(item, recipe):
    for name, kg, material, size in FURNISHINGS:
        item(name, kg, material, name, size)
    action = 1800
    def craft(product, tool, material, kg, **kw):
        nonlocal action
        recipe(product, tool, material, kg, action=action, weighted_quality=True, **kw)
        action += 1
    def food(product, material, kg, **kw):
        craft(product, 'crude_knife', material, kg, skill='foraging',
              preserve_freshness=True, **kw)
    food('berry_nut_ration', 'blackberry', .05, difficulty=1,
         extra=[('blackberry', .05), ('pine_nuts', .1)])
    food('date_nut_ration', 'dates', .2, difficulty=5, extra=[('pine_nuts', .1)])
    food('mushroom_salad', 'cooked_mushroom', .1, difficulty=10,
         extra=[('cooked_mushroom', .1), ('onion', .1), ('culinary_herbs', .02)])
    food('vegetable_salad', 'carrot', .2, difficulty=10,
         extra=[('onion', .1), ('culinary_herbs', .02)])
    food('herbed_fish', 'cooked_fish', .3, difficulty=15,
         extra=[('culinary_herbs', .02)])
    food('travel_ration', 'bread', .2, difficulty=25, ms=20000,
         extra=[('cooked_meat', .2), ('pine_nuts', .1)])
    craft('woven_satchel', 'crude_knife', 'reeds', .2, skill='weaving', difficulty=8,
          extra=[('reeds', .8), ('fibre', .2), ('rope', .1)], ms=20000)
    craft('leather_satchel', 'sewing_needle', 'leather_sheet', 1,
          skill='leatherworking', difficulty=25, ms=30000,
          extra=[('thread', .05), ('rope', .15)])
    craft('tool_roll', 'sewing_needle', 'leather_sheet', .4,
          skill='leatherworking', difficulty=30, ms=30000,
          extra=[('garment_cloth', .2), ('thread', .03)])
    craft('waterskin', 'sewing_needle', 'leather_sheet', .35,
          skill='leatherworking', difficulty=20, ms=30000,
          extra=[('rope', .05), ('thread', .02)])
    craft('wooden_bucket', 'mallet', 'plank', 1.5, difficulty=15, ms=20000,
          extra=[('rope', .2)], inherit_material=True)
    craft('quarterstaff', 'crude_knife', 'log', 1.2, difficulty=8,
          inherit_material=True)
    craft('metal_spearhead', 'metal', 'small_anvil', .35, skill='blacksmithing',
          difficulty=25, ms=30000, forge=True, hot=True)
    craft('metal_spear', 'metal_spearhead', 'shaft', .2, tool_kg=.35,
          extra=[('rope', .03)], difficulty=30, ms=30000)
    craft('metal_buckler', 'metal', 'small_anvil', 1.2, skill='blacksmithing',
          difficulty=40, ms=45000, forge=True, hot=True,
          extra=[('leather_sheet', .1), ('rope', .05)])
    craft('carved_hare', 'crude_knife', 'stick', .1, difficulty=5)
    craft('carved_deer', 'crafting_knife', 'log', .25, difficulty=25,
          inherit_material=True)
    craft('model_rowboat', 'crafting_knife', 'plank', .5, difficulty=60,
          ms=60000, extra=[('stick', .1)], tools=['metal_chisel'], inherit_material=True)
    assert action == 1818

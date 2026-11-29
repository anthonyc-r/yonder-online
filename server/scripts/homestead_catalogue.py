"""Append-only camp, homestead and village furnishings (types 441–464)."""


def append(item, recipe):
    # Keep this order: these IDs are saved in inventories and world objects.
    furnishings = [
        ('sleeping_mat', 1.1, 'none', (.65, .035, 1.65)),
        ('foraging_tray', .75, 'none', (.5, .14, .38)),
        ('hide_bedroll', 1.15, 'none', (.8, .18, 1.8)),
        ('wooden_bowl', .5, 'pine', (.24, .1, .24)),
        ('wooden_cup', .2, 'pine', (.12, .15, .12)),
        ('camp_rack', 2.8, 'pine', (1.1, 1.3, .65)),
        ('woven_screen', 3.8, 'none', (1.4, 1.55, .18)),
        ('trail_marker', .25, 'pine', (.25, 1.1, .2)),
        ('storage_crate', 8.4, 'pine', (.9, .65, .65)),
        ('grain_sack', 1.05, 'none', (.45, .7, .45)),
        ('clay_jar', 2, 'stone', (.4, .55, .4)),
        ('clay_pitcher', 1.5, 'stone', (.3, .38, .24)),
        ('serving_tray', .6, 'pine', (.6, .07, .4)),
        ('trestle_table', 17, 'pine', (1.8, .8, .85)),
        ('woven_rug', 3, 'none', (1.5, .035, 2.1)),
        ('log_rack', 11, 'pine', (1.5, 1, .7)),
        ('town_bench', 16.5, 'pine', (1.8, .95, .6)),
        ('carved_chest', 13, 'pine', (1.05, .75, .65)),
        ('ceramic_vase', 3, 'stone', (.4, .8, .4)),
        ('stone_basin', 30, 'stone', (.9, .55, .7)),
        ('stone_plinth', 40, 'stone', (.7, 1.1, .7)),
        ('carved_waypost', 5.5, 'pine', (.85, 2.2, .22)),
        ('market_canopy', 23, 'pine', (2.6, 2.7, 2.2)),
        ('guild_standard', 4.1, 'pine', (.95, 2.6, .55)),
    ]
    for name, kg, material, size in furnishings:
        item(name, kg, material, name, size)

    action = 1700

    def craft(product, tool, material, kg, **kw):
        nonlocal action
        recipe(product, tool, material, kg, action=action,
               weighted_quality=True, **kw)
        action += 1

    # Small primary portions let new arrivals combine separate foraging finds.
    craft('sleeping_mat', 'crude_knife', 'reeds', .2, skill='weaving',
          difficulty=1, extra=[('reeds', .8), ('fibre', .1)])
    craft('foraging_tray', 'crude_knife', 'reeds', .2, skill='weaving',
          difficulty=3, extra=[('reeds', .5), ('fibre', .05)])
    craft('hide_bedroll', 'crude_knife', 'animal_pelt', 1,
          skill='leatherworking', difficulty=5, extra=[('fibre', .15)])
    craft('wooden_bowl', 'crude_knife', 'log', .5, difficulty=5,
          inherit_material=True)
    craft('wooden_cup', 'crude_knife', 'stick', .2, difficulty=3)
    craft('camp_rack', 'crude_knife', 'log', 2, difficulty=5,
          extra=[('stick', .6), ('fibre', .2)], inherit_material=True)
    craft('woven_screen', 'crude_knife', 'reeds', .2, skill='weaving',
          difficulty=10, ms=20000, extra=[('reeds', 2.8), ('stick', .6), ('fibre', .2)])
    craft('trail_marker', 'crude_knife', 'stick', .2, difficulty=3,
          extra=[('fibre', .05)])

    # Rope joinery, sewn fabric and pottery give settled homes useful storage.
    craft('storage_crate', 'mallet', 'plank', 2, difficulty=15, ms=30000,
          extra=[('plank', 6), ('rope', .4)], inherit_material=True)
    craft('grain_sack', 'sewing_needle', 'garment_cloth', 1,
          skill='clothmaking', difficulty=10, ms=20000, extra=[('thread', .05)])
    craft('clay_jar', 'hand', 'clay', 2, skill='pottery', difficulty=15, ms=30000)
    craft('clay_pitcher', 'hand', 'clay', 1.5, skill='pottery', difficulty=20, ms=30000)
    craft('serving_tray', 'crafting_knife', 'plank', .6, difficulty=15,
          inherit_material=True)
    craft('trestle_table', 'mallet', 'plank', 2, difficulty=25, ms=45000,
          extra=[('plank', 14), ('rope', 1)], inherit_material=True)
    craft('woven_rug', 'rope_spindle', 'fibre', .1, skill='weaving',
          difficulty=25, ms=45000, extra=[('fibre', 2.9)])
    craft('log_rack', 'mallet', 'log', 4, difficulty=20, ms=30000,
          extra=[('log', 6), ('rope', 1)], inherit_material=True)

    # Larger commissions reward carpenters, potters, masons and clothworkers.
    craft('town_bench', 'mallet', 'plank', 2, difficulty=30, ms=45000,
          extra=[('plank', 14), ('rope', .5)], tools=['metal_chisel'], inherit_material=True)
    craft('carved_chest', 'metal_chisel', 'plank', 2, difficulty=40, ms=60000,
          extra=[('plank', 10), ('rope', .5), ('leather_sheet', .5)],
          tools=['mallet'], inherit_material=True)
    craft('ceramic_vase', 'hand', 'clay', 3, skill='pottery', difficulty=45, ms=60000)
    craft('stone_basin', 'metal_chisel', 'rock', 20, skill='masonry',
          difficulty=40, ms=60000, extra=[('rock', 10)])
    craft('stone_plinth', 'metal_chisel', 'rock', 20, skill='masonry',
          difficulty=45, ms=60000, extra=[('rock', 20)])
    craft('carved_waypost', 'metal_chisel', 'log', 5, difficulty=35, ms=45000,
          extra=[('plank', .5)], inherit_material=True)
    craft('market_canopy', 'mallet', 'plank', 2, difficulty=50, ms=90000,
          extra=[('plank', 14), ('sailcloth', 5), ('rope', 2)],
          tools=['sewing_needle'], inherit_material=True)
    craft('guild_standard', 'mallet', 'log', 2, difficulty=60, ms=90000,
          extra=[('garment_cloth', 1.5), ('thread', .1), ('rope', .5)],
          tools=['sewing_needle', 'metal_chisel'], inherit_material=True)
    assert action == 1724

"""Append-only horse tack and animal-care tools (types 541–545)."""


def append(item, recipe):
    item('saddle', 3.05, 'none', 'saddle', (.60, .35, .70))
    item('bridle', .35, 'none', 'bridle', (.25, .06, .35))
    item('saddle_blanket', 1.05, 'none', 'saddle_blanket', (.65, .05, .80))
    item('grooming_brush', .25, 'pine', 'grooming_brush', (.12, .07, .22))
    item('hoof_pick', .15, 'iron', 'hoof_pick', (.06, .20, .025))
    recipe('saddle', 'sewing_needle', 'leather_sheet', 1.0,
           skill='leatherworking', difficulty=30, ms=45000, action=2180,
           extra=[('leather_sheet', 1.0), ('plank', .7), ('rope', .3), ('thread', .05)], weighted_quality=True)
    recipe('bridle', 'sewing_needle', 'leather_sheet', .3,
           skill='leatherworking', difficulty=15, ms=20000, action=2181,
           extra=[('thread', .02), ('rope', .03)], weighted_quality=True)
    recipe('saddle_blanket', 'sewing_needle', 'garment_cloth', 1.0,
           skill='clothmaking', difficulty=10, ms=20000, action=2182,
           extra=[('thread', .05)], weighted_quality=True)
    recipe('grooming_brush', 'crude_knife', 'stick', .15,
           difficulty=5, ms=15000, action=2183,
           extra=[('fibre', .1)], weighted_quality=True, inherit_material=True)
    recipe('hoof_pick', 'metal', 'small_anvil', .15,
           skill='blacksmithing', difficulty=10, ms=20000, action=2184,
           forge=True, hot=True, weighted_quality=True)

"""Append-only pre-metal camp furniture and light construction."""


def append(item, recipe):
    furniture = [
        ('rough_table', 4, 'rough_table', (1.2, .75, .7)),
        ('rough_bench', 3, 'rough_table', (1.3, .45, .4)),
        ('rough_stool', 1, 'rough_table', (.4, .4, .4)),
        ('brush_bed', 2, 'brush_bed', (.8, .15, 1.8)),
        ('rough_shelf', 3, 'rough_shelf', (.8, 1.2, .35)),
        ('twig_basket', .6, 'twig_basket', (.45, .35, .45)),
    ]
    for action, (name, kg, shape, size) in enumerate(furniture, 1450):
        item(name, kg + .1, 'pine', shape, size)
        material = 'stick' if name in ('brush_bed', 'twig_basket') else 'log'
        extra = [('fibre', .1)] + ([('stick', kg - .1)] if material == 'stick' else [])
        recipe(name, 'crude_knife', material, .1 if material == 'stick' else kg, extra=extra,
               difficulty=1, ms=15000, action=action)
    for name, shape, size in [
        ('brush_fence', 'wattle', (4, 1.2, .18)),
        ('wattle_gate', 'wattle_gate', (4, 1.2, .18)),
        ('wattle_wall', 'wattle', (4, 2.8, .18)),
        ('wattle_window', 'wattle_window', (4, 2.8, .18)),
        ('wattle_doorway', 'wattle_doorway', (4, 2.8, .18)),
        ('brush_roof', 'brush_roof', (4, .15, 4)),
    ]:
        item(name, 3, 'pine', shape, size)

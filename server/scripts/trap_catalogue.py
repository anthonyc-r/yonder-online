"""Append-only trap components and mechanisms. World actions start at 1600."""


LABELS = {
 'trap_thorn_lash':'thorn lash storage trap', 'trap_cord_snare':'cord snare',
 'trap_tripline':'tripline', 'trap_wooden_pit':'wooden spike pit',
 'trap_rock_deadfall':'rock deadfall', 'trap_door_rocks':'doorway rock drop',
 'trap_clatter_alarm':'clatter alarm', 'trap_swinging_log':'swinging log trap',
 'trap_metal_pit':'metal spike pit', 'trap_jaw':'jaw trap',
 'trap_spring_spear':'spring spear trap', 'trap_spring_barb':'spring barb storage trap',
 'trap_pit_site':'unfinished trap pit', 'trap_clue':'disturbed ground',
}

def append(item, recipe):
    parts = [
        ('trap_peg', .2, 'pine', 'trap_stakes'),
        ('wooden_barb', .2, 'pine', 'trap_stakes'),
        ('wooden_spikes', 1, 'pine', 'trap_stakes'),
        ('trap_support', 2, 'pine', 'trap_frame'),
        ('metal_spikes', 1, 'iron', 'trap_stakes'),
        ('trap_spring', .5, 'iron', 'trap_spring'),
        ('trap_jaws', 2, 'iron', 'trap_jaws'),
        ('metal_barb', .2, 'iron', 'trap_stakes'),
        ('clay_rattle', .2, 'stone', 'trap_rattle'),
        ('metal_bell', .2, 'iron', 'trap_rattle'),
    ]
    for name, kg, material, shape in parts:
        item(name, kg, material, shape, (.35, .3, .35))
    kinds = [
        ('thorn_lash', .3, 'pine', 'trap_lash', (.3,.18,.3)),
        ('cord_snare', .7, 'pine', 'trap_snare', (1.2,.15,1.2)),
        ('tripline', .9, 'pine', 'trap_line', (4,.3,.1)),
        ('wooden_pit', 1.1, 'pine', 'trap_pit', (1.5,.25,1.5)),
        ('rock_deadfall', 22.5, 'stone', 'trap_deadfall', (1.5,1.8,1.5)),
        ('door_rocks', 22.5, 'stone', 'trap_drop', (2, .6, .6)),
        ('clatter_alarm', .7, 'none', 'trap_alarm', (4,.4,.2)),
        ('swinging_log', 23, 'pine', 'trap_log', (3,2.5,1.5)),
        ('metal_pit', 1.1, 'iron', 'trap_pit', (1.5,.25,1.5)),
        ('jaw', 3, 'iron', 'trap_jaw', (1,.25,1)),
        ('spring_spear', 3, 'iron', 'trap_spear', (2,.3,.3)),
        ('spring_barb', .9, 'iron', 'trap_lash', (.3,.18,.3)),
    ]
    for name, kg, material, shape, size in kinds:
        item('trap_' + name, kg, material, shape, size)
    item('trap_pit_site', 1, 'stone', 'trap_pit', (1.5,.15,1.5))
    item('trap_clue', .1, 'none', 'trap_clue', (1.5,.035,1.5))
    item('unfired_clay_rattle', .2, 'stone', 'trap_rattle', (.35,.3,.35))
    action = 1470

    def add(product, tool, target, kg, **kw):
        nonlocal action
        recipe(product, tool, target, kg, action=action, weighted_quality=True, **kw)
        action += 1

    for name, kg in [('trap_peg', .2), ('wooden_barb', .2), ('wooden_spikes', 1)]:
        add(name, 'crude_knife', 'stick', .1, extra=[('stick', kg-.1)], difficulty=1)
    add('trap_support', 'crude_knife', 'log', 2, difficulty=1)
    for name, kg, difficulty in [('metal_spikes',1,20), ('trap_spring',.5,30),
                                  ('trap_jaws',2,30), ('metal_barb',.2,30), ('metal_bell',.2,1)]:
        add(name,'metal','small_anvil',kg,skill='blacksmithing',difficulty=difficulty,
            ms=30000,forge=True,hot=True,**({'spring_metal':True} if name=='trap_spring' else {}))
    add('unfired_clay_rattle','hand','clay',.2,skill='pottery',difficulty=1,ms=30000)
    add('trap_thorn_lash','wooden_barb','fibre',.1,tool_kg=.2,difficulty=1)
    add('trap_cord_snare','trap_peg','rope',.5,tool_kg=.2,skill='rope_making',difficulty=1)
    add('trap_tripline','trap_peg','rope',.5,tool_kg=.2,extra=[('trap_peg',.2)],skill='rope_making',difficulty=1)
    for kind in ['rock_deadfall','door_rocks']:
        add('trap_'+kind,'trap_support','rock',20,tool_kg=2,extra=[('rope',.5)],difficulty=1,ms=30000)
    for rattle in ['clay_rattle','metal_bell']:
        add('trap_clatter_alarm',rattle,'rope',.5,tool_kg=.2,skill='rope_making',difficulty=1)
    add('trap_swinging_log','mallet','log',20,extra=[('trap_support',2),('rope',.5),('large_nail',.5)],skill='construction',difficulty=20,ms=60000)
    add('trap_jaw','trap_spring','trap_jaws',2,tool_kg=.5,extra=[('leather_sheet',.3),('metal_spikes',.2)],skill='leatherworking',difficulty=30,ms=30000)
    add('trap_spring_spear','trap_spring','trap_support',2,tool_kg=.5,extra=[('metal_barb',.2),('rope',.3)],difficulty=40,ms=60000)
    add('trap_spring_barb','trap_spring','metal_barb',.2,tool_kg=.5,extra=[('wooden_barb',.2)],difficulty=30,ms=30000)
    assert action <= 1520

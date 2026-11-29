"""Append-only diving finds and physical, existing-context-menu recipes."""
ITEMS = [
    ('kelp', .3, (.42,.36,.3)), ('sea_lettuce', .2, (.35,.16,.3)),
    ('red_algae', .15, (.28,.3,.24)), ('sea_sponge', .2, (.3,.28,.3)),
    ('pearl_oyster', .3, (.22,.09,.19)), ('blue_mussel', .2, (.19,.07,.1)),
    ('razor_clam', .2, (.08,.06,.27)), ('scallop', .25, (.23,.07,.22)),
    ('abalone', .3, (.26,.09,.19)), ('sea_urchin', .2, (.22,.18,.22)),
    ('red_coral', .15, (.29,.34,.24)), ('sea_fan', .1, (.4,.42,.08)),
    ('mother_of_pearl', .1, (.2,.04,.16)), ('sea_glass', .1, (.17,.09,.14)),
    ('sunken_amber', .1, (.15,.1,.13)), ('black_pearl', .02, (.07,.07,.07)),
    ('white_pearl', .02, (.07,.07,.07)), ('ancient_coin', .02, (.08,.008,.08)),
    ('shell_necklace', .15, (.22,.03,.28)), ('coral_pendant', .18, (.17,.04,.26)),
]

def append(item, recipe):
    for name, mass, size in ITEMS:
        item(name, mass, 'none', 'underwater', size)
    # Knife-on-find uses the same material consumption, wear, skill roll and
    # progress bar as every other physical recipe. Shellfish then cooks at a fire.
    conversions = [
        ('fibre','kelp',.3,'weaving',1), ('compost','sea_lettuce',.2,'gardening',1),
        ('red_dye','red_algae',.15,'weaving',10),
        ('shellfish','pearl_oyster',.3,'foraging',5),
        ('shellfish','blue_mussel',.2,'foraging',1),
        ('shellfish','razor_clam',.2,'foraging',5),
        ('shellfish','scallop',.25,'foraging',10),
        ('shellfish','abalone',.3,'foraging',20),
        ('shellfish','sea_urchin',.2,'foraging',15),
        ('yellow_dye','sea_sponge',.2,'weaving',15),
        ('compost','sea_fan',.1,'gardening',10),
        ('crushed_limestone','mother_of_pearl',.1,'masonry',5),
        ('cut_gem','sea_glass',.1,'goldsmithing',20),
        ('cut_gem','sunken_amber',.1,'goldsmithing',35),
    ]
    for offset,(product,material,mass,skill,difficulty) in enumerate(conversions):
        recipe(product,'crude_knife' if offset<11 else 'rock',material,mass,
               skill=skill,difficulty=difficulty,ms=8000,action=2110+offset,
               weighted_quality=True, **({'preserve_freshness':True} if product=='shellfish' else {}))
    recipe('shell_necklace','crafting_knife','mother_of_pearl',.1,
           skill='goldsmithing',difficulty=20,ms=18000,action=2130,
           extra=[('fibre',.05)],weighted_quality=True)
    recipe('coral_pendant','crafting_knife','red_coral',.15,
           skill='goldsmithing',difficulty=35,ms=22000,action=2131,
           extra=[('fibre',.03)],weighted_quality=True)
    for action,material in [(2132,'black_pearl'),(2133,'white_pearl')]:
        recipe('shell_necklace','crafting_knife',material,.02,
               skill='goldsmithing',difficulty=45,ms=22000,action=action,
               extra=[('mother_of_pearl',.08),('fibre',.05)],weighted_quality=True)

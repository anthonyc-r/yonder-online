# Expansion recipes

Generated from `server/scripts/generate_expansion.py`; runtime rules live in `yonder_catalogue.erl`. All weights are kg; durations are base seconds before stamina scaling.

- fire_drill (action 256): crude_knife on stick; 0.1 kg; carpentry difficulty 5; 15s. Additional requirements: {}.
- campfire (action 257): stick on log; 2 kg; carpentry difficulty 10; 20s. Additional requirements: {'tool_kg': 0.3}.
- plank (action 258): metal_saw on log; 2 kg; carpentry difficulty 10; 15s. Additional requirements: {}.
- rope_spindle (action 259): crude_knife on stick; 0.2 kg; carpentry difficulty 10; 15s. Additional requirements: {}.
- mallet_head (action 260): crafting_knife on log; 1 kg; carpentry difficulty 10; 15s. Additional requirements: {}.
- mallet (action 261): mallet_head on handle; 0.1 kg; carpentry difficulty 10; 20s. Additional requirements: {'tool_kg': 1}.
- small_anvil (action 262): metal on metal; 1 kg; blacksmithing difficulty 10; 60s. Additional requirements: {'combined': True, 'hot': True}.
- large_anvil (action 263): metal on small_anvil; 5 kg; blacksmithing difficulty 40; 60s. Additional requirements: {'forge': True, 'hot': True}.
- small_nail (action 264): metal on small_anvil; 0.02 kg; blacksmithing difficulty 10; 15s. Additional requirements: {'forge': True, 'hot': True}.
- large_nail (action 265): metal on small_anvil; 0.05 kg; blacksmithing difficulty 10; 15s. Additional requirements: {'forge': True, 'hot': True}.
- crafting_knife_blade (action 266): metal on small_anvil; 0.15 kg; blacksmithing difficulty 20; 30s. Additional requirements: {'forge': True, 'hot': True}.
- crafting_knife (action 267): crafting_knife_blade on handle; 0.1 kg; carpentry difficulty 20; 20s. Additional requirements: {'tool_kg': 0.15}.
- metal_hammer_head (action 268): metal on small_anvil; 1 kg; blacksmithing difficulty 20; 30s. Additional requirements: {'forge': True, 'hot': True}.
- metal_hammer (action 269): metal_hammer_head on handle; 0.1 kg; carpentry difficulty 20; 20s. Additional requirements: {'tool_kg': 1}.
- metal_hatchet_head (action 270): metal on small_anvil; 1 kg; blacksmithing difficulty 20; 30s. Additional requirements: {'forge': True, 'hot': True}.
- metal_hatchet (action 271): metal_hatchet_head on handle; 0.1 kg; carpentry difficulty 20; 20s. Additional requirements: {'tool_kg': 1}.
- metal_chisel_head (action 272): metal on small_anvil; 0.3 kg; blacksmithing difficulty 20; 30s. Additional requirements: {'forge': True, 'hot': True}.
- metal_chisel (action 273): metal_chisel_head on handle; 0.1 kg; carpentry difficulty 20; 20s. Additional requirements: {'tool_kg': 0.3}.
- metal_sickle_blade (action 274): metal on small_anvil; 0.3 kg; blacksmithing difficulty 20; 30s. Additional requirements: {'forge': True, 'hot': True}.
- metal_sickle (action 275): metal_sickle_blade on handle; 0.1 kg; carpentry difficulty 20; 20s. Additional requirements: {'tool_kg': 0.3}.
- metal_shears_blade (action 276): metal on small_anvil; 0.2 kg; blacksmithing difficulty 20; 30s. Additional requirements: {'forge': True, 'hot': True}.
- metal_shears (action 277): metal_shears_blade on metal_shears_blade; 0.2 kg; carpentry difficulty 20; 20s. Additional requirements: {'tool_kg': 0.2}.
- metal_shovel_head (action 278): metal on large_anvil; 1 kg; blacksmithing difficulty 20; 30s. Additional requirements: {'forge': True, 'hot': True}.
- metal_shovel (action 279): metal_shovel_head on shaft; 0.2 kg; carpentry difficulty 20; 20s. Additional requirements: {'tool_kg': 1}.
- metal_pickaxe_head (action 280): metal on large_anvil; 2 kg; blacksmithing difficulty 20; 30s. Additional requirements: {'forge': True, 'hot': True}.
- metal_pickaxe (action 281): metal_pickaxe_head on shaft; 0.2 kg; carpentry difficulty 20; 20s. Additional requirements: {'tool_kg': 2}.
- metal_rake_head (action 282): metal on large_anvil; 1 kg; blacksmithing difficulty 20; 30s. Additional requirements: {'forge': True, 'hot': True}.
- metal_rake (action 283): metal_rake_head on shaft; 0.2 kg; carpentry difficulty 20; 20s. Additional requirements: {'tool_kg': 1}.
- metal_axe_head (action 284): metal on large_anvil; 2 kg; blacksmithing difficulty 20; 30s. Additional requirements: {'forge': True, 'hot': True}.
- metal_axe (action 285): metal_axe_head on shaft; 0.2 kg; carpentry difficulty 20; 20s. Additional requirements: {'tool_kg': 2}.
- metal_saw_blade (action 286): metal on large_anvil; 1 kg; blacksmithing difficulty 20; 30s. Additional requirements: {'forge': True, 'hot': True}.
- metal_saw (action 287): metal_saw_blade on handle; 0.1 kg; carpentry difficulty 20; 20s. Additional requirements: {'tool_kg': 1}.
- metal_longsword_blade (action 288): metal on large_anvil; 2 kg; blacksmithing difficulty 40; 30s. Additional requirements: {'forge': True, 'hot': True}.
- metal_longsword (action 289): metal_longsword_blade on handle; 0.1 kg; carpentry difficulty 20; 20s. Additional requirements: {'tool_kg': 2}.
- crushed_limestone (action 290): rock on limestone; 1 kg; masonry difficulty 5; 15s. Additional requirements: {}.
- mortar (action 291): lime on sand; 0.5 kg; masonry difficulty 5; 15s. Additional requirements: {'tool_kg': 0.5}.
- brick (action 292): metal_chisel on rock; 20 kg; masonry difficulty 20; 30s. Additional requirements: {}.
- cobblestones (action 293): metal_chisel on rock; 20 kg; masonry difficulty 20; 30s. Additional requirements: {}.
- paving_slab (action 294): metal_chisel on rock; 20 kg; masonry difficulty 40; 30s. Additional requirements: {}.
- rope (action 295): rope_spindle on fibre; 0.5 kg; rope_making difficulty 10; 15s. Additional requirements: {}.
- wick (action 296): rope_spindle on fibre; 0.01 kg; rope_making difficulty 5; 15s. Additional requirements: {}.
- candle (action 297): wick on wax; 0.1 kg; carpentry difficulty 10; 15s. Additional requirements: {'tool_kg': 0.01}.
- candleholder (action 298): metal on small_anvil; 0.2 kg; blacksmithing difficulty 10; 15s. Additional requirements: {'forge': True, 'hot': True}.
- flower_pot (action 299): hand on clay; 2 kg; pottery difficulty 20; 30s. Additional requirements: {}.
- pelt_rug (action 300): crafting_knife on animal_pelt; 1 kg; carpentry difficulty 10; 15s. Additional requirements: {}.
- table (action 301): mallet on plank; 2 kg; carpentry difficulty 20; 30s. Additional requirements: {'extra': [('plank', 8), ('large_nail', 0.25)]}.
- chair (action 302): mallet on plank; 2 kg; carpentry difficulty 20; 30s. Additional requirements: {'extra': [('plank', 8), ('large_nail', 0.25)]}.
- bench (action 303): mallet on plank; 2 kg; carpentry difficulty 20; 30s. Additional requirements: {'extra': [('plank', 8), ('large_nail', 0.25)]}.
- stool (action 304): mallet on plank; 2 kg; carpentry difficulty 20; 30s. Additional requirements: {'extra': [('plank', 8), ('large_nail', 0.25)]}.
- bed (action 305): mallet on plank; 2 kg; carpentry difficulty 20; 30s. Additional requirements: {'extra': [('plank', 8), ('large_nail', 0.25)]}.
- shelf (action 306): mallet on plank; 2 kg; carpentry difficulty 20; 30s. Additional requirements: {'extra': [('plank', 8), ('large_nail', 0.25)]}.
- cupboard (action 307): mallet on plank; 2 kg; carpentry difficulty 20; 30s. Additional requirements: {'extra': [('plank', 8), ('large_nail', 0.25)]}.
- chest (action 308): mallet on plank; 2 kg; carpentry difficulty 20; 30s. Additional requirements: {'extra': [('plank', 8), ('large_nail', 0.25)]}.
- barrel (action 309): mallet on plank; 2 kg; carpentry difficulty 20; 30s. Additional requirements: {'extra': [('plank', 8), ('large_nail', 0.25)]}.
- furnace (action 310): mallet on brick; 20 kg; masonry difficulty 40; 60s. Additional requirements: {'extra': [('brick', 180), ('mortar', 10)]}.
- brick_oven (action 311): mallet on brick; 20 kg; masonry difficulty 40; 60s. Additional requirements: {'extra': [('brick', 180), ('mortar', 10)]}.
- dough (action 312): rock on wheat; 0.2 kg; carpentry difficulty 5; 15s. Additional requirements: {}.
- dough (action 313): rock on barley; 0.2 kg; carpentry difficulty 5; 15s. Additional requirements: {}.
- fibre (action 314): crafting_knife on flax; 0.1 kg; farming difficulty 5; 15s. Additional requirements: {}.
- fibre (action 315): crafting_knife on hemp; 0.1 kg; farming difficulty 5; 15s. Additional requirements: {}.
- animal_feeder (action 316): mallet on plank; 2 kg; carpentry difficulty 10; 30s. Additional requirements: {'extra': [('plank', 8), ('large_nail', 0.25)]}.
- wooden_spear (action 317): crafting_knife on shaft; 0.2 kg; carpentry difficulty 5; 15s. Additional requirements: {}.
- wooden_shield (action 318): mallet on plank; 2 kg; carpentry difficulty 10; 20s. Additional requirements: {'extra': [('small_nail', 0.1)]}.
- metal_hook (action 319): metal on small_anvil; 0.01 kg; blacksmithing difficulty 10; 15s. Additional requirements: {'forge': True, 'hot': True}.
- fishing_rod (action 320): crude_knife on shaft; 0.2 kg; carpentry difficulty 10; 15s. Additional requirements: {'extra': [('rope', 0.05), ('metal_hook', 0.01)]}.
- keel (action 321): metal_saw on log; 10 kg; carpentry difficulty 20; 30s. Additional requirements: {}.
- stem_piece (action 322): metal_saw on log; 5 kg; carpentry difficulty 20; 30s. Additional requirements: {}.
- hull_rib (action 323): metal_saw on log; 4 kg; carpentry difficulty 20; 30s. Additional requirements: {}.
- mast (action 324): metal_saw on log; 20 kg; carpentry difficulty 20; 30s. Additional requirements: {}.
- rudder (action 325): metal_saw on log; 5 kg; carpentry difficulty 20; 30s. Additional requirements: {}.
- oar (action 326): metal_saw on log; 2 kg; carpentry difficulty 20; 30s. Additional requirements: {}.
- loom (action 327): mallet on plank; 2 kg; carpentry difficulty 10; 60s. Additional requirements: {'extra': [('plank', 16), ('large_nail', 0.5), ('rope', 1.5)]}.
- sailcloth (action 328): fibre on loom; 1 kg; weaving difficulty 15; 30s. Additional requirements: {}.
- sail (action 329): metal_shears on sailcloth; 5 kg; weaving difficulty 20; 30s. Additional requirements: {'extra': [('rope', 1)]}.
- wooden_planter (action 330): mallet on plank; 2 kg; carpentry difficulty 20; 30s. Additional requirements: {'extra': [('plank', 6), ('small_nail', 0.1)]}.
- stone_urn (action 331): metal_chisel on rock; 20 kg; masonry difficulty 20; 30s. Additional requirements: {}.
- raised_planter (action 332): mallet on plank; 2 kg; carpentry difficulty 20; 30s. Additional requirements: {'extra': [('plank', 6), ('small_nail', 0.1)]}.
- basket_planter (action 333): rope_spindle on fibre; 2 kg; rope_making difficulty 10; 30s. Additional requirements: {}.
- birdbath (action 334): metal_chisel on rock; 20 kg; masonry difficulty 20; 30s. Additional requirements: {}.
- birdhouse (action 335): mallet on plank; 2 kg; carpentry difficulty 20; 30s. Additional requirements: {'extra': [('plank', 6), ('small_nail', 0.1)]}.
- insect_hotel (action 336): mallet on plank; 2 kg; carpentry difficulty 20; 30s. Additional requirements: {'extra': [('plank', 6), ('small_nail', 0.1)]}.
- sundial (action 337): metal_chisel on rock; 20 kg; masonry difficulty 20; 30s. Additional requirements: {}.
- garden_trellis (action 338): mallet on plank; 2 kg; carpentry difficulty 20; 30s. Additional requirements: {'extra': [('plank', 6), ('small_nail', 0.1)]}.
- garden_arch (action 339): mallet on plank; 2 kg; carpentry difficulty 20; 30s. Additional requirements: {'extra': [('plank', 6), ('small_nail', 0.1)]}.
- garden_bench (action 340): mallet on plank; 2 kg; carpentry difficulty 20; 30s. Additional requirements: {'extra': [('plank', 6), ('small_nail', 0.1)]}.
- potting_bench (action 341): mallet on plank; 2 kg; carpentry difficulty 20; 30s. Additional requirements: {'extra': [('plank', 6), ('small_nail', 0.1)]}.
- compost_bin (action 342): mallet on plank; 2 kg; carpentry difficulty 20; 30s. Additional requirements: {'extra': [('plank', 6), ('small_nail', 0.1)]}.
- watering_can (action 343): hand on clay; 2 kg; pottery difficulty 10; 30s. Additional requirements: {}.
- thread (action 1000): rope_spindle on fibre; 0.1 kg; weaving difficulty 15; 30s. Additional requirements: {}.
- garment_cloth (action 1001): thread on loom; 1 kg; weaving difficulty 15; 30s. Additional requirements: {}.
- sewing_needle (action 1002): metal on small_anvil; 0.01 kg; blacksmithing difficulty 15; 30s. Additional requirements: {'forge': True, 'hot': True}.
- scraped_hide (action 1003): crafting_knife on animal_pelt; 1 kg; leatherworking difficulty 15; 30s. Additional requirements: {}.
- mail_rings (action 1004): metal on small_anvil; 1 kg; blacksmithing difficulty 15; 30s. Additional requirements: {'forge': True, 'hot': True}.
- armour_plate (action 1005): metal on large_anvil; 1 kg; blacksmithing difficulty 15; 30s. Additional requirements: {'forge': True, 'hot': True}.
- mirror_plate (action 1006): metal on large_anvil; 2 kg; blacksmithing difficulty 15; 30s. Additional requirements: {'forge': True, 'hot': True}.
- tanning_vat (action 1007): mallet on plank; 10 kg; carpentry difficulty 15; 30s. Additional requirements: {'extra': [('large_nail', 0.2)]}.
- drying_rack (action 1008): mallet on plank; 6 kg; carpentry difficulty 15; 30s. Additional requirements: {'extra': [('rope', 0.5), ('small_nail', 0.1)]}.
- standing_mirror (action 1009): mallet on plank; 4 kg; carpentry difficulty 15; 30s. Additional requirements: {'extra': [('mirror_plate', 2)]}.
- clothing_head (action 1020): sewing_needle on garment_cloth; 0.196 kg; clothmaking difficulty 5; 30s. Additional requirements: {'extra': [('thread', 0.004)], 'tools': ['metal_shears']}.
- clothing_torso (action 1021): sewing_needle on garment_cloth; 0.588 kg; clothmaking difficulty 5; 30s. Additional requirements: {'extra': [('thread', 0.012)], 'tools': ['metal_shears']}.
- clothing_left_arm (action 1022): sewing_needle on garment_cloth; 0.1568 kg; clothmaking difficulty 5; 30s. Additional requirements: {'extra': [('thread', 0.0032)], 'tools': ['metal_shears']}.
- clothing_right_arm (action 1023): sewing_needle on garment_cloth; 0.1568 kg; clothmaking difficulty 5; 30s. Additional requirements: {'extra': [('thread', 0.0032)], 'tools': ['metal_shears']}.
- clothing_left_hand (action 1024): sewing_needle on garment_cloth; 0.0588 kg; clothmaking difficulty 5; 30s. Additional requirements: {'extra': [('thread', 0.0012)], 'tools': ['metal_shears']}.
- clothing_right_hand (action 1025): sewing_needle on garment_cloth; 0.0588 kg; clothmaking difficulty 5; 30s. Additional requirements: {'extra': [('thread', 0.0012)], 'tools': ['metal_shears']}.
- clothing_left_leg (action 1026): sewing_needle on garment_cloth; 0.2744 kg; clothmaking difficulty 5; 30s. Additional requirements: {'extra': [('thread', 0.0056)], 'tools': ['metal_shears']}.
- clothing_right_leg (action 1027): sewing_needle on garment_cloth; 0.2744 kg; clothmaking difficulty 5; 30s. Additional requirements: {'extra': [('thread', 0.0056)], 'tools': ['metal_shears']}.
- clothing_left_foot (action 1028): sewing_needle on garment_cloth; 0.098 kg; clothmaking difficulty 5; 30s. Additional requirements: {'extra': [('thread', 0.002)], 'tools': ['metal_shears']}.
- clothing_right_foot (action 1029): sewing_needle on garment_cloth; 0.098 kg; clothmaking difficulty 5; 30s. Additional requirements: {'extra': [('thread', 0.002)], 'tools': ['metal_shears']}.
- padded_head (action 1030): sewing_needle on garment_cloth; 0.3 kg; clothmaking difficulty 15; 30s. Additional requirements: {'extra': [('thread', 0.012), ('fibre', 0.288)], 'tools': ['metal_shears']}.
- padded_torso (action 1031): sewing_needle on garment_cloth; 0.9 kg; clothmaking difficulty 15; 30s. Additional requirements: {'extra': [('thread', 0.036), ('fibre', 0.864)], 'tools': ['metal_shears']}.
- padded_left_arm (action 1032): sewing_needle on garment_cloth; 0.24 kg; clothmaking difficulty 15; 30s. Additional requirements: {'extra': [('thread', 0.0096), ('fibre', 0.2304)], 'tools': ['metal_shears']}.
- padded_right_arm (action 1033): sewing_needle on garment_cloth; 0.24 kg; clothmaking difficulty 15; 30s. Additional requirements: {'extra': [('thread', 0.0096), ('fibre', 0.2304)], 'tools': ['metal_shears']}.
- padded_left_hand (action 1034): sewing_needle on garment_cloth; 0.09 kg; clothmaking difficulty 15; 30s. Additional requirements: {'extra': [('thread', 0.0036), ('fibre', 0.0864)], 'tools': ['metal_shears']}.
- padded_right_hand (action 1035): sewing_needle on garment_cloth; 0.09 kg; clothmaking difficulty 15; 30s. Additional requirements: {'extra': [('thread', 0.0036), ('fibre', 0.0864)], 'tools': ['metal_shears']}.
- padded_left_leg (action 1036): sewing_needle on garment_cloth; 0.42 kg; clothmaking difficulty 15; 30s. Additional requirements: {'extra': [('thread', 0.0168), ('fibre', 0.4032)], 'tools': ['metal_shears']}.
- padded_right_leg (action 1037): sewing_needle on garment_cloth; 0.42 kg; clothmaking difficulty 15; 30s. Additional requirements: {'extra': [('thread', 0.0168), ('fibre', 0.4032)], 'tools': ['metal_shears']}.
- padded_left_foot (action 1038): sewing_needle on garment_cloth; 0.15 kg; clothmaking difficulty 15; 30s. Additional requirements: {'extra': [('thread', 0.006), ('fibre', 0.144)], 'tools': ['metal_shears']}.
- padded_right_foot (action 1039): sewing_needle on garment_cloth; 0.15 kg; clothmaking difficulty 15; 30s. Additional requirements: {'extra': [('thread', 0.006), ('fibre', 0.144)], 'tools': ['metal_shears']}.
- leather_head (action 1040): sewing_needle on leather_sheet; 0.98 kg; leatherworking difficulty 20; 30s. Additional requirements: {'extra': [('thread', 0.02)], 'tools': ['crafting_knife']}.
- leather_torso (action 1041): sewing_needle on leather_sheet; 2.94 kg; leatherworking difficulty 20; 30s. Additional requirements: {'extra': [('thread', 0.06)], 'tools': ['crafting_knife']}.
- leather_left_arm (action 1042): sewing_needle on leather_sheet; 0.784 kg; leatherworking difficulty 20; 30s. Additional requirements: {'extra': [('thread', 0.016)], 'tools': ['crafting_knife']}.
- leather_right_arm (action 1043): sewing_needle on leather_sheet; 0.784 kg; leatherworking difficulty 20; 30s. Additional requirements: {'extra': [('thread', 0.016)], 'tools': ['crafting_knife']}.
- leather_left_hand (action 1044): sewing_needle on leather_sheet; 0.294 kg; leatherworking difficulty 20; 30s. Additional requirements: {'extra': [('thread', 0.006)], 'tools': ['crafting_knife']}.
- leather_right_hand (action 1045): sewing_needle on leather_sheet; 0.294 kg; leatherworking difficulty 20; 30s. Additional requirements: {'extra': [('thread', 0.006)], 'tools': ['crafting_knife']}.
- leather_left_leg (action 1046): sewing_needle on leather_sheet; 1.372 kg; leatherworking difficulty 20; 30s. Additional requirements: {'extra': [('thread', 0.028)], 'tools': ['crafting_knife']}.
- leather_right_leg (action 1047): sewing_needle on leather_sheet; 1.372 kg; leatherworking difficulty 20; 30s. Additional requirements: {'extra': [('thread', 0.028)], 'tools': ['crafting_knife']}.
- leather_left_foot (action 1048): sewing_needle on leather_sheet; 0.49 kg; leatherworking difficulty 20; 30s. Additional requirements: {'extra': [('thread', 0.01)], 'tools': ['crafting_knife']}.
- leather_right_foot (action 1049): sewing_needle on leather_sheet; 0.49 kg; leatherworking difficulty 20; 30s. Additional requirements: {'extra': [('thread', 0.01)], 'tools': ['crafting_knife']}.
- chainmail_head (action 1050): metal_hammer on mail_rings; 1.62 kg; blacksmithing difficulty 30; 30s. Additional requirements: {'extra': [('thread', 0.036), ('leather_sheet', 0.144)], 'tools': []}.
- chainmail_torso (action 1051): metal_hammer on mail_rings; 4.86 kg; blacksmithing difficulty 30; 30s. Additional requirements: {'extra': [('thread', 0.108), ('leather_sheet', 0.432)], 'tools': []}.
- chainmail_left_arm (action 1052): metal_hammer on mail_rings; 1.296 kg; blacksmithing difficulty 30; 30s. Additional requirements: {'extra': [('thread', 0.0288), ('leather_sheet', 0.1152)], 'tools': []}.
- chainmail_right_arm (action 1053): metal_hammer on mail_rings; 1.296 kg; blacksmithing difficulty 30; 30s. Additional requirements: {'extra': [('thread', 0.0288), ('leather_sheet', 0.1152)], 'tools': []}.
- chainmail_left_hand (action 1054): metal_hammer on mail_rings; 0.486 kg; blacksmithing difficulty 30; 30s. Additional requirements: {'extra': [('thread', 0.0108), ('leather_sheet', 0.0432)], 'tools': []}.
- chainmail_right_hand (action 1055): metal_hammer on mail_rings; 0.486 kg; blacksmithing difficulty 30; 30s. Additional requirements: {'extra': [('thread', 0.0108), ('leather_sheet', 0.0432)], 'tools': []}.
- chainmail_left_leg (action 1056): metal_hammer on mail_rings; 2.268 kg; blacksmithing difficulty 30; 30s. Additional requirements: {'extra': [('thread', 0.0504), ('leather_sheet', 0.2016)], 'tools': []}.
- chainmail_right_leg (action 1057): metal_hammer on mail_rings; 2.268 kg; blacksmithing difficulty 30; 30s. Additional requirements: {'extra': [('thread', 0.0504), ('leather_sheet', 0.2016)], 'tools': []}.
- chainmail_left_foot (action 1058): metal_hammer on mail_rings; 0.81 kg; blacksmithing difficulty 30; 30s. Additional requirements: {'extra': [('thread', 0.018), ('leather_sheet', 0.072)], 'tools': []}.
- chainmail_right_foot (action 1059): metal_hammer on mail_rings; 0.81 kg; blacksmithing difficulty 30; 30s. Additional requirements: {'extra': [('thread', 0.018), ('leather_sheet', 0.072)], 'tools': []}.
- plate_head (action 1060): metal_hammer on armour_plate; 2.52 kg; blacksmithing difficulty 40; 30s. Additional requirements: {'extra': [('thread', 0.056), ('leather_sheet', 0.224)], 'tools': []}.
- plate_torso (action 1061): metal_hammer on armour_plate; 7.56 kg; blacksmithing difficulty 40; 30s. Additional requirements: {'extra': [('thread', 0.168), ('leather_sheet', 0.672)], 'tools': []}.
- plate_left_arm (action 1062): metal_hammer on armour_plate; 2.016 kg; blacksmithing difficulty 40; 30s. Additional requirements: {'extra': [('thread', 0.0448), ('leather_sheet', 0.1792)], 'tools': []}.
- plate_right_arm (action 1063): metal_hammer on armour_plate; 2.016 kg; blacksmithing difficulty 40; 30s. Additional requirements: {'extra': [('thread', 0.0448), ('leather_sheet', 0.1792)], 'tools': []}.
- plate_left_hand (action 1064): metal_hammer on armour_plate; 0.756 kg; blacksmithing difficulty 40; 30s. Additional requirements: {'extra': [('thread', 0.0168), ('leather_sheet', 0.0672)], 'tools': []}.
- plate_right_hand (action 1065): metal_hammer on armour_plate; 0.756 kg; blacksmithing difficulty 40; 30s. Additional requirements: {'extra': [('thread', 0.0168), ('leather_sheet', 0.0672)], 'tools': []}.
- plate_left_leg (action 1066): metal_hammer on armour_plate; 3.528 kg; blacksmithing difficulty 40; 30s. Additional requirements: {'extra': [('thread', 0.0784), ('leather_sheet', 0.3136)], 'tools': []}.
- plate_right_leg (action 1067): metal_hammer on armour_plate; 3.528 kg; blacksmithing difficulty 40; 30s. Additional requirements: {'extra': [('thread', 0.0784), ('leather_sheet', 0.3136)], 'tools': []}.
- plate_left_foot (action 1068): metal_hammer on armour_plate; 1.26 kg; blacksmithing difficulty 40; 30s. Additional requirements: {'extra': [('thread', 0.028), ('leather_sheet', 0.112)], 'tools': []}.
- plate_right_foot (action 1069): metal_hammer on armour_plate; 1.26 kg; blacksmithing difficulty 40; 30s. Additional requirements: {'extra': [('thread', 0.028), ('leather_sheet', 0.112)], 'tools': []}.
- paper_mould (action 1200): crafting_knife on plank; 0.2 kg; carpentry difficulty 10; 15s. Additional requirements: {'extra': [('fibre', 0.02)]}.
- paper (action 1201): paper_mould on paper_pulp; 0.01 kg; clothmaking difficulty 10; 15s. Additional requirements: {}.
- ink_bottle (action 1202): hand on clay; 0.2 kg; pottery difficulty 10; 15s. Additional requirements: {}.
- pen_nib (action 1203): metal on small_anvil; 0.01 kg; blacksmithing difficulty 10; 15s. Additional requirements: {'forge': True, 'hot': True}.
- pen_body (action 1204): crafting_knife on plank; 0.02 kg; carpentry difficulty 10; 15s. Additional requirements: {}.
- fountain_pen (action 1205): pen_nib on pen_body; 0.02 kg; writing difficulty 10; 15s. Additional requirements: {'tool_kg': 0.01, 'extra': [('wax', 0.005)]}.
- bookcase (action 1206): mallet on plank; 2 kg; carpentry difficulty 10; 60s. Additional requirements: {'extra': [('plank', 18), ('large_nail', 0.25)]}.
- printing_press (action 1207): mallet on plank; 2 kg; carpentry difficulty 10; 60s. Additional requirements: {'extra': [('plank', 68), ('metal', 10), ('large_nail', 0.5)]}.
- book_binding (action 1208): thread on leather_sheet; 0.1 kg; leatherworking difficulty 10; 15s. Additional requirements: {'tool_kg': 0.02}.
- crucible (action 1209): metal_chisel on rock; 2.0 kg; masonry difficulty 10; 30s. Additional requirements: {}.
- lock (action 1240): metal on small_anvil; 0.55 kg; blacksmithing difficulty 20; 30s. Additional requirements: {'forge': True, 'hot': True}.
- lockpicks (action 1241): metal on small_anvil; 0.05 kg; blacksmithing difficulty 10; 15s. Additional requirements: {'forge': True, 'hot': True}.
- key_mold (action 1242): key on clay; 0.1 kg; pottery difficulty 10; 15s. Additional requirements: {}.
- key (action 1243): metal on key_mold; 0.05 kg; blacksmithing difficulty 10; 15s. Additional requirements: {'forge': True, 'hot': True}.
- lapidary_tool (action 1300): metal on small_anvil; 0.2 kg; blacksmithing difficulty 15; 30s. Additional requirements: {'forge': True, 'hot': True}.
- jewelers_pliers (action 1301): metal on small_anvil; 0.15 kg; blacksmithing difficulty 15; 30s. Additional requirements: {'forge': True, 'hot': True}.
- jewelry_ring (action 1310): metal on small_anvil; 0.005 kg; goldsmithing difficulty 5; 30s. Additional requirements: {'forge': True, 'hot': True, 'precious': True, 'extra': []}.
- necklace (action 1311): metal on small_anvil; 0.05 kg; goldsmithing difficulty 15; 30s. Additional requirements: {'forge': True, 'hot': True, 'precious': True, 'extra': []}.
- bracelet (action 1312): metal on small_anvil; 0.025 kg; goldsmithing difficulty 10; 30s. Additional requirements: {'forge': True, 'hot': True, 'precious': True, 'extra': []}.
- crown (action 1313): metal on small_anvil; 0.3 kg; goldsmithing difficulty 35; 30s. Additional requirements: {'forge': True, 'hot': True, 'precious': True, 'extra': []}.
- sceptre (action 1314): metal on small_anvil; 0.8 kg; goldsmithing difficulty 30; 30s. Additional requirements: {'forge': True, 'hot': True, 'precious': True, 'extra': []}.
- ornate_mirror (action 1315): metal on large_anvil; 4 kg; goldsmithing difficulty 40; 60s. Additional requirements: {'forge': True, 'hot': True, 'precious': True, 'extra': [('mirror_plate', 2)]}.
- goblet (action 1316): metal on small_anvil; 0.15 kg; goldsmithing difficulty 15; 30s. Additional requirements: {'forge': True, 'hot': True, 'precious': True, 'extra': []}.
- ornate_chair (action 1317): metal on large_anvil; 8 kg; goldsmithing difficulty 45; 60s. Additional requirements: {'forge': True, 'hot': True, 'precious': True, 'extra': []}.

### Heating and burning

Open a campfire, furnace or brick oven and drag loose items from your inventory
into its window. Loaded stone crucibles can go into fires and keep each melt
separate. They hold up to 20 kg of ore, metal and charcoal; craft one with a
metal chisel on 2 kg of rock. Empty other containers first; ordinary storage
still prohibits nested containers. Every stored item takes on the heat source's
temperature. Flammable items gain 100 damage per minute above their ignition
threshold: paper/books/notes 230°C, fibre/thread/cloth/clothing 250°C,
wood 300°C, hides/leather 400°C. Logs and peat burn at 900°C so the
existing 500°C charcoal recipe remains useful. Charcoal in the contents is reserved as a steel ingredient;
**Add fuel** consumes it as fuel. Use **Add fuel** to fuel a fire.
Metal, stone and fluids heat without combustion. Existing cooking and smelting
recipes remain available. Bronze forms automatically from 9 copper : 1 tin
at 1085°C; steel from 1 iron : 0.1 charcoal at 1400°C, yielding the iron mass.
Only contents sharing a container react; excess ingredients remain. Alloy
quality is weighted by consumed material quality and condition. Heating, fuel exhaustion and cooling integrate elapsed
time, including offline time; moving an item does not reset its burn damage.
Normal settlement protection affects weathering, not fire damage.

Missing-material errors name the ingredient, required quantity and available
quantity. Recipe checks happen on the server before the timed attempt consumes
resources, including secondary ingredients such as dough in ink.

"""Append-only gardening item/art specifications. Imported by generate_expansion."""
FLOWERS = ['daisy','marigold','lavender','tulip','poppy','sunflower','bluebell','rose','lily','orchid']
ASSETS = [(n,.05,'none','plant',(.5,1.4 if n=='sunflower' else .6,.5),500) for n in FLOWERS] + [
 ('wooden_planter',12,'pine','box',(1.5,.5,.6),2000),
 ('stone_urn',25,'stone','pot',(.6,.9,.6),1000),
 ('raised_planter',20,'pine','box',(2,.8,1),2000),
 ('basket_planter',2,'none','pot',(.6,.5,.6),1000),
 ('box_hedge',20,'pine','hedge',(4,1.2,.7),2000),
 ('privet_hedge',20,'pine','hedge',(4,1.8,.8),2000),
 ('rose_hedge',20,'pine','hedge',(4,1.5,.8),2000),
 ('sphere_topiary',10,'pine','plant',(1.2,1.6,1.2),2000),
 ('spiral_topiary',10,'pine','plant',(1.1,2,1.1),2000),
 ('hare_topiary',10,'pine','plant',(1.2,1.8,1.5),2000),
 ('peacock_topiary',10,'pine','plant',(2,1.8,1.5),2000),
 ('birdbath',25,'stone','pot',(1,1.1,1),1000),
 ('birdhouse',8,'pine','shelf',(.6,2,.6),1000),
 ('insect_hotel',8,'pine','shelf',(.8,1.2,.4),1000),
 ('sundial',25,'stone','table',(.7,1,.7),1000),
 ('garden_trellis',12,'pine','shelf',(2,2,.3),2000),
 ('garden_arch',20,'pine','shelf',(3,3,.8),2000),
 ('garden_bench',15,'pine','table',(1.8,1,.6),2000),
 ('potting_bench',20,'pine','table',(1.6,1.4,.7),2000),
 ('compost_bin',15,'pine','box',(1,1,1),2000),
 ('watering_can',2,'none','pot',(.55,.45,.3),1000),
 ('bouquet',.3,'none','plant',(.35,.45,.35),1000),
 ('wreath',.3,'none','plant',(.5,.08,.5),1000),
 ('pressed_flower_frame',1,'pine','shelf',(.35,.45,.15),1000),
 ('seedling_plug',.05,'none','plant',(.18,.15,.18),500),
 ('dead_plant',.05,'none','plant',(.35,.5,.35),500)]
assert len(ASSETS)==36

def append(item,recipe):
    for n,kg,mat,shape,size,_ in ASSETS: item(n,kg,mat,shape,size)
    for n,kg,shape,size in [
      ('garden_seed',.01,'seed',(.1,.08,.1)),('garden_pollen',.01,'seed',(.08,.05,.08)),
      ('garden_cutting',.05,'plant',(.15,.25,.15)),('cut_flower',.05,'plant',(.15,.4,.15)),
      ('compost',1,'lump',(.2,.15,.2)),('garden_waste',.1,'plant',(.2,.1,.2)),
      ('flower_bed',20,'ground',(4,.08,4)),('hedge_cutting',.1,'plant',(.2,.35,.2))]: item(n,kg,'none',shape,size)
    props=[a[0] for a in ASSETS[10:14]]+[a[0] for a in ASSETS[21:31]]
    for a,n in enumerate(props,330):
        if n in ['stone_urn','birdbath','sundial']:
            recipe(n,'metal_chisel','rock',20,skill='masonry',difficulty=20,ms=30000,action=a)
        elif n=='watering_can':
            recipe(n,'hand','clay',2,skill='pottery',difficulty=10,ms=30000,action=a)
        elif n=='basket_planter':
            recipe(n,'rope_spindle','fibre',2,skill='rope_making',difficulty=10,ms=30000,action=a)
        else: recipe(n,'mallet','plank',2,extra=[('plank',6),('small_nail',.1)],difficulty=20,ms=30000,action=a)

"""Climate content: append-only item and action IDs."""
from equipment_catalogue import PARTS

def append(item, recipe):
    for family,mass in [('plant_clothing',3),('fur_clothing',7)]:
        for part,fraction in PARTS:
            kg=round(mass*fraction,4)
            item(f'{family}_{part}',kg,shape='ground',size=(.4,.12,.5))
            if family=='plant_clothing':
                recipe(f'{family}_{part}','crafting_knife','fibre',kg,skill='clothmaking',difficulty=5,ms=15000,
                       action=1500+PARTS.index((part,fraction)),weighted_quality=True)
            else:
                recipe(f'{family}_{part}','sewing_needle','fur',kg*.7,skill='clothmaking',difficulty=20,ms=30000,
                       action=1510+PARTS.index((part,fraction)),extra=[('garment_cloth',kg*.28),('thread',kg*.02)],weighted_quality=True)
    for name,kg,shape,size in [('fur',1,'ground',(.6,.03,.8)),('cloudberries',.2,'seed',(.15,.08,.15)),
                              ('dates',.2,'seed',(.15,.08,.15)),('palm_fibre',.2,'rope',(.3,.1,.2)),
                              ('kapok_fibre',.2,'lump',(.3,.15,.2)),('tropical_fruit',.3,'lump',(.15,.2,.15)),
                              ('vines',.2,'rope',(.3,.1,.2))]:
        item(name,kg,shape=shape,size=size)
    for index,name in enumerate(['reeds','palm_fibre','kapok_fibre','vines']):
        recipe('fibre','crafting_knife',name,.1,skill='weaving',difficulty=5,ms=10000,action=1520+index)
    # Knap the same material-parametric blade used by the handled knife recipe.
    recipe('crafting_knife_blade','rock','flint',.15,skill='carpentry',difficulty=5,ms=15000,action=1524,weighted_quality=True,inherit_material=True)
    for name,kg,size in [('reindeer',100,(.7,1.5,1.8)),('camel',400,(1,2.2,2.8)),('tapir',180,(.8,1.1,1.8))]:
        item(name,kg,shape='animal',size=size)
        item(name+'_carcass',kg,shape='animal',size=(size[0],.4,size[2]))

"""Append-only wearable catalogue; item identities must not be reordered."""
PARTS = [('head',.10),('torso',.30),('left_arm',.08),('right_arm',.08),('left_hand',.03),('right_hand',.03),('left_leg',.14),('right_leg',.14),('left_foot',.05),('right_foot',.05)]
FAMILIES = [('clothing',2,'clothmaking'),('padded',6,'clothmaking'),('leather',10,'leatherworking'),('chainmail',18,'blacksmithing'),('plate',28,'blacksmithing')]
def append(item,recipe):
    for family,mass,skill in FAMILIES:
        for part,fraction in PARTS:
            item(f'{family}_{part}',round(mass*fraction,4),'iron' if family in ('chainmail','plate') else 'none','ground',(.4,.12,.5))
    for name,kg,mat,shape,size in [
        ('thread',.1,'none','rope',(.15,.15,.15)),('garment_cloth',1,'none','ground',(.6,.04,.5)),
        ('sewing_needle',.01,'iron','tool',(.01,.12,.01)),('scraped_hide',1,'none','ground',(.6,.02,.8)),
        ('tanning_bark',.2,'pine','lump',(.3,.1,.2)),('wet_leather',1,'none','ground',(.6,.02,.8)),
        ('leather_sheet',1,'none','ground',(.6,.03,.8)),('tanning_vat',12,'pine','pot',(1,.8,1)),
        ('drying_rack',8,'pine','shelf',(1.5,1.8,.5)),('mail_rings',1,'iron','lump',(.2,.1,.2)),
        ('armour_plate',1,'iron','ground',(.4,.05,.4)),('mirror_plate',2,'silver','ground',(.8,.02,1.8)),
        ('standing_mirror',6,'pine','shelf',(.9,2,.45))]: item(name,kg,mat,shape,size)
    recipes=[
        ('thread','rope_spindle','fibre',.1,'weaving',{}),
        ('garment_cloth','thread','loom',1,'weaving',{'station':True}),
        ('sewing_needle','metal','small_anvil',.01,'blacksmithing',{'forge':True,'hot':True}),
        ('scraped_hide','crafting_knife','animal_pelt',1,'leatherworking',{}),
        ('mail_rings','metal','small_anvil',1,'blacksmithing',{'forge':True,'hot':True}),
        ('armour_plate','metal','large_anvil',1,'blacksmithing',{'forge':True,'hot':True}),
        ('mirror_plate','metal','large_anvil',2,'blacksmithing',{'forge':True,'hot':True}),
        ('tanning_vat','mallet','plank',10,'carpentry',{'extra':[('large_nail',.2)]}),
        ('drying_rack','mallet','plank',6,'carpentry',{'extra':[('rope',.5),('small_nail',.1)]}),
        ('standing_mirror','mallet','plank',4,'carpentry',{'extra':[('mirror_plate',2)]})]
    for action,(out,tool,mat,kg,skill,kw) in enumerate(recipes,1000):
        recipe(out,tool,mat,kg,skill=skill,difficulty=15,ms=30000,action=action,weighted_quality=True,**kw)
    action=1020
    for family,mass,skill in FAMILIES:
        for part,fraction in PARTS:
            kg=round(mass*fraction,4)
            mat={'clothing':'garment_cloth','padded':'garment_cloth','leather':'leather_sheet','chainmail':'mail_rings','plate':'armour_plate'}[family]
            extras=[('thread',round(kg*.02,6))]
            if family=='padded': extras.append(('fibre',round(kg*.48,6)))
            if family in ('chainmail','plate'): extras.append(('leather_sheet',round(kg*.08,6)))
            main=round(kg-sum(w for _,w in extras),6)
            recipe(f'{family}_{part}','sewing_needle' if family not in ('chainmail','plate') else 'metal_hammer',mat,main,skill=skill,difficulty={'clothing':5,'padded':15,'leather':20,'chainmail':30,'plate':40}[family],ms=30000,action=action,extra=extras,tools=['metal_shears'] if family in ('clothing','padded') else ['crafting_knife'] if family=='leather' else [],weighted_quality=True,inherit_material=family in ('chainmail','plate'))
            action+=1

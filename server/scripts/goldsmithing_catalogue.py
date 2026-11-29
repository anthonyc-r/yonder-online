"""Append-only Goldsmithing content. Metal masses use iron-equivalent geometry."""
def append(item, recipe):
    for n, kg, mat, shape, size in [
        ('rough_gem',.0002,'stone','gem',(.018,.018,.018)),
        ('cut_gem',.00014,'stone','gem',(.014,.01,.014)),
        ('lapidary_tool',.2,'iron','tool',(.035,.2,.035)),
        ('jewelers_pliers',.15,'iron','tool',(.06,.18,.025)),
        ('jewelry_ring',.005,'gold','jewelry',(.025,.012,.025)),
        ('necklace',.05,'gold','jewelry',(.19,.22,.035)),
        ('bracelet',.025,'gold','jewelry',(.075,.025,.065)),
        ('crown',.3,'gold','jewelry',(.24,.13,.24)),
        ('sceptre',.8,'gold','tool',(.09,.65,.09)),
        ('ornate_mirror',4,'gold','shelf',(.9,2,.45)),
        ('goblet',.15,'gold','pot',(.1,.2,.1)),
        ('ornate_chair',8,'gold','chair',(.65,1.3,.65)),
    ]: item(n,kg,mat,shape,size)
    for a,n,kg in [(1300,'lapidary_tool',.2),(1301,'jewelers_pliers',.15)]:
        recipe(n,'metal','small_anvil',kg,skill='blacksmithing',difficulty=15,ms=30000,forge=True,hot=True,weighted_quality=True,action=a)
    for a,(n,kg,d) in enumerate([('jewelry_ring',.005,5),('necklace',.05,15),('bracelet',.025,10),('crown',.3,35),('sceptre',.8,30),('ornate_mirror',4,40),('goblet',.15,15),('ornate_chair',8,45)],1310):
        recipe(n,'metal','large_anvil' if kg>=4 else 'small_anvil',kg,skill='goldsmithing',difficulty=d,ms=60000 if kg>=4 else 30000,forge=True,hot=True,weighted_quality=True,precious=True,extra=[('mirror_plate',2)] if n=='ornate_mirror' else [],action=a)

"""Generate server catalogue and presentation-only client asset metadata.
Gameplay numbers are emitted only into the Erlang server.
"""
from pathlib import Path
import json
root=Path(__file__).resolve().parents[2]
items=[]
def item(name,kg=.2,mat='none',shape='lump',size=(.25,.15,.2)):
    items.append(dict(name=name,kg=kg,mat=mat,shape=shape,size=size))
for n,w,m in [('iron_ore',20,'stone'),('iron',1,'iron'),('small_nail',.02,'iron'),('large_nail',.05,'iron'),('plank',2,'pine'),('limestone',20,'stone'),('crushed_limestone',1,'stone'),('lime',1,'stone'),('clay',20,'stone'),('mortar',1,'stone'),('brick',20,'stone'),('cobblestones',20,'stone'),('paving_slab',20,'stone'),('fibre',.1,'none'),('rope',.5,'none'),('wax',.1,'none'),('wick',.01,'none'),('raw_meat',.3,'none'),('animal_pelt',1,'none'),('dough',.2,'none')]: item(n,w,m, 'brick' if n in ['brick','paving_slab','plank'] else 'lump')
item('small_anvil',1,'iron','anvil',(.4,.3,.25)); item('large_anvil',5,'iron','anvil',(.8,.6,.45))
item('mallet_head',1,'pine','head'); item('mallet',1.1,'pine','tool')
item('rope_spindle',.2,'pine','tool'); item('fire_drill',.1,'pine','tool')
toolspec=[('crafting_knife','blade',.15,'handle','small'),('iron_hammer','head',1,'handle','small'),('iron_hatchet','head',1,'handle','small'),('iron_chisel','head',.3,'handle','small'),('iron_sickle','blade',.3,'handle','small'),('iron_shears','blade',.2,None,'small'),('iron_shovel','head',1,'shaft','large'),('iron_pickaxe','head',2,'shaft','large'),('iron_rake','head',1,'shaft','large'),('iron_axe','head',2,'shaft','large'),('iron_saw','blade',1,'handle','large'),('iron_longsword','blade',2,'handle','large')]
for n,part,w,handle,anvil in toolspec:
    item(n+'_'+part,w,'iron','head'); item(n,w+( .2 if handle=='shaft' else .1) if handle else w*2,'iron','tool',(.35,1.0,.12))
for n,m in [('wooden_fence','pine'),('rock_fence','stone'),('stone_fence','stone'),('tall_stone_wall','stone'),('timber_wall','pine'),('stone_wall','stone'),('wooden_window','pine'),('stone_window','stone'),('wooden_doorway','pine'),('stone_doorway','stone'),('wooden_door','pine'),('wooden_gate','pine'),('iron_gate','iron'),('wooden_roof','pine'),('stone_roof','stone')]: item(n,20,m,'wall',(2,2,.16))
for n in ['building_plan','boundary_frame','packed_dirt','retired_surface_91','cobblestone_paving','slab_paving','tilled_field'] : item(n,20,'stone','ground',(2,.06,2))
for crop in ['wheat','barley','flax','hemp','carrot','onion','potato','flower']:
    item(crop+'_seed',.01,shape='seed',size=(.1,.08,.1)); item(crop,.2,shape='plant',size=(.3,.5,.3)); item(crop+'_crop',.2,shape='plant',size=(.7,.8,.7))
for n,size in [('rabbit',(.4,.4,.6)),('deer',(.6,1.5,1.3))]:
    item(n,5 if n=='rabbit' else 60,shape='animal',size=size); item(n+'_carcass',5 if n=='rabbit' else 60,shape='animal',size=(size[0],size[0],size[2]))
for n,shape,size in [('table','table',(1.5,.8,.8)),('chair','chair',(.5,1,.5)),('bench','table',(1.4,.5,.5)),('stool','table',(.4,.5,.4)),('bed','table',(1,.45,2)),('shelf','shelf',(1,1.5,.35)),('cupboard','shelf',(1,1.6,.5)),('chest','chest',(.9,.6,.5)),('barrel','pot',(.65,.9,.65)),('pelt_rug','ground',(1.2,.03,1.8)),('candle','candle',(.08,.25,.08)),('candleholder','candle',(.18,.2,.18)),('flower_pot','pot',(.4,.4,.4)),('campfire','fire',(.8,.3,.8)),('furnace','oven',(1.2,1.5,1.2)),('brick_oven','oven',(1.8,1.8,1.5))]:
    item(n, .1 if n=='candle' else 20, 'stone' if n in ['flower_pot','furnace','brick_oven'] else 'pine' if n not in ['pelt_rug','candle','candleholder'] else 'none',shape,size)
assert len(items)+23<256
recipes=[]
def recipe(product,tool,material,kg,skill='carpentry',difficulty=10,ms=15000,**kw):
    recipes.append(dict(product=product,tool=tool,material=material,consume_kg=kg,skill=skill,difficulty=difficulty,duration_ms=ms,**kw))
recipe('fire_drill','crude_knife','stick',.1,difficulty=5)
recipe('campfire','stick','log',2,tool_kg=.3,ms=20000)
recipe('plank','iron_saw','log',2)
recipe('rope_spindle','crude_knife','stick',.2)
recipe('mallet_head','crafting_knife','log',1)
recipe('mallet','mallet_head','handle',.1,tool_kg=1,ms=20000)
recipe('small_anvil','iron','iron',1,skill='blacksmithing',ms=20000,combined=True,hot=True)
recipe('large_anvil','iron','small_anvil',5,skill='blacksmithing',difficulty=40,ms=20000,forge=True,hot=True)
for n,w in [('small_nail',.02),('large_nail',.05)]: recipe(n,'iron','small_anvil',w,skill='blacksmithing',forge=True,hot=True)
for n,part,w,handle,anvil in toolspec:
    recipe(n+'_'+part,'iron',anvil+'_anvil',w,skill='blacksmithing',difficulty=40 if n=='iron_longsword' else 20,ms=30000,forge=True,hot=True)
    recipe(n,n+'_'+part,handle or n+'_'+part,.2 if handle=='shaft' else .1 if handle else w,tool_kg=w,ms=20000,difficulty=20)
recipe('crushed_limestone','rock','limestone',1,skill='masonry',difficulty=5)
recipe('mortar','lime','sand',.5,tool_kg=.5,skill='masonry',difficulty=5)
for p in ['brick','cobblestones','paving_slab']: recipe(p,'iron_chisel','rock',20,skill='masonry',difficulty=40 if p=='paving_slab' else 20,ms=30000)
recipe('rope','rope_spindle','fibre',.5,skill='rope_making')
recipe('wick','rope_spindle','fibre',.01,skill='rope_making',difficulty=5)
recipe('candle','wick','wax',.1,tool_kg=.01)
recipe('candleholder','iron','small_anvil',.2,skill='blacksmithing',forge=True,hot=True)
recipe('flower_pot','hand','clay',2,skill='pottery',difficulty=20,ms=30000)
recipe('pelt_rug','crafting_knife','animal_pelt',1)
for p in ['table','chair','bench','stool','bed','shelf','cupboard','chest','barrel']:
    recipe(p,'mallet','plank',2,extra=[('plank',8),('large_nail',.25)],difficulty=20,ms=30000)
for p in ['furnace','brick_oven']: recipe(p,'mallet','brick',20,extra=[('brick',180),('mortar',10)],skill='masonry',difficulty=40,ms=60000)
for p in ['wheat','barley']: recipe('dough','rock',p,.2,difficulty=5)
for p in ['flax','hemp']: recipe('fibre','crafting_knife',p,.1,skill='farming',difficulty=5)
# User revision: metal parts are material-parametric; wildlife does not flee.
for it in items:
    if it['name']=='iron': it['name']='metal'
    elif it['name'].startswith('iron_') and it['name']!='iron_ore': it['name']=it['name'].replace('iron_','metal_',1)
for r in recipes:
    for key in ['product','tool','material']:
        value=r[key]
        if value=='iron': r[key]='metal'
        elif value.startswith('iron_') and value!='iron_ore': r[key]=value.replace('iron_','metal_',1)
for metal in ['copper','tin','silver','gold','lead']:
    item(metal+'_ore',20,'stone')
item('charcoal',1)
# Append-only durable IDs (145 onward); retain additions made after the original expansion.
item('mine_section',1,'stone','box',(4,3,4))
for name,kg,size in [('wolf',45,(.6,.85,1.4)),('bear',250,(1.2,1.4,2)),('horse',350,(.85,1.9,2.4)),('dog',25,(.45,.65,1))]:
    item(name,kg,shape='animal',size=size)
    item(name+'_carcass',kg,shape='animal',size=(size[0],{'wolf':.4,'bear':.6,'horse':.6,'dog':.3}[name],size[2]))
item('animal_feeder',20,'pine','box',(1.2,.6,.8))
item('wooden_spear',.2,'pine','spear',(.04,2,.04))
item('wooden_shield',2.1,'pine','brick',(.65,.07,.8))
item('metal_hook',.01,'iron','hook',(.025,.04,.01))
item('fishing_rod',.26,'pine','rod',(.04,2,.04))
item('worms',.05,shape='worms',size=(.08,.02,.08))
for name,kg,size in [('trout',.5,(.08,.12,.35)),('perch',.3,(.07,.13,.25)),('eel',.6,(.04,.05,.6)),('pike',1.5,(.10,.13,.55)),('carp',1.2,(.14,.2,.4)),('mackerel',.4,(.07,.09,.3)),('bass',1,(.1,.17,.4)),('cod',1.5,(.12,.18,.5))]:
    item(name,kg,shape='fish',size=size)
item('cooked_fish',.3,shape='fish',size=(.08,.1,.3))
# Civic structures and currency retain append-only type IDs (169 onward).
item('settlement_marker',200,'stone','settlement',(2,2.5,2))
item('watchtower',2400,'stone','tower',(8,12,8))
item('market_stall',30,'pine','market',(3,2.5,2))
item('mint',250,'stone','mint',(2,1.4,2))
item('silver_coin',.01,'silver','coin',(.025,.003,.025))
item('guard',80,'none','guard',(.6,1.85,.4))
item('guard_corpse',80,'none','guard_corpse',(.6,.25,1.85))
item('settlement_writ',.1,'none','ground',(.25,.01,.35))
item('settlement_trader',80,'none','trader',(1.4,1.85,.8))
# Boats append to existing durable IDs; never insert before this section.
for n,kg,shape,size in [
 ('keel',10,'brick',(.3,.35,3)),('stem_piece',5,'tool',(.25,1.4,.4)),
 ('hull_rib',4,'tool',(1.5,.8,.15)),('mast',20,'tool',(.25,5,.25)),
 ('rudder',5,'brick',(.1,1.3,.6)),('oar',2,'tool',(.18,.08,2.5)),
 ('loom',20,'shelf',(1.5,1.6,.8)),('sailcloth',1,'ground',(.6,.05,.5)),
 ('sail',6,'rope',(.8,.3,.4))]:
    item(n,kg,'none' if n in ['sailcloth','sail'] else 'pine',shape,size)
for n,kg,size in [('rowboat',280,(1.6,1,4.5)),('small_sailing_boat',650,(2.5,6,7)),
                  ('caravel',1600,(5,13,18)),('carrack',2700,(8,18,26)),('galleon',3800,(8,22,32))]:
    item(n,kg,'pine','ship',size)
for n,size in [('rowboat_frame',(1.6,1,4.5)),('small_sailing_boat_frame',(2.5,1.3,7)),
               ('caravel_frame',(5,2.7,18)),('carrack_frame',(8,4.3,26)),('galleon_frame',(8,5,32))]:
    item(n,15,'pine','ship',size)
# Holds reuse chest art; their identities are fixed ship-owned containers.
item('ship_hold',1,'pine','chest',(.9,.6,.5))
# Explicit action IDs preserve the recipes added after the original expansion.
recipe('animal_feeder','mallet','plank',2,extra=[('plank',8),('large_nail',.25)],ms=30000,action=316)
recipe('wooden_spear','crafting_knife','shaft',.2,difficulty=5,action=317)
recipe('wooden_shield','mallet','plank',2,ms=20000,extra=[('small_nail',.1)],action=318)
recipe('metal_hook','metal','small_anvil',.01,skill='blacksmithing',forge=True,hot=True,action=319)
recipe('fishing_rod','crude_knife','shaft',.2,extra=[('rope',.05),('metal_hook',.01)],action=320)
for action,n,kg in [(321,'keel',10),(322,'stem_piece',5),(323,'hull_rib',4),
                    (324,'mast',20),(325,'rudder',5),(326,'oar',2)]:
    recipe(n,'metal_saw','log',kg,difficulty=20,ms=30000,action=action)
recipe('loom','mallet','plank',2,extra=[('plank',16),('large_nail',.5),('rope',1.5)],ms=60000,action=327)
recipe('sailcloth','fibre','loom',1,skill='weaving',difficulty=15,ms=30000,station=True,action=328)
recipe('sail','metal_shears','sailcloth',5,extra=[('rope',1)],skill='weaving',difficulty=20,ms=30000,action=329)
from gardening_catalogue import append as append_gardening
append_gardening(item, recipe)
from equipment_catalogue import append as append_equipment
append_equipment(item, recipe)
from documents_catalogue import append as append_documents
append_documents(item, recipe)
item('crucible',2.0,'stone','pot',(.25,.2,.25))
recipe('crucible','metal_chisel','rock',2.0,skill='masonry',difficulty=10,ms=30000,action=1209)
item('lock',.5,'iron','lock',(.10,.15,.04))
item('key',.05,'iron','key',(.04,.10,.01))
item('key_mold',.10,'stone','key_mold',(.08,.14,.025))
item('lockpicks',.05,'iron','lockpicks',(.035,.16,.01))
recipe('lock','metal','small_anvil',.55,skill='blacksmithing',difficulty=20,ms=30000,forge=True,hot=True,action=1240)
recipe('lockpicks','metal','small_anvil',.05,skill='blacksmithing',difficulty=10,ms=15000,forge=True,hot=True,action=1241)
recipe('key_mold','key','clay',.10,skill='pottery',difficulty=10,ms=15000,action=1242)
recipe('key','metal','key_mold',.05,skill='blacksmithing',difficulty=10,ms=15000,forge=True,hot=True,action=1243)
from goldsmithing_catalogue import append as append_goldsmithing
append_goldsmithing(item,recipe)
item('banner',1.02,'none','banner',(.75,1.4,.04))
recipe('banner','sewing_needle','garment_cloth',1,skill='clothmaking',difficulty=15,ms=30000,extra=[('thread',.02)],action=1403,inherit_material=False)
from ecology_catalogue import append as append_ecology
append_ecology(item,recipe)
item('compass',.1,'iron','compass',(.08,.018,.08))
assert len(items)+23 <= 65536, "Item types exceed the u16 protocol"
# Erlang source is the runtime source of truth; generated C++ contains only visual metadata.
def atom(s): return s
# Climate clothing is append-only; basic weaving uses the starter knife.
from climate_catalogue import append as append_climate
append_climate(item,recipe)
from primitive_catalogue import append as append_primitive
append_primitive(item,recipe)
from trap_catalogue import append as append_traps, LABELS as trap_labels
append_traps(item,recipe)
from homestead_catalogue import append as append_homestead
append_homestead(item,recipe)
from trail_crafts_catalogue import append as append_trail_crafts
append_trail_crafts(item,recipe)
from hearths_catalogue import append as append_hearths
append_hearths(item,recipe)
from table_crafts_catalogue import append as append_table_crafts
append_table_crafts(item,recipe)
item('pickaxe_head',2.0,'stone','stone_pickaxe_head',(.5,.2,.16))
item('pickaxe',2.2,'stone','stone_pickaxe',(.5,1.2,.16))
item('handcart',25.0,'pine','handcart',(1.5,1.12,2.7))
item('wooden_rake',.6,'pine','wooden_rake',(.52,1.35,.18))
item('lean_to',10.5,'pine','lean_to',(3.0,2.9,2.6))
# Fit a separately carved wooden hook and prepared line to a shaped shaft.
# Forged hooks remain the route to higher-quality tackle.
recipe('fishing_rod','wooden_fishing_hook','shaft',.2,tool_kg=.01,extra=[('rope',.05)],
       difficulty=1,ms=20000,action=2020,weighted_quality=True,min_chance=75.0,quality_cap=10.0)
# Two ordinary foraged sticks suffice even at the low end of their weight range.
recipe('campfire','stick','stick',.2,tool_kg=.2,ms=20000,action=2021)
recipe('handcart','mallet','plank',2.0,difficulty=35,ms=90000,action=2030,
       weighted_quality=True,extra=[('plank',18.0),('shaft',4.0),('large_nail',.5),('rope',.5)],
       tools=['metal_saw'],inherit_material=True)
recipe('wooden_rake_head','crude_knife','log',.35,difficulty=5,ms=20000,action=2040,
       weighted_quality=True,inherit_material=True)
recipe('lean_to','crude_knife','stick',.2,difficulty=5,ms=60000,action=2041,
       weighted_quality=True,extra=[('stick',3.8),('fibre',.5),('reeds',6.0)],
       extra_alternatives={'reeds':['reeds','fibre']})

from underwater_catalogue import append as append_underwater
append_underwater(item,recipe)
from tool_components_catalogue import append as append_tool_components
append_tool_components(item,recipe)
from court_catalogue import append as append_courts
append_courts(item,recipe)
# Append-only well type; construction is a physical site, not an inventory recipe.
item('well',210.0,'stone','well',(1.8,1.1,1.8))
item('rappel_line',1.0,'none','rappel_line',(.08,1.0,.08))
# One inert type carries all unfinished products; durable IDs stay append-only.
item('unfinished_craft',0.1,'none','box',(.4,.25,.4))
from horse_care_catalogue import append as append_horse_care
append_horse_care(item,recipe)
from staged_crafting_catalogue import apply as apply_staged_crafting
apply_staged_crafting(recipes, items)
from progression_catalogue import apply as apply_progression
apply_progression(recipes)

def erl(x):
    if isinstance(x,bool): return 'true' if x else 'false'
    if isinstance(x,str): return atom(x)
    if isinstance(x,tuple): return '{'+','.join(map(erl,x))+'}'
    if isinstance(x,list): return '['+','.join(map(erl,x))+']'
    if isinstance(x,dict): return '#{'+','.join(str(k)+'=>'+erl(v) for k,v in x.items())+'}'
    return str(float(x)) if isinstance(x,float) else str(x)
lines=['-module(yonder_catalogue).','-on_load(index_items/0).','-export([items/0, item/1, type_id/1, from_id/1, name/1, recipes/0, recipe/1, skills/0]).','skills() -> [foraging,carpentry,digging,woodcutting,blacksmithing,masonry,farming,hunting,pottery,rope_making,mind,mining,prospecting,construction,paving,animal_husbandry,weaponry,defence,butchering,climbing,fishing,lawkeeper,weaving,gardening,clothmaking,leatherworking,strength,writing,lockpicking,goldsmithing,repair,swimming].','items() -> [']
for i,it in enumerate(items,23):
    if i == 91:
        lines.append('    %% ID 91 is retired; never renumber durable item IDs.')
        continue
    lines.append('    '+erl(dict(id=i,type=it['name'],weight=float(it['kg']),material=it['mat']))+(',' if i<22+len(items) else '].'))
lines += ['index_items()->',
    '    Items=items(),ByType=maps:from_list([{maps:get(type,I),I}||I<-Items]),',
    '    ById=maps:from_list([{maps:get(id,I),maps:get(type,I)}||I<-Items]),',
    '    true=map_size(ByType)=:=length(Items),true=map_size(ById)=:=length(Items),',
    '    persistent_term:put({?MODULE,items},{ByType,ById}),ok.',
    'item(T) -> {ByType,_}=persistent_term:get({?MODULE,items}),maps:get(T,ByType,#{}).',
    'type_id(T) -> maps:get(id,item(T)).','from_id(91) -> packed_dirt;',
    'from_id(Id) -> {_,ById}=persistent_term:get({?MODULE,items}),maps:get(Id,ById,scrap).',
    *['name(%s) -> <<"%s">>;' % pair for pair in trap_labels.items()],
    'name(rappel_line) -> <<"Rappel line">>;',
    'name(T) -> binary:replace(atom_to_binary(T,utf8), <<"_">>, <<" ">>, [global]).',
    'recipe(A) -> case [R || #{action:=Id}=R<-recipes(),Id=:=A] of [R]->R; []->none end.','recipes() -> [']
for i,r in enumerate(recipes,256): lines.append('    '+erl(dict(action=r.get('action',i),**{k:v for k,v in r.items() if k!='action'}))+(',' if i<255+len(recipes) else '].'))
(root/'server/src/yonder_catalogue.erl').write_text('\n'.join(lines)+'\n')
for it in items:
    if it['name']=='boundary_frame': it['size']=(2,1.1,.16); it['shape']='frame'
# Presentation proportions, independent of inventory mass.
visual_overrides={
 'small_nail':('nail',(.025,.09,.025)), 'large_nail':('nail',(.04,.16,.04)),
 'plank':('brick',(1.5,.045,.22)), 'brick':('brick',(.5,.2,.25)),
 'paving_slab':('brick',(.7,.06,.7)), 'rope':('rope',(.35,.12,.35)),
 'fibre':('rope',(.25,.05,.15)), 'wick':('rope',(.06,.03,.06)),
 'raw_meat':('lump',(.22,.08,.16)), 'animal_pelt':('ground',(.6,.015,.85)),
 'wax':('lump',(.12,.08,.1)), 'metal':('brick',(.25,.09,.15)),
 'mallet':('tool',(.3,.65,.16)), 'rope_spindle':('tool',(.15,.35,.1)),
 'fire_drill':('tool',(.18,.3,.12))}
for it in items:
    if it['name'] in visual_overrides: it['shape'],it['size']=visual_overrides[it['name']]
for it in items:
    n=it['name']
    if n in ['timber_wall','stone_wall','wooden_window','stone_window','wooden_doorway','stone_doorway','wooden_door']: it['size']=(2,2.8,.32 if n in ['stone_wall','stone_window','stone_doorway'] else .16)
    elif n=='tall_stone_wall': it['size']=(2,3.2,.3)
    elif n in ['rock_fence','stone_fence','wooden_fence']: it['size']=(2,1.2,.2)
    elif n.endswith('_blade') and 'longsword' in n: it['size']=(.1,1.2,.035)
    elif n=='crafting_knife': it['size']=(.08,.3,.04)
    elif n=='crafting_knife_blade': it['size']=(.055,.22,.015)
    elif n in ['metal_shovel','metal_rake','metal_axe','metal_pickaxe']: it['size']=(.5,1.2,.12)
    elif n in ['metal_hammer','metal_hatchet','metal_chisel','metal_sickle','metal_saw','metal_shears']: it['size']=(.3,.5,.08)
    elif n in ['potato','onion','carrot']: it['shape']='lump';it['size']=(.12,.1,.12) if n!='carrot' else (.05,.2,.05)
    elif n in ['wheat','barley']: it['shape']='seed';it['size']=(.18,.1,.18)
# Construction spans 4 m tiles; keep its height and thickness unchanged.
for it in items:
    if it['shape'] in ['wall','frame'] and it['name'] != 'paper_mould':
        x,y,z=it['size']; it['size']=(x*2,y,z)
    elif it['name'] in ['building_plan','packed_dirt','retired_surface_91','cobblestone_paving','slab_paving','tilled_field']:
        x,y,z=it['size']; it['size']=(x*2,y,z*2)
# C++ function uses IDs rather than gameplay enum duplication.
visual=['// Generated by server/scripts/generate_expansion.py. Presentation only.','#pragma once','#include <cstdint>','namespace yonder {','struct ExpansionVisual { const char* name; const char* shape; float x,y,z; };','inline ExpansionVisual expansionVisual(uint16_t type) { switch(type) {']
for i,it in enumerate(items,23):
    if i == 91: continue
    visual.append('case %d: return {"%s","%s",%sf,%sf,%sf};'%(i,('settlement token' if it['name']=='settlement_marker' else trap_labels.get(it['name'],it['name'].replace('_',' '))),it['shape'],*[str(float(v)) for v in it['size']]))
visual+=['default: return {"item","lump",.2f,.15f,.2f};','}}','}']
(root/'client/src/ExpansionVisuals.h').write_text('\n'.join(visual)+'\n')
# Keep the wire decoder's append-only item bound aligned with this catalogue.
import re
protocol_path=root/'client/src/Protocol.h'
protocol_path.write_text(re.sub(r'constexpr int kItemTypeCount = \d+;',
    f'constexpr int kItemTypeCount = {23+len(items)};',protocol_path.read_text()))
manifest=['# Required expansion models','','All placeholders are procedural box assemblies. Dimensions are metres; pivot is ground-centre. Asset keys are stable item names. Replace presentation assets without changing server rules.','']
imported_models_path=root/'client/assets/model-manifest.json'
imported_models={m['type'] for m in json.loads(imported_models_path.read_text())} if imported_models_path.exists() else set()
for i,it in enumerate(items,23):
    if i in [90,91,92,93,94]: continue # terrain materials, not models
    presentation = ('Meshy T2 model and rendered icon (nominal dimensions; imported proportions preserved)'
                    if i >= 305 and i in imported_models else 'procedural model and icon' if i >= 305 else 'placeholder')
    manifest += [f"- `{it['name']}` (type {i}): {it['shape']} {presentation}; {' × '.join(map(str,it['size']))} m; ground-centre pivot."]
manifest+=['','## State variants','','- Metal: cold/hot material tint.','- Buildings: plan marker, frame, partial progress, complete, damaged; doors and gates open/closed.','- Plants: seedling, growing, mature, dead; flower pots empty/soil/planted.','- Wildlife: idle, moving, carcass.','- Fires, ovens, candles: lit/unlit.','- Existing item audit: types 0–22 retain their current world models. Sticks, soil, sand, peat, rocks, scrap, shafts, handles, food and water use existing primitive placeholders; wooden walls use the existing fence mesh; crude knives, stone shovel/hatchet heads and tools use their existing meshes; corpse/skeleton use the character death model; logs/felled trees use existing timber meshes. All activated legacy items also have a held primitive fallback. Replace these primitive assets alongside the expansion models if final art is required.', '- Legacy shaft: 0.04 × 1.2 × 0.04 m; handle: 0.035 × 0.3 × 0.035 m; pivot at grip for held use, ground-centre for world use. Existing code applies held attachment transforms.', '- Material variants share geometry: iron, steel, copper, tin, bronze, silver, gold and lead. Author cold and hot surfaces for each metal.', '- Potato planting material is a tuber (the stable internal asset key is potato_seed).', '- Placeholder locomotion follows server positions; dedicated skeletal wildlife clips are replacement art requirements, not required to run the prototype.']
(root/'docs/required-models.md').write_text('\n'.join(manifest)+'\n')
ref=['# Expansion recipes','','Generated from `server/scripts/generate_expansion.py`; runtime rules live in `yonder_catalogue.erl`. All weights are kg; durations are base seconds before stamina scaling. Incremental recipes consume the listed bill across the stated number of contributions; each contribution uses the listed duration.','']
for i,r in enumerate(recipes,256):
    incremental = f" Incremental: {len(r['staged']['bundles'])} contributions." if 'staged' in r else ''
    reliability = f" Minimum success: {r['min_chance']:g}%." if 'min_chance' in r else ''
    ref.append(f"- {r['product']} (action {r.get('action',i)}): {r['tool']} on {r['material']}; {r['consume_kg']} kg; {r['skill']} difficulty {r['difficulty']}; {r['duration_ms']/1000:g}s. Additional requirements: { {k:v for k,v in r.items() if k in ['extra','tools','tool_kg','forge','hot','combined','precious']} }.{incremental}{reliability}")
recipe_doc=root/'docs/expansion-recipes.md'
old=recipe_doc.read_text() if recipe_doc.exists() else ''
marker='\n### Heating and burning'
tail=old[old.index(marker):] if marker in old else ''
recipe_doc.write_text('\n'.join(ref)+'\n'+tail)
print(len(items),'items;',len(recipes),'recipes')

# Keep authored ship collision shared by matching server/client builds.
from generate_vessel_geometry import generate as generate_vessel_geometry
generate_vessel_geometry()

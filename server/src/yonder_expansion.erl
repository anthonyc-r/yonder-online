-module(yonder_expansion).
-export([describe/4,actions/3,check/4,plan/7,group/1,label/1,duration/1,duration/2,forage/2,
         evolve/2,render/2,spill_contents/1, blocked_edges/1,structure_specs/0,crops/0]).
-export([consume/3,consume_type/3,damage_attempted_materials/2,wear/2,section/3,change_section/4,collapsed_section/1,open_section_edge/4]).
-define(HOUR,3600000).
%% Ten contributions plus stamina recovery put a typical wall near two minutes.
-define(CONSTRUCTION_MS,8000).

crops() -> [wheat,barley,flax,hemp,carrot,onion,potato,flower].
structures() -> [wooden_fence,rock_fence,stone_fence,tall_stone_wall,timber_wall,stone_wall,
 wooden_window,stone_window,wooden_doorway,stone_doorway,wooden_door,wooden_gate,metal_gate,wooden_roof,stone_roof,reed_thatch_roof,heather_thatch_roof,slate_roof,brush_fence,wattle_gate,wattle_wall,wattle_window,wattle_doorway,brush_roof].
%% Keep structures/0 ordered: its offsets are stable protocol action IDs.
boundary_type(T) -> lists:member(T,[wooden_fence,rock_fence,stone_fence,tall_stone_wall,wooden_gate,metal_gate,brush_fence,wattle_gate]).
house_wall_type(T) -> lists:member(T,[timber_wall,stone_wall,wooden_window,stone_window,wooden_doorway,stone_doorway,wooden_door,wattle_wall,wattle_window,wattle_doorway]).
construction_location(T,_,construction) -> boundary_type(T);
construction_location(T,#{type:=building_plan,finished:=true},{sections,_}) -> house_wall_type(T);
construction_location(T,#{type:=building_plan,finished:=true},{roofs,_}) -> lists:member(T,[wooden_roof,stone_roof,reed_thatch_roof,heather_thatch_roof,slate_roof,brush_roof]);
construction_location(_,_,_) -> false.
edge_construction_available(W,T,E) ->
 case edge_building(W,E) of
  none->boundary_type(T);
  B->construction_location(T,B,{sections,E})
 end.
build_type(A) when A>=1460,A=<1465 -> lists:nth(A-1441,structures());
build_type(A) when A>=1420,A=<1422 -> lists:nth(A-1404,structures());
build_type(A) -> lists:nth(A-599,structures()).
structure_specs() -> [{T,spec(T)} || T<-structures()].
spec(T) when T=:=brush_fence;T=:=wattle_gate;T=:=wattle_wall;T=:=wattle_window;T=:=wattle_doorway;T=:=brush_roof -> {stick,0.6,fibre,0.05,4};
spec(reed_thatch_roof)->{reeds,2.0,rope,0.1,10};
spec(heather_thatch_roof)->{heather,2.0,rope,0.1,10};
spec(slate_roof)->{slate_slab,20.0,large_nail,0.05,10};
spec(wooden_fence) -> {plank,2.0,small_nail,0.02,10};
spec(rock_fence) -> {rock,20.0,mortar,1.0,10};
spec(tall_stone_wall) -> {brick,20.0,mortar,1.0,20};
spec(metal_gate) -> {metal,1.0,large_nail,0.05,10};
spec(T) -> case lists:member(T,[stone_fence,stone_wall,stone_window,stone_doorway,stone_roof]) of
 true->{brick,20.0,mortar,1.0,10}; false->{plank,2.0,large_nail,0.05,10} end.
group(2160)->0;
group(2161)->0;
group(A) when A>=2200,A=<2240->0;
group(2170)->1;
group(A) when A>=2180,A=<2184->1;
group(A) when A>=2150,A=<2155->3;
group(A) when A>=1960,A=<1975->6;
group(A) when A>=2140,A=<2141->2;
group(2142)->1;
group(2100)->0;
group(A) when A>=2110,A=<2133->1;
group(A) when A=:=2030;A=:=2040;A=:=2041->1;
group(2020)->2;
group(2021)->2;
group(A) when A>=2000,A=<2007->1;
group(A) when A>=1930,A=<1952->0;
group(A) when A=:=1980;A>=1984,A=<1986->0;
group(1920)->0;
group(A) when A>=1900,A=<1916->1;
group(A) when A>=1800,A=<1817->case yonder_catalogue:recipe(A) of #{tool_kg:=_}->2;_->1 end;
group(A) when A>=1700,A=<1723->1;
group(A) when A>=1470,A=<1490->1;
group(A) when A>=1600,A=<1621->0;
group(A) when A>=1450,A=<1455->1;
group(A) when A>=1460,A=<1465->3;
group(A) when A>=1410,A=<1412->1;
group(A) when A>=1420,A=<1422->3;
group(1425)->0;
group(A) when A=:=1440;A=:=1441->4;
group(1445)->1;
group(1430)->1;group(1431)->0;
group(A) when A=:=1415;A=:=1416->0;
group(1403)->1;
group(A) when A>=1300,A=<1334 -> 1;
group(A) when A>=1340,A=<1347 -> 0;
group(A) when A>=1240,A=<1243 -> 1;
group(A) when A=:=1122;A=:=1123 -> 2;
group(A) when A>=900,A=<949 -> 0;
group(A) when A>=800,A=<804 -> 2;
group(A) when A>=600,A<628 -> 3;
group(A) when A>=425,A=<426 -> 4;
group(A) when A>=500,A<508 -> 0;
group(A) when A>=1200,A=<1209;A>=1000,A=<1069;A>=256,A<400 -> case yonder_catalogue:recipe(A) of #{tool_kg:=_}->2; _->1 end;
group(A) -> yonder_craft:action_group(A).
label(2160)-><<"Continue">>;
label(2161)-><<"Improve">>;
label(A) when A>=2200,A=<2240->yonder_civic_context:label(A);
label(2154)-><<"Well">>;
label(2155)-><<"Continue">>;
label(A) when A>=2150,A=<2153->yonder_civic_construction:label(A);
label(2100)-><<"Gather seabed resource">>;
label(2020)-><<"Fishing rod (wooden hook)">>;
label(1930)-><<"Sit">>;label(1931)-><<"Sleep">>;label(1932)-><<"Stand">>;
label(1940)-><<"Place on surface">>;label(1941)-><<"Take">>;
label(1942)-><<"Rotate left">>;label(1943)-><<"Rotate right">>;
label(1944)-><<"Extinguish">>;label(1945)-><<"Eat">>;label(1946)-><<"Drink">>;
label(1947)-><<"Pour water">>;
label(1948)-><<"Draw water">>;
label(1949)-><<"Place bouquet">>;label(1950)-><<"Remove flowers">>;
label(1951)-><<"Read sundial">>;label(1952)-><<"Ring bell">>;
label(A) when A=:=1980;A>=1984,A=<1986->yonder_rappel:label(A);
label(1920)-><<"Roll die">>;
label(A) when A>=1600,A=<1621->yonder_trap:label(A);
label(A) when A>=1460,A=<1465->yonder:item_name(build_type(A));
label(A) when A=:=1320;A>=1330,A=<1347 -> yonder_goldsmithing:label(A);
label(A) when A>=1250,A=<1252 -> yonder_lock:label(A);
label(A) when A>=1420,A=<1422->yonder:item_name(lists:nth(A-1404,structures()));
label(A) when A=:=1430;A=:=1431->yonder_dye:label(A);
label(1425)-><<"Repair">>;
label(1435)-><<"Plant groundcover">>;
label(1444)-><<"Compost field">>;
label(1440)-><<"Gravel path">>;
label(1441)-><<"Slate paving">>;
label(1442)-><<"Clear road growth">>;
label(A) when A=:=1415;A=:=1416->yonder_preservation:label(A);
label(1240)-><<"Lock and key">>;
label(A) when A>=1100,A=<1104 -> yonder_apparel:label(A);
label(A) when A>=900,A=<949 -> yonder_garden_actions:label(A);
label(A) -> case yonder_catalogue:recipe(A) of
 #{product:=T}->yonder:item_name(T);
 none -> case A of
 400-><<"Damage">>;402-><<"Add fuel">>;403-><<"Light">>;
 410-><<"Plan">>;411-><<"Add to building">>;412-><<"Remove from building">>;413-><<"Finish building">>;
 414-><<"Continue">>;415-><<"Open / close">>;420-><<"Till field">>;421-><<"Tend crop">>;422-><<"Harvest">>;
 423-><<"Pack dirt">>;424-><<"Flatten">>;425-><<"Cobblestones">>;426-><<"Slabs">>;
 430-><<"Dig clay">>;431-><<"Hunt">>;432-><<"Butcher">>;433-><<"Add soil">>;
 436-><<"Quarry rock">>;
 _ when A>=620,A<628->iolist_to_binary([atom_to_binary(lists:nth(A-619,yonder_metal:metals()),utf8)," gate"]);
 _ when A>=600,A<615->yonder:item_name(lists:nth(A-599,structures()));
 _ when A>=500,A<508-><<"Plant">>;
 _-><<"Work">> end end.
%% Continue resolves its recipe's saved base duration from the target at admission.
duration(2160)->20000;
duration(2161)->20000;
duration(A) when A>=2150,A=<2155->8000;
duration(2100)->4000;
duration(A) when A=:=1930;A=:=1931;A>=1940,A=<1944;A>=1947,A=<1952->1000;
duration(1932)->0;
duration(1920)->1000;
duration(A) when A>=1460,A=<1465->?CONSTRUCTION_MS;
duration(A) when A=:=1320;A>=1330,A=<1347 -> yonder_goldsmithing:duration(A);
duration(A) when A>=1420,A=<1422->?CONSTRUCTION_MS;
duration(A) when A=:=1430;A=:=1431->15000;
duration(1425)->?CONSTRUCTION_MS;
duration(1435)->15000;
duration(1444)->15000;
duration(A) when A>=1440,A=<1442->15000;
duration(A) when A=:=1415;A=:=1416->15000;
duration(1252)->30000;
duration(A) when A=:=1250;A=:=1251->0;
duration(1104)->0;
duration(A) when A>=900,A=<949 -> yonder_garden_actions:duration(A);
duration(A) -> case yonder_catalogue:recipe(A) of #{duration_ms:=M}->M; none -> case A of
 400->30000; A0 when A0>=410,A0=<413->0;415->0;402->0;403->5000;
 A0 when A0=:=414;A0>=600,A0<615;A0>=620,A0<628->?CONSTRUCTION_MS;
 431->30000;432->30000;436->30000;A0 when A0>=600->30000;_->15000 end end.
duration(A,P) when A>=2150,A=<2155->yonder_civic_construction:duration(P);
duration(1425,P)->yonder_structure_repair:duration(P);
duration(A,P) when A>=1460,A=<1465;A>=1420,A=<1422;A=:=414;A>=600,A<615;A>=620,A<628 ->
 max(2000,round(?CONSTRUCTION_MS/(1.0+(construction_power(P)-1.0)/50.0)));
duration(A,_) -> duration(A).
construction_skill(P) -> maps:get(construction,maps:get(skills,P,#{}),1.0).
construction_power(P) ->
 Tool=selected(P),Ql=case builder(Tool) of true->yonder_craft:effective_ql(Tool);false->1.0 end,
 max(1.0,(construction_skill(P)+Ql)/2.0).
construction_chance(P,Type) ->
 yonder_primitive:chance(Type,yonder_craft:success_chance(construction_power(P),construction_difficulty(Type),construction_ql(P,Type))).
selected(P) -> case yonder_player:selected_item(P) of {ok,I}->I; _->#{type=>hand,id=>none,quality=>1.0} end.
target(_W,P,{inv,Id}) -> case yonder_player:item_by_id(P,Id) of {ok,I}->I; _->fail(<<"No such item">>) end;
target(W,_P,{item,Id}) -> case maps:find(Id,maps:get(items,W,#{})) of {ok,I}->I; _->fail(<<"No such item">>) end;
target(_,_,_) -> #{}.
%% Two consumed ingredients are interchangeable in the UI. Resolve their recipe
%% roles before consuming them so quantities, metal and colour remain stable.
reversible(R) ->
 maps:is_key(tool_kg,R) andalso not maps:get(forge,R,false) andalso not maps:get(station,R,false).
recipe_inputs(R,I,T) ->
 case direct_fits(R,I,T) of
  true->{I,T};
  false->case reversible(R) andalso direct_fits(R,T,I) of true->{T,I};false->{I,T} end
 end.
fits(R,I,T) ->
 direct_fits(R,I,T) orelse (reversible(R) andalso direct_fits(R,T,I)).
direct_fits(#{tool:=Tool,material:=Mat}=R,I,T) ->
 TT=maps:get(type,I,none), MT=maps:get(type,T,none),
 ToolOK=material_matches(Tool,TT) orelse (Tool=:=crude_knife andalso TT=:=crafting_knife) orelse (Tool=:=mallet andalso TT=:=metal_hammer) orelse (maps:get(product,R)=:=pelt_rug andalso TT=:=metal_shears),
 MatOK=material_matches(Mat,MT) orelse (maps:get(forge,R,false) andalso Mat=:=small_anvil andalso MT=:=large_anvil),
 ToolOK andalso MatOK andalso (not maps:get(precious,R,false) orelse lists:member(yonder_item:material(I),[gold,silver])) andalso maps:get(id,I,none)=/=maps:get(id,T,undefined).

material_matches(stick,shaft)->true;
material_matches(Required,Actual)->Required=:=Actual.

stick_parts(P,Kg)->
 Sticks=lists:sum([yonder_item:weight(I)||I<-maps:get(inventory,P),maps:get(type,I)=:=stick,not yonder_item:is_container(I)]),
 Shafts=lists:sum([yonder_item:weight(I)||I<-maps:get(inventory,P),maps:get(type,I)=:=shaft,not yonder_item:is_container(I)]),
 ensure(Sticks+Shafts+0.000001>=Kg,yonder_craft:material_error(<<"stick or shaft">>,Kg,Sticks+Shafts,<<"kg">>)),
 StickKg=min(Kg,Sticks),ShaftKg=max(0.0,Kg-StickKg),
 [{Type,Mass}||{Type,Mass}<-[{stick,StickKg},{shaft,ShaftKg}],Mass>0].

%% Reserve extra ingredients after the selected material's share. Alternative
%% ingredients can be mixed; return concrete types so the same
%% stacks determine validation, quality, success consumption and failure damage.
recipe_extras(R,Remaining) ->
 Extras=maps:get(extra,R,[]),
 {Resolved,_}=lists:mapfoldl(fun({Type,Kg}=Extra,P)->
    Parts=case maps:find(Type,maps:get(extra_alternatives,R,#{})) of
      {ok,Types}->alternative_parts(P,Types,Kg);
      error->case Type of stick->stick_parts(P,Kg);_->[Extra] end
    end,
    {Parts,lists:foldl(fun({Ty,Mass},Acc)->consume_type(Acc,Ty,Mass) end,P,Parts)}
   end,Remaining,Extras),
 lists:append(Resolved).

alternative_parts(P,Types,Kg)->
 Available=[{Type,lists:sum([yonder_item:weight(I)||I<-maps:get(inventory,P),
     maps:get(type,I)=:=Type,not yonder_item:is_container(I)])}||Type<-Types],
 Total=lists:sum([Mass||{_,Mass}<-Available]),
 Name=iolist_to_binary(lists:join(<<" or ">>,[yonder:item_name(Type)||Type<-Types])),
 ensure(Total+0.000001>=Kg,yonder_craft:material_error(Name,Kg,Total,<<"kg">>)),
 {Parts,_}=lists:mapfoldl(fun({Type,Mass},Need)->Take=min(Mass,Need),
     {{Type,Take},max(0.0,Need-Take)} end,Kg,Available),
 [{Type,Mass}||{Type,Mass}<-Parts,Mass>0].

actions(W,P,{deck_item,_,_}=T)->yonder_vessel_deck:actions(W,P,T)++yonder_improvement:actions(W,P,T);
actions(W,P,{surface_item,_,_,_}=T)->yonder_surface:actions(W,P,T)++yonder_improvement:actions(W,P,T);
actions(W,P,T) ->
 try
  ensure(yonder_context:can_examine(W,P,T),<<"Too far away">>),
  I=selected(P), Obj=target(W,P,T),
  Craft=[maps:get(action,R) || R<-yonder_catalogue:recipes(),fits(R,I,Obj)],
  Extra=extra(W,P,T,I,Obj),
  [{A,menu_label(W,P,A,T,Obj)} || A<-Craft++Extra,menu_available(W,P,A,T,I)] ++ yonder_garden_actions:actions(W,P,T) ++ yonder_apparel:actions(W,P,T) ++ yonder_lock:actions(W,P,T) ++ yonder_goldsmithing:actions(W,P,T) ++ yonder_preservation:actions(W,P,T) ++ yonder_dye:actions(W,P,T) ++ yonder_habitat_planting:actions(W,P,T) ++ yonder_field:compost_actions(W,P,T) ++ yonder_road:actions(W,P,T) ++ yonder_trap:actions(W,P,T) ++ yonder_rest:actions(W,P,T) ++ yonder_surface:actions(W,P,T) ++ yonder_furniture:actions(W,P,T) ++ yonder_lighting:actions(W,P,T) ++ yonder_serving:actions(W,P,T) ++ yonder_vase:actions(W,P,T) ++ yonder_sundial:actions(W,P,T) ++ yonder_bell:actions(W,P,T) ++ yonder_underwater:actions(W,P,T) ++ yonder_structure_repair:actions(W,P,T) ++ yonder_civic_construction:actions(W,P,T) ++ yonder_well:actions(W,P,T) ++ yonder_rappel:actions(W,P,T) ++ yonder_craft_project:actions(W,P,T) ++ yonder_improvement:actions(W,P,T)
 catch throw:{expansion,_}->[] end.
%% Keep active-item requirements and construction state out of material checks:
%% players can still discover work before collecting all its ingredients.
menu_available(_,_,507,_,_) -> false;
menu_available(W,P,1920,T,_) -> yonder_dice:actions(W,P,T)=/=[];
menu_available(W,_,A,{tile,X,Y},I) when A=:=1440;A=:=1441->
 builder(I) andalso dry(W,{X,Y}) andalso yonder_habitat:managed(X,Y) andalso
 case surface(W,{X,Y}) of #{type:=packed_dirt}->true;_->false end;
menu_available(W,_,420,T,I) ->
 rake(I) andalso case yonder_field:target(W,T) of
 {X,Y}->dry(W,{X,Y}) andalso tillable(W,{X,Y});none->false end;
menu_available(W,P,414,T,I) ->
 builder(I) andalso can_continue(W,P,T);
menu_available(W,_,A,T,_) when A>=1460,A=<1464 ->
 edge_construction_available(W,build_type(A),edge(T));
menu_available(W,_,A,T,_) when A>=600,A<613 ->
 edge_construction_available(W,lists:nth(A-599,structures()),edge(T));
menu_available(W,_,A,T,_) when A>=620,A<628 ->
 edge_construction_available(W,metal_gate,edge(T));
menu_available(W,P,415,T,_) ->
 section_matches(W,P,T,fun(S)->complete(S) andalso lists:member(maps:get(type,S),
  [wooden_door,wooden_gate,metal_gate,wooden_doorway,stone_doorway,wattle_gate,wattle_doorway]) end);
menu_available(W,P,402,T,I) -> case yonder_hearths:light(maps:get(type,target(W,P,T),none)) of true->maps:get(type,I)=:=wax;false->lists:member(maps:get(type,I),[log,stick,peat,charcoal]) end;
menu_available(_,_,403,_,I) -> maps:get(type,I)=:=fire_drill;
menu_available(_,_,432,_,I) -> butchering_knife(I);
menu_available(_,_,A,_,I) when A>=500,A<508 -> maps:get(type,I)=:=seed(lists:nth(A-499,crops()));
menu_available(_,_,_,_,_) -> true.
section_matches(W,P,T,Predicate) ->
 try {_,_,S}=section(W,P,T),Predicate(S) catch throw:{expansion,_}->false end.
continuable(S) -> lists:member(maps:get(type,S,none),structures()) andalso not complete(S).
can_continue(W,P,T) ->
 try {O,Key,S}=section(W,P,T),
  continuable(S) andalso construction_location(maps:get(type,S),O,Key)
 catch throw:{expansion,_}->false end.
menu_label(_,_,A,_,_) when A>=500,A<508 -> label(A);
menu_label(W,P,A,T,Obj) ->
 Chance=menu_chance(W,P,A,T,Obj), M=yonder_context:duration_ms(A,P),
 case M of 0->label(A);_->iolist_to_binary(io_lib:format("~s  ~B%",[label(A),round(Chance)])) end.
menu_chance(W,P,414,T,Obj) ->
 try {_,_,S}=section(W,P,T),construction_chance(P,maps:get(type,S))
 catch throw:{expansion,_}->chance(P,414,Obj) end;
menu_chance(W,P,A,T,Obj) -> case yonder_catalogue:recipe(A) of
 #{staged:=_}=R->yonder_craft_project:preview_chance(W,P,R,T);
 _->chance(P,A,Obj)
 end.
chance(P,A,_) when A>=1460,A=<1465 -> construction_chance(P,build_type(A));
chance(P,A,_) when A>=1420,A=<1422 -> construction_chance(P,lists:nth(A-1404,structures()));
chance(P,A,_) when A>=600,A<615 -> construction_chance(P,lists:nth(A-599,structures()));
chance(P,A,_) when A>=620,A<628 -> construction_chance(P,metal_gate);
chance(P,432,_) ->
 Power=(maps:get(butchering,maps:get(skills,P),1.0)+yonder_craft:effective_ql(selected(P)))/2.0,
 yonder_craft:success_chance(Power,20,100.0);
chance(P,A,I) -> case A of
 400->100.0;402->100.0;403->100.0;415->100.0;433->100.0;1920->100.0;
 _-> R=case yonder_catalogue:recipe(A) of none->#{skill=>action_skill(A),difficulty=>action_difficulty(A)};V->V end,
 MaterialQl=case yonder_catalogue:recipe(A) of
  none->case A of C when C>=600,C<615->construction_ql(P,lists:nth(C-599,structures()));C when C>=620,C<628->construction_ql(P,metal_gate);_->100.0 end;
  Recipe->recipe_ql(Recipe,selected(P),I)
 end,
 Chance=yonder_craft:success_chance(maps:get(maps:get(skill,R),maps:get(skills,P),1.0),maps:get(difficulty,R),MaterialQl),
 Product=maps:get(product,R,none),
 max(maps:get(min_chance,R,0.0),yonder_trap:craft_chance(Product,yonder_primitive:chance(Product,Chance))) end.
action_skill(A) when A=:=601;A=:=602;A=:=603;A=:=605;A=:=607;A=:=609;A=:=614 -> masonry;
action_skill(A) when A>=420,A=<422; A>=500,A<508 -> farming;
action_skill(A) when A=:=1440;A=:=1441->paving;
action_skill(A) when A>=423,A=<426 -> paving;
action_skill(A) when A>=427,A=<430;A=:=436 -> masonry;
action_skill(A) when A>=1420,A=<1422 -> construction;
action_skill(431) -> hunting;
action_skill(432) -> butchering;
action_skill(_) -> carpentry.
recipe_ql(#{action:=A},I,O) when A=:=1242;A=:=1243 -> (yonder_craft:effective_ql(I)+yonder_craft:effective_ql(O))/2;
recipe_ql(R,I,O) ->
 case {maps:get(forge,R,false),maps:get(combined,R,false) orelse maps:is_key(tool_kg,R)} of
  {true,_}->yonder_craft:effective_ql(I);
  {_,true}->(yonder_craft:effective_ql(I)+yonder_craft:effective_ql(O))/2;
  _->yonder_craft:effective_ql(O)
 end.
construction_ql(P,T) ->
 {A,_,B,_,_}=spec(T),Is=[I||I<-maps:get(inventory,P),material_matches(A,maps:get(type,I)) orelse material_matches(B,maps:get(type,I))],
 Mass=lists:sum([yonder_item:weight(I)||I<-Is]),
 case Mass>0 of true->lists:sum([yonder_item:weight(I)*yonder_craft:effective_ql(I)||I<-Is])/Mass;false->1.0 end.

construction_difficulty(T) when T=:=brush_fence;T=:=wattle_gate;T=:=wattle_wall;T=:=wattle_window;T=:=wattle_doorway;T=:=brush_roof -> 1;
construction_difficulty(T) -> case lists:member(T,[tall_stone_wall,stone_wall,stone_window,stone_doorway,stone_roof,slate_roof]) of true->40;false->20 end.
action_difficulty(A) when A>=1420,A=<1422 -> construction_difficulty(lists:nth(A-1404,structures()));
action_difficulty(A) when A>=600,A<615 -> construction_difficulty(lists:nth(A-599,structures()));
action_difficulty(A) when A>=420,A=<430 -> 5;
action_difficulty(_) -> 20.
builder(I) -> lists:member(maps:get(type,I),[mallet,metal_hammer]).
cultivable(T)->lists:member(T,[grass,dirt,forest_floor,wildflower_meadow,heather_moor,fertile_silt,mossy_ground]).
tillable(W,{X,Y}=XY)->case surface(W,XY) of
 absent->cultivable(yonder_habitat:surface(W,X,Y));
 #{type:=tilled_field}->true;
 #{type:=Type,crop:=_}->lists:member(Type,[crop_type(C)||C<-crops()]);
 _->false end.
clear_crop(O)->maps:without([crop,planted_at,crop_damage,crop_at,seed_quality],O).
rake(I) -> lists:member(maps:get(type,I),[wooden_rake,metal_rake]).
shovel(I) -> lists:member(maps:get(type,I),[shovel,metal_shovel]).
carcass(Type) -> lists:member(Type,[rabbit_carcass,deer_carcass,wolf_carcass,bear_carcass,horse_carcass,dog_carcass,reindeer_carcass,camel_carcass,tapir_carcass]).
butchering_knife(I) -> lists:member(maps:get(type,I),[crude_knife,crafting_knife]).
butcher_actions(Type) -> case carcass(Type) of true->[432];false->[] end.
extra(_W,_P,{inv,_},_I,#{type:=candle}) -> [403];
extra(_W,_P,{inv,_},_I,O) -> Type=maps:get(type,O),case yonder_hearths:light(Type) of true->[402,403];false->case Type of carved_die->[1920];_->butcher_actions(Type) end end;
extra(_,_,{item,_},_,#{animal:=_}) -> [];
extra(_,_,{item,_},_,#{type:=mine_section}) -> [];
extra(W,P,{item,_},I,O) ->
 Type=maps:get(type,O),
 Damage=case Type=/=building_plan andalso (maps:get(fixed,O,false) orelse furnishing(Type)) of true->[400];false->[] end,
 Heat=case heat_source(Type) orelse yonder_hearths:light(Type) of true->[402,403];false->case Type of candle->[403];_->[] end end,
 Play=case Type of carved_die->[1920];_->[] end,
 Farm=case maps:is_key(crop,O) of true->case rake(I) of true->[421,422];false->[422] end;false->[] end,
 Till=case rake(I) andalso maps:is_key(slot,O) of true->[420];false->[] end,
 Pot=case Type of flower_pot->[433,507];_->[] end,
 Animal=butcher_actions(Type),
 Continue=case maps:is_key(construction,O) of true->[414,415];false->[] end,
 Plan=case Type of building_plan->extra(W,P,{tile,maps:get(tile_x,O),maps:get(tile_y,O)},I,#{});_->[] end,
 Damage++Heat++Farm++Till++Pot++Animal++Continue++Plan++Play;
extra(W,_P,{tile,X,Y},I,_) ->
 Build=case builder(I) of true->case building(W,{X,Y}) of none->[410,411];#{finished:=false}->[411,412,413];B->[613,614,1420,1421,1422,1465]++case maps:is_key({X,Y},maps:get(roofs,B,#{})) of true->[414,400];false->[] end end;false->[] end,
 Ground=case shovel(I) of true->[423];false->[] end,
 Pave=case builder(I) of true->[424,425,426,1440,1441];false->[] end,
 Till=case rake(I) of true->[420];false->[] end,
 Seeds=[500+N || {C,N}<-lists:zip(crops(),lists:seq(0,7)), maps:get(type,I)=:=seed(C)],
 Build++Ground++Pave++Till++Seeds;
extra(_W,_P,{K,_,_,_},I,_) when K=:=edge;K=:=wall ->
 case builder(I) of true->lists:seq(600,611)++lists:seq(620,627)++lists:seq(1460,1464)++[414,400,415];false->[400,415] end;
extra(_,_,_,_,_) -> [].

check(W,P,A,T) -> case plan(W,P,A,T,erlang:system_time(millisecond),fun()->0 end,validate) of {ok,_}->ok; E->E end.
plan(W,P,2161,T,Now,_Alloc,Roll)->yonder_improvement:plan(W,P,T,Now,Roll);
plan(W,P,2160,T,Now,Alloc,Roll)->yonder_craft_project:plan(W,P,T,Now,Alloc,Roll);
plan(W,P,A,T,Now,Alloc,Roll) when A=:=1980;A=:=1986->yonder_rappel:plan(W,P,A,T,Now,Alloc,Roll);
plan(_,_,A,_,_,_,_) when A>=1981,A=<1983->{error,<<"Choose Establish rope line">>};
plan(W,P,A,T,Now,Alloc,Roll) when A>=2154,A=<2155->yonder_well:plan(W,P,A,T,Now,Alloc,Roll);
plan(W,P,A,T,Now,Alloc,Roll) when A>=2150,A=<2153->yonder_civic_construction:plan(W,P,A,T,Now,Alloc,Roll);
plan(W,P,1425,T,Now,_Alloc,Roll)->yonder_structure_repair:plan(W,P,T,Now,Roll);
plan(W,P,2100,T,Now,Alloc,Roll)->yonder_underwater:plan(W,P,2100,T,Now,Alloc,Roll);
plan(W,P,A,{deck_item,_,_}=T,Now,Alloc,Roll)->yonder_vessel_deck:plan(W,P,A,T,Now,Alloc,Roll);
plan(W,P,A,T,Now,Alloc,Roll) when A>=1600,A=<1621->yonder_trap:plan(W,P,A,T,Now,Alloc,Roll);
plan(W,P,1435,T,Now,Alloc,Roll)->yonder_habitat_planting:plan(W,P,1435,T,Now,Alloc,Roll);
plan(W,P,1444,T,Now,Alloc,Roll)->yonder_field:compost(W,P,1444,T,Now,Alloc,Roll);
plan(W,P,1442,T,Now,Alloc,Roll)->yonder_road:clear(W,P,1442,T,Now,Alloc,Roll);
plan(W,P,A,T,Now,Alloc,Roll) when A=:=1430;A=:=1431->yonder_dye:plan(W,P,A,T,Now,Alloc,Roll);
plan(W,P,A,T,Now,Alloc,Roll) when A=:=1415;A=:=1416->yonder_preservation:plan(W,P,A,T,Now,Alloc,Roll);
plan(W,P,A,T,Now,Alloc,Roll) when A=:=1320;A>=1330,A=<1347 -> yonder_goldsmithing:plan(W,P,A,T,Now,Alloc,Roll);
plan(W,P,A,T,Now,_Alloc,_Roll) when A=:=1949;A=:=1950->yonder_vase:plan(W,P,A,T,Now);
plan(W,P,A,T,Now,_Alloc,Roll) when A=:=1951;A=:=1952->
 Module=case A of 1951->yonder_sundial;1952->yonder_bell end,
 case Module:start(W,P,T) of
  {ok,Sig}->case Roll of validate->{ok,yonder_economy:plan(P,P,[])};_->Module:plan(W,P,T,Sig,Now) end;
  Error->Error end;
plan(W,P,A,{surface_item,_,_,_}=T,Now,Alloc,Roll)->yonder_surface:plan(W,P,A,T,Now,Alloc,Roll);
plan(W,P,1940,T,Now,Alloc,Roll)->yonder_surface:plan(W,P,1940,T,Now,Alloc,Roll);
plan(W,P,A,T,Now,_Alloc,_Roll) when A=:=1942;A=:=1943->yonder_furniture:plan(W,P,A,T,Now);
plan(W,P,1944,T,Now,_Alloc,_Roll)->yonder_lighting:plan(W,P,1944,T,Now);
plan(W,P,1947,T,Now,Alloc,_Roll)->yonder_serving:plan(W,P,T,Now,Alloc);
plan(W,P,1948,T,Now,Alloc,_Roll)->yonder_serving:draw(W,P,T,Now,Alloc);
plan(W,P,1920,T,Now,_Alloc,Roll)->yonder_dice:plan(W,P,T,Now,Roll);
plan(W,P,A,T,Now,Alloc,Roll) when A>=1250,A=<1252 -> yonder_lock:plan(W,P,A,T,Now,Alloc,Roll);
plan(W,P,A,T,Now,Alloc,Roll) when A>=1100,A=<1104 -> yonder_apparel:plan(W,P,A,T,Now,Alloc,Roll);
plan(W,P,A,T,Now,Alloc,Roll) when A>=900,A=<949 -> yonder_garden_actions:plan(W,P,A,T,Now,Alloc,Roll);
plan(W,P,A,T,Now,Alloc,Roll) ->
 try
  ensure(lists:keymember(A,1,actions(W,P,T)),<<"That action is not available">>),
  ensure(alive(selected(P),Now),<<"The selected tool or material has decayed">>),
  case T of {item,_}->ensure(alive(target(W,P,T),Now),<<"The target has decayed">>);
            {inv,_}->ensure(alive(target(W,P,T),Now),<<"The target has decayed">>);_->ok end,
  Base=(yonder_economy:plan(P,P,[]))#{expansion=>true,read_ground=>[],now=>Now},
  RawPlan=case yonder_catalogue:recipe(A) of none->world_action(W,P,A,T,Now,Alloc,Roll,Base);R->craft(W,P,R,T,Now,Alloc,Roll,Base) end,
  Expected=[{Id,case Old of #{vessel:=_}->maps:get(Id,maps:get(stored_items,W,#{}),Old);_->Old end}||{Id,Old}<-maps:get(expected_ground,RawPlan)],
  Plan=RawPlan#{expected_ground=>Expected},
  Planned=maps:get(player,Plan),
  After0=case {Roll,yonder_catalogue:recipe(A)} of
   {R0,#{product:=Product}} when R0=/=validate,Product=:=plank;R0=/=validate,Product=:=brick -> tick(Planned,construction);
   _->Planned end,
  Crafted=yonder_catalogue:recipe(A)=/=none orelse
   lists:member(A,[414,425,426]) orelse (A>=1460 andalso A=<1465) orelse (A>=1420 andalso A=<1422) orelse (A>=600 andalso A<615) orelse (A>=620 andalso A<628),
  After=case Roll=/=validate andalso Crafted of true->yonder_mind:gain(After0);false->After0 end,
  {ok,Plan#{player=>After,messages=>[{inventory,After},{skills,After},{log,maps:get(text,Plan,<<"Work complete.">>)}]}}
 catch throw:{expansion,E}->{error,E} end.
fail(E) -> throw({expansion,E}).
ensure(true,_) -> ok;ensure(false,E) -> fail(E).
roll(_,validate) -> true;roll(_,success) -> true;roll(_,fail) -> false;roll(C,roll) -> rand:uniform()*100=<C.
tick(P,S) -> Skills=maps:get(skills,P),P#{skills=>Skills#{S=>yonder_craft:tick_skill(S,maps:get(S,Skills,1.0))}}.
quality(P,S,M) -> yonder_craft:roll_quality(maps:get(S,maps:get(skills,P),1.0),M).
q(P,S,M,validate) -> min(maps:get(S,maps:get(skills,P),1.0),M);q(P,S,M,_) -> quality(P,S,M).
read(Plan,I) -> Plan#{read_ground=>lists:keystore(maps:get(id,I),1,maps:get(read_ground,Plan),{maps:get(id,I),I})}.
ground(Plan,Old,New0) ->
 New=yonder_primitive:prepare(New0,maps:get(now,Plan,erlang:system_time(millisecond))),
 Id=case New of gone->maps:get(id,Old);_->maps:get(id,New) end,
 Events=case New of gone->[{remove,Old}];_->[{spawn,New}] end,
 Plan#{expected_ground=>lists:keystore(Id,1,maps:get(expected_ground,Plan),{Id,Old}),
 ground=>lists:keystore(Id,2,maps:get(ground,Plan),case New of gone->{delete,Id};_->{put,New} end),
 events=>maps:get(events,Plan)++Events}.
consume(P,Id,Kg) ->
 {ok,I}=yonder_player:item_by_id(P,Id),
 ensure(alive(I,erlang:system_time(millisecond)),<<"The material has decayed">>), W=yonder_item:weight(I),
 ensure(W+0.000001>=Kg,yonder_craft:material_error(I,Kg,W)),
 Left=round((W-Kg)*1000000)/1000000,
 case Left<yonder_item:min_weight(I) of true->{ok,_,P1}=yonder_player:take_id(P,Id),P1;false->{ok,P1}=yonder_player:replace_id(P,Id,I#{weight=>Left}),P1 end.
consume_type(P,stick,Kg) ->
 lists:foldl(fun({Type,Mass},Acc)->consume_exact_type(Acc,Type,Mass) end,P,stick_parts(P,Kg));
consume_type(P,T,Kg) when T=:=small_nail;T=:=large_nail;T=:=metal_hook ->
 Is=[I||I<-maps:get(inventory,P),maps:get(type,I)=:=T],
 Density=fun(I)->maps:get(density,yonder_metal:properties(yonder_item:material(I))) end,
 ensure(lists:sum([yonder_item:weight(I)/Density(I)||I<-Is])+0.000001>=Kg,yonder_craft:material_error(T,Kg,lists:sum([yonder_item:weight(I)/Density(I)||I<-Is]))),
 element(1,lists:foldl(fun(I,{Acc,Need})->N=min(Need,yonder_item:weight(I)/Density(I)),{consume_if(Acc,I,N*Density(I)),Need-N} end,{P,Kg},Is));
consume_type(P,T,Kg) -> consume_exact_type(P,T,Kg).
consume_exact_type(P,T,Kg) ->
 Is=[I || I<-maps:get(inventory,P),maps:get(type,I)=:=T,not yonder_item:is_container(I)],
 ensure(lists:sum([yonder_item:weight(I) || I<-Is])+0.000001>=Kg, yonder_craft:material_error(T,Kg,lists:sum([yonder_item:weight(I)||I<-Is]))),
 element(1,lists:foldl(fun(I,{P0,Need})->N=min(Need,yonder_item:weight(I)),{case N>0 of true->consume(P0,maps:get(id,I),N);false->P0 end,Need-N} end,{P,Kg},Is)).
wear(P,#{id:=none}) -> P;
wear(P,I) ->
 case yonder_player:item_by_id(P,maps:get(id,I)) of
  none->P;
  {ok,Current}->case worn(Current) of gone->{ok,_,Next}=yonder_player:take_id(P,maps:get(id,I)),Next;
    New->{ok,Next}=yonder_player:replace_id(P,maps:get(id,I),New),Next end
 end.
worn(I) ->
 %% Preserve a saved pre-rebalance material fraction once, then use the shared
 %% exact damage residue used by all ordinary tools, equipment and stations.
 Wear=yonder_item:wear_amount(I,1.0)+maps:get(wear_remainder,I,0.0),
 case yonder_item:apply_damage(maps:remove(wear_remainder,I),Wear) of
  {ok,N}->N;{scrap,N}->N;gone->gone
 end.
craft(W,P,#{staged:=_}=R,T,Now,Alloc,Roll,Base) ->
 yonder_craft_project:start(W,P,R,T,Now,Alloc,Roll,Base);
craft(W,P,R,T,Now,Alloc,Roll,Base) ->
 Active=selected(P), Clicked=target(W,P,T),
 {I,O}=recipe_inputs(R,Active,Clicked),
 ensure((maps:get(type,I)=:=hand orelse alive(I,Now)) andalso alive(O,Now),<<"The tool or material has decayed">>),
 ensure(fits(R,I,O),<<"Wrong tool or material">>),
 ensure(not lists:member(maps:get(action,R),[1242,1243]) orelse maps:get(lock_id,case maps:get(action,R) of 1242->I;_->O end,none)=/=none,<<"That key or mold has no lock match">>),
 Tools=[case [Tool||Tool<-maps:get(inventory,P),maps:get(type,Tool)=:=Type,alive(Tool,Now)] of
     [Found|_]->Found;_->fail(iolist_to_binary([<<"Carry an intact ">>,yonder:item_name(Type)])) end||Type<-maps:get(tools,R,[])],
 Forge=maps:get(forge,R,false), Station=maps:get(station,R,false), Combined=maps:get(combined,R,false),
 ensure(not (maps:get(type,I)=:=maps:get(type,O) andalso lists:member(yonder_item:material(I),yonder_metal:metals())) orelse yonder_item:material(I)=:=yonder_item:material(O),<<"Use parts made from the same metal">>),
 Inherit=maps:get(inherit_material,R,false),
 Metal=case Inherit of true->yonder_item:material(O);false->case Forge orelse Combined of true->yonder_item:material(I);false->case maps:is_key(tool_kg,R) of true->yonder_item:material(I);false->yonder_item:default_material(maps:get(product,R)) end end end,
 Density=case Forge orelse Inherit of true->maps:get(density,yonder_metal:properties(Metal));false->1.0 end,
 Need=maps:get(consume_kg,R)*Density,
 Hot=maps:get(hot,R,false),
 ensure(not maps:get(spring_metal,R,false) orelse lists:member(Metal,[iron,steel]),<<"Springs require iron or steel">>),
 ensure(not Hot orelse yonder_metal:working(I,Now),<<"The metal is too cold to work">>),
 ensure(not Combined orelse (yonder_metal:working(O,Now) andalso yonder_item:material(O)=:=Metal),<<"Both pieces must be hot and the same metal">>),
 {Ikg,Okg}=case {Forge orelse Station,Combined} of {true,_}->{Need,0.0};{_,true}->{Need-min(yonder_item:weight(O),max(Need-yonder_item:weight(I),Need/2)),min(yonder_item:weight(O),max(Need-yonder_item:weight(I),Need/2))};_->{component_kg(I,maps:get(tool_kg,R,0.0)),component_kg(O,Need)} end,
 ensure(yonder_item:weight(I)+0.000001>=Ikg,yonder_craft:material_error(I,Ikg,yonder_item:weight(I))),
 ensure(yonder_item:weight(O)+0.000001>=Okg,yonder_craft:material_error(O,Okg,yonder_item:weight(O))),
 %% Ingredients must be held; stationary anvils are read-locked below.
 ensure((case maps:get(id,Clicked)=:=maps:get(id,O) of true->Okg;false->Ikg end)==0 orelse element(1,T)=:=inv,<<"Take the material into your inventory first">>),
 Extras=recipe_extras(R,consume_if(consume_if(P,I,Ikg),O,Okg)),
 MaterialQl=case maps:get(weighted_quality,R,false) of true->weighted_recipe_ql(P,I,Ikg,O,Okg,Extras);false->recipe_ql(R,I,O) end,
 Consumed=lists:foldl(fun({Ty,Kg},P0)->consume_type(P0,Ty,Kg) end,consume_if(consume_if(P,I,Ikg),O,Okg),Extras),
 Success=roll(chance(P,maps:get(action,R),Clicked),Roll),
 P2=case Success of true->Consumed;false->damage_attempted_materials(P,Consumed) end,
 S=maps:get(skill,R),Used=lists:foldl(fun(Tool,Acc)->wear(Acc,Tool) end,P2,Tools),
 P3=tick(case Ikg==0 andalso maps:get(action,R)=/=1242 of true->wear(Used,I);false->Used end,S),
 Plan=case {Forge,T} of {true,{item,_}}->ground(Base,O,worn(O));{_,{item,_}}->read(Base,O);_->Base end,
 P4=case {Forge,T} of {true,{inv,_}}->wear(P3,O);_->P3 end,
 case Success of
 false->Plan#{player=>P4,text=><<"The attempt failed; the materials were damaged.">>};
 true-> Product=maps:get(product,R),Mass=Ikg+Okg+lists:sum([Kg || {_,Kg}<-Extras]),
   Quality=min(maps:get(quality_cap,R,100.0),yonder_primitive:quality(Product,q(P,S,MaterialQl,Roll))),
   New=yonder_dye:inherit(yonder_item_identity:crafted(yonder_item:new(Alloc(),Product,Quality,maps:get(output_kg,R,Mass),Metal),P,Now),O),
   Fresh=case maps:get(preserve_freshness,R,false) of true->yonder_trail_crafts:preserve_freshness(New,P,I,Ikg,O,Okg,Extras,Now);false->New end,
   Out=yonder_hearths:crafted(case Forge orelse Combined of true->yonder_metal:stamp(Fresh,yonder_metal:temperature(I,Now),Now);false->Fresh end,Now),
   Outputs=case Product of
     lock->Ref=maps:get(id,Out),[Out#{weight=>0.50*Density,lock_id=>Ref},(yonder_metal:stamp(yonder_item:new(Alloc(),key,maps:get(quality,Out),0.05*Density,Metal),yonder_metal:temperature(I,Now),Now))#{lock_id=>Ref}];
     key_mold->[Out#{lock_id=>maps:get(lock_id,I)}];
     key->[Out#{lock_id=>maps:get(lock_id,O)}];
     _->case lists:member(Product,yonder_trap:types()) of true->[Out#{trap_unit_kg=>yonder_item:weight(Out)}];false->[Out] end end,
   case Product of
     campfire->place_crafted_fire(W,P4,Out,Plan);
     _->Plan#{player=>lists:foldl(fun(X,Acc)->yonder_player:add_item(Acc,X) end,P4,Outputs)} end end.

place_crafted_fire(W,P,Fire,Plan)->
 case maps:get(ship_id,P,0) of
  Sid when Sid>0->case yonder_vessel_deck:place(W,P,Fire) of
    {ok,I,Next}->ground(Plan#{player=>P},I,Next);
    {error,E}->fail(E) end;
  _->M=yonder_map:tile_metres(),Yaw=maps:get(yaw,P,0.0),X=maps:get(x,P),Y=maps:get(y,P),
    {NX,NY}=yonder_map:clamp_pos(X+math:sin(Yaw)*1.2/M,Y+math:cos(Yaw)*1.2/M,maps:get(width,W),maps:get(height,W)),
    Walls=maps:merge(maps:get(walls,W,#{}),maps:get(expansion_walls,W,#{})),
    {PX,PY}=yonder_collision:move(Walls,{X,Y},{NX,NY}),
    Placed=yonder_mining:locate(Fire#{tile_x=>floor(PX),tile_y=>floor(PY),ox=>PX-floor(PX),oy=>PY-floor(PY)},P),
    ground(Plan#{player=>P},absent,Placed)
 end.
weighted_recipe_ql(P,I,Ikg,O,Okg,Extras)->
    Base=Ikg*yonder_craft:effective_ql(I)+Okg*yonder_craft:effective_ql(O),
    Remaining=consume_if(consume_if(P,I,Ikg),O,Okg),
    {Weighted,Mass,_}=lists:foldl(fun({Ty,Kg},{Sum,Total,Current})->
        {Value,Left}=lists:foldl(fun(Item,{Q,Need})->
            Take=case maps:get(type,Item)=:=Ty of true->min(Need,yonder_item:weight(Item));false->0.0 end,
            {Q+Take*yonder_craft:effective_ql(Item),Need-Take}
        end,{0.0,Kg},maps:get(inventory,Current)),
        ensure(Left<0.000001,yonder_craft:material_error(Ty,Kg,Kg-Left)),
        {Sum+Value,Total+Kg,consume_type(Current,Ty,Kg)}
    end,{Base,Ikg+Okg,Remaining},Extras),
    Weighted/max(0.000001,Mass).
consume_if(P,_,Kg) when Kg=<0 -> P;consume_if(P,I,Kg) -> consume(P,maps:get(id,I),Kg).

world_action(W,P,A,T,Now,Alloc,Roll,Base) when A>=620,A<628 ->
    world_action(W,P,612,T,Now,Alloc,Roll,Base#{gate_material=>lists:nth(A-619,yonder_metal:metals())});
world_action(W,P,A,T,Now,Alloc,Roll,Base) when A>=600,A<615;A>=1420,A=<1422;A>=1460,A=<1465 ->
 I=selected(P),ensure(builder(I),<<"Use a mallet or metal hammer">>),
 Type=build_type(A),
 case lists:member(Type,[wooden_roof,stone_roof,reed_thatch_roof,heather_thatch_roof,slate_roof,brush_roof]) of
 true-> {X,Y}=tile(T),B=require_building(W,{X,Y}),ensure(maps:get(finished,B,false),<<"Finish the plan first">>),
   ensure(lists:all(fun(S)->complete(S) end,maps:values(maps:get(sections,B,#{}))),<<"Complete the perimeter first">>),
   Sections=maps:get(roofs,B,#{}),ensure(not maps:is_key({X,Y},Sections),<<"A roof already occupies this tile">>),
   {P1,S}=contribute(P,Type,#{},Roll),case maps:get(progress,S)>0 of true->ground(Base#{player=>P1},B,B#{roofs=>Sections#{{X,Y}=>S}});false->Base#{player=>P1,text=><<"Construction failed; no roof was created.">>} end;
 false-> E=edge(T),ensure(yonder_map:edge_valid(E,maps:get(width,W),maps:get(height,W)),<<"Invalid edge">>),
   ensure(edge_construction_available(W,Type,E),<<"House pieces require a finished house plan; boundaries require a standalone edge">>),
   ensure(not maps:is_key(E,maps:get(walls,W)),<<"An existing wall occupies this edge">>),
   case edge_building(W,E) of
    none->ensure(edge_object(W,E)=:=none,<<"This edge is occupied">>),
      {P1,S}=contribute(P,Type,#{material=>maps:get(gate_material,Base,yonder_item:default_material(Type))},Roll),O=at(new(Alloc,Type,Now),edge_tile(W,E)),
      case maps:get(progress,S)>0 of true->ground(Base#{player=>P1},absent,O#{fixed=>true,material=>maps:get(material,S,yonder_item:default_material(Type)),edge=>E,construction=>S,slot=>{edge,E}});false->Base#{player=>P1,text=><<"Construction failed; no structure was created.">>} end;
    B->Sections=maps:get(sections,B), Old=maps:get(E,Sections),
      Frame=maps:get(type,Old)=:=boundary_frame,
      ensure(Frame orelse maps:get(progress,Old,0)=:=0,<<"Use Continue on the existing section">>),
      %% Old clients could contribute to an untyped frame. Let those frames
      %% choose a real type without counting the invalid contributions.
      Start=case Frame of true->Old#{progress=>0,quality=>1.0};false->Old end,
      {P1,S}=contribute(P,Type,Start#{material=>maps:get(gate_material,Base,yonder_item:default_material(Type))},Roll),ground(Base#{player=>P1},B,B#{sections=>Sections#{E=>S}})
   end end;
world_action(W,P,414,T,_Now,_Alloc,Roll,Base) ->
 ensure(builder(selected(P)),<<"Use a mallet or metal hammer">>),
 {O,Key,S}=section(W,P,T),
 ensure(continuable(S),<<"Choose an unfinished section with a construction type">>),
 ensure(construction_location(maps:get(type,S),O,Key),<<"This structure cannot be built in this location">>),
 {P1,N}=contribute(P,maps:get(type,S),S,Roll),change_section(Base#{player=>P1},O,Key,N);
world_action(W,P,415,T,_Now,_Alloc,_Roll,Base) ->
 {O,Key,S}=section(W,P,T),ensure(complete(S) andalso lists:member(maps:get(type,S),[wooden_door,wooden_gate,metal_gate,wooden_doorway,stone_doorway,wattle_gate,wattle_doorway]),<<"This is not a completed door or gate">>),
 ensure(yonder_lock:allowed(P,S),<<"You need a matching key">>),
 N=S#{open=>not maps:get(open,S,false)},change_section(Base,O,Key,N);
world_action(W,P,400,{K,A,X,Y}=T,Now,Alloc,_Roll,Base) when K=:=edge;K=:=wall ->
    E={A,X,Y},
    case maps:find(E,maps:get(walls,W,#{})) of
        {ok,{Type,Q}} ->
            O=(at(new(Alloc,wooden_fence,Now),edge_tile(W,E)))#{fixed=>true,edge=>E,slot=>{edge,E},
                construction=>#{type=>wooden_fence,progress=>10,required=>10,quality=>Q,damage=>damage_amount(P,#{quality=>Q,material=>pine})}},
            (ground(Base#{player=>wear(P,selected(P))},absent,O))#{legacy_remove=>[{E,{Type,Q}}]};
        error->damage_action(W,P,T,Base)
    end;
world_action(W,P,400,T,_Now,_Alloc,_Roll,Base) -> damage_action(W,P,T,Base);
world_action(W,P,A,T,Now,Alloc,_Roll,Base) when A>=410,A=<413 ->
 ensure(builder(selected(P)),<<"Use a mallet or metal hammer">>),XY=tile_target(W,P,T),
 ensure(dry(W,XY),<<"Choose a dry tile">>),
 case A of
 410->ensure(building(W,XY)=:=none,<<"This tile already belongs to a building">>),
   check_plan_size(P,[XY]),
   check_plan_ground(W,[XY]),
   O=at(new(Alloc,building_plan,Now),XY),ground(Base,absent,O#{fixed=>true,finished=>false,tiles=>[XY],sections=>#{},roofs=>#{},slot=>{building,XY}});
 411-> B=case building(W,XY) of none->adjacent_plan(W,XY);Found->Found end,
   ensure(not maps:get(finished,B,false),<<"The plan is finished">>),Tiles=lists:usort([XY|maps:get(tiles,B)]),
   ensure(length(Tiles)=<256,<<"A building may contain at most 256 tiles">>),
   ensure(connected(Tiles) andalso no_holes(Tiles),<<"The floorplan must be connected and have no enclosed holes">>),
   check_plan_size(P,Tiles),
   check_plan_ground(W,Tiles),
   ground(Base,B,B#{tiles=>Tiles});
 412->B=require_building(W,XY),ensure(not maps:get(finished,B,false),<<"The plan is finished">>),Tiles=lists:delete(XY,maps:get(tiles,B)),
   ensure(Tiles=:=[] orelse (connected(Tiles) andalso no_holes(Tiles)),<<"Removing this tile disconnects the plan">>),
   ground(Base,B,case Tiles of []->gone;_->B#{tiles=>Tiles} end);
 413->B=require_building(W,XY),ensure(not maps:get(finished,B,false),<<"Already finished">>),
   check_plan_size(P,maps:get(tiles,B)),
   check_plan_ground(W,maps:get(tiles,B)),
   Edges=boundary(maps:get(tiles,B)),
   ensure(lists:all(fun(E)->not maps:is_key(E,maps:get(walls,W)) andalso edge_object(W,E)=:=none end,Edges),<<"A perimeter edge is occupied">>),
   Sections=maps:from_list([{E,#{type=>boundary_frame,progress=>0,required=>10,quality=>1.0,damage=>0}} || E<-Edges]),
   ground(Base,B,B#{finished=>true,sections=>Sections}) end;
world_action(W,P,A,T,Now,Alloc,Roll,Base) when A=:=420;A=:=423;A=:=424;A=:=425;A=:=426;A=:=1440;A=:=1441 ->
 XY=case A of 420->tile_target(W,P,T);_->tile(T) end,ensure(dry(W,XY),<<"Choose dry ground">>),I=selected(P),
 Old=surface(W,XY),OldType=case Old of absent->yonder_habitat:surface(W,element(1,XY),element(2,XY));_->maps:get(type,Old) end,
 Type=case A of 420->ensure(rake(I),<<"Use a rake">>),ensure(tillable(W,XY),<<"Till diggable natural soil or a field">>),tilled_field;
 423->ensure(shovel(I),<<"Use a shovel">>),ensure(OldType=:=tilled_field orelse
     (Old=:=absent andalso yonder_map:diggable(OldType)),<<"Pack natural soil or an empty field">>),packed_dirt;
 _->ensure(builder(I) andalso OldType=:=packed_dirt,<<"Use a mallet or hammer on packed dirt">>),case A of 424->packed_dirt;425->cobblestone_paving;426->slab_paving;1440->gravel_path;1441->slate_paving end end,
 Materials=case A of 425->[{cobblestones,20.0}];426->[{paving_slab,20.0}];1440->[{aggregate,20.0}];1441->[{slate_slab,20.0}];_->[] end,
 Terrain=case A of 424->flatten_edits(W,XY);_->[] end,
 SurfaceBase=case A of 424->read(Base,Old);_->Base end,
 {P1,Success}=attempt(P,A,Materials,Roll),
 case Success of false->Base#{player=>P1,text=><<"The attempt failed.">>};true->O=case Old of absent->at(new(Alloc,Type,Now),XY);_->Old#{type=>Type} end,
 Prepared=case A of 420->clear_crop(O);_->O end,
 G=ground(SurfaceBase#{player=>P1,terrain=>Terrain},Old,Prepared#{fixed=>true,slot=>{surface,XY}}),
 case A of 420->yonder_field:apply(G,W,till,Now);_->yonder_road:apply(G,W,Type,Now) end end;
world_action(W,P,A,T,Now,_Alloc,Roll,Base) when A>=500,A<508 ->
 C=lists:nth(A-499,crops()),Seed=selected(P),ensure(maps:get(type,Seed)=:=seed(C),<<"Activate the appropriate seeds or tubers">>),
 {Old,XY,Pot}=case T of {item,_}->O=target(W,P,T),ensure(maps:get(type,O)=:=flower_pot andalso maps:get(soil,O,false) andalso C=:=flower,<<"A flower pot needs soil">>),{O,xy(O),true};_->Pos=tile(T),Surface=surface(W,Pos),ensure(Surface=/=absent andalso maps:get(type,Surface)=:=tilled_field,<<"Till the field first">>),{Surface,Pos,false} end,
 ensure(not maps:is_key(crop,Old),<<"Already planted">>),
 {P1,Success}=attempt(P,A,[{seed(C),min(0.01,yonder_item:weight(Seed))}],Roll),
 case Success of false->Base#{player=>P1,text=><<"Planting failed.">>};true->Type=case Pot of true->flower_pot;false->crop_type(C) end,
  O1=Old#{type=>Type,crop=>C,planted_at=>Now,crop_damage=>0.0,crop_at=>Now,seed_quality=>maps:get(quality,Seed),quality=>maps:get(quality,Seed)},
  O2=case Pot of true->maps:remove(slot,O1);false->O1#{slot=>{surface,XY}} end,
  yonder_field:apply(ground(Base#{player=>P1},Old,O2),W,plant,Now) end;
world_action(W,P,A,T,Now,Alloc,Roll,Base) when A=:=421;A=:=422 ->
 Old=target(W,P,T),O=evolve(Old,Now),ensure(maps:is_key(crop,O),<<"No crop here">>),D=maps:get(crop_damage,O),ensure(D<100,<<"The crop has died">>),
 case A of
 421->ensure(rake(selected(P)),<<"Use a rake">>),{P1,S}=attempt(P,A,[],Roll),
 G=ground(Base#{player=>P1},Old,case S of true->O#{crop_damage=>max(0.0,D-25.0)};false->O end),
 case S of true->yonder_field:apply(G,W,tend,Now);false->G end;
 422->ensure(Now-maps:get(planted_at,O)>=growth(maps:get(crop,O)),<<"Not yet mature">>),
 {P1,S}=attempt(P,A,[],Roll),case S of false->ground(Base#{player=>P1,text=><<"Harvest failed; the crop remains.">>},Old,O);true->
 Skill=maps:get(farming,maps:get(skills,P),1.0),Count=max(1,min(10,round((1+9*Skill/100)*(1-D/100)))),
 C=maps:get(crop,O),Q=q(P,farming,maps:get(seed_quality,O)*(1-D/100),Roll),
 Yield=yonder_field:yield(W,C),
 Produce=yonder_item:new(Alloc(),C,Q,Count*Yield*yonder_item:default_weight(C)),Seeds=yonder_item:new(Alloc(),seed(C),Q,max(0.01,Count*Yield*0.01)),
 P2=yonder_player:add_item(yonder_player:add_item(P1,Produce),Seeds),
 Empty=clear_crop(O#{type=>case maps:get(type,O) of flower_pot->flower_pot;_->tilled_field end}),
 yonder_field:apply(ground(Base#{player=>P2},Old,Empty),W,harvest,Now) end end;
world_action(W,P,433,T,_Now,_Alloc,_Roll,Base) ->
 O=target(W,P,T),ensure(maps:get(type,O)=:=flower_pot,<<"Use a flower pot">>),ensure(not maps:get(soil,O,false),<<"Already filled">>),P1=consume_type(P,dirt,1.0),ground(Base#{player=>P1},O,O#{soil=>true});
world_action(W,P,402,T,Now,_Alloc,_Roll,Base) ->
 Old=target(W,P,T),O=evolve(Old,Now),Type=maps:get(type,O),I=selected(P),
 Light=yonder_hearths:light(Type),ensure(heat_source(Type) orelse Light,<<"Not a fuelled item">>),
 {Kg,Rate}=case Light of
  true->ensure(maps:get(type,I)=:=wax,<<"Use wax">>),
    Room=max(0,yonder_hearths:fuel_capacity(Type)-maps:get(fuel_ms,O,0)),
    ensure(Room>=36000,<<"The light has enough wax">>),
    {min(yonder_item:weight(I),Room/36000000),36000000};
  false->ensure(lists:member(maps:get(type,I),[log,stick,peat,charcoal]),<<"Use wood, peat, or charcoal">>),
    {min(1.0,yonder_item:weight(I)),600000} end,
 P1=consume(P,maps:get(id,I),Kg),Fueled=O#{fuel_ms=>maps:get(fuel_ms,O,0)+round(Kg*Rate),heat_tick=>Now},
 case T of {inv,Id}->{ok,P2}=yonder_player:replace_id(P1,Id,Fueled),Base#{player=>P2};_->ground(Base#{player=>P1},Old,Fueled) end;
world_action(W,P,403,T,Now,_Alloc,_Roll,Base) ->
 Old=target(W,P,T),O=evolve(Old,Now),ensure(maps:get(type,selected(P))=:=fire_drill,<<"Use a fire drill">>),
 Candle=maps:get(type,O)=:=candle,Fuel=maps:get(fuel_ms,O,case Candle of true->3600000;false->0 end),
 ensure(Fuel>0,case Candle of true-><<"That candle has burned out">>;false-><<"Add fuel first">> end),
 ensure(not maps:get(lit,O,false),<<"Already lit">>),
 Lit=O#{lit=>true,heat_tick=>Now,temperature=>maps:get(temperature,O,20.0),fuel_ms=>Fuel},
 case T of {inv,Id}->{ok,P1}=yonder_player:replace_id(P,Id,Lit),Base#{player=>P1};_->ground(Base,Old,Lit) end;
world_action(W,P,A,T,_Now,Alloc,Roll,Base) when A=:=431;A=:=432 ->
 O=target(W,P,T),I=selected(P),Ty=maps:get(type,O),
 case A of
 431->ensure(false,<<"Use the animal attack action">>),Base;
 432->ensure(carcass(Ty) andalso butchering_knife(I),<<"Use a crude stone knife or crafting knife on an animal carcass">>),
 {P1,S}=attempt(P,A,[],Roll),case S of false->Base#{player=>P1,text=><<"Butchering failed; the carcass remains.">>};true->
 N=case Ty of rabbit_carcass->1;_->5 end,Q=q(P,butchering,maps:get(quality,O),Roll),
 Removed=case T of
  {inv,Id}->{ok,_,WithoutCarcass}=yonder_player:take_id(P1,Id),Base#{player=>WithoutCarcass};
  {item,_}->ground(Base#{player=>P1},O,gone)
 end,
 P2=yonder_player:add_item(yonder_player:add_item(maps:get(player,Removed),yonder_item:new(Alloc(),case Ty of reindeer_carcass->fur;_->animal_pelt end,Q,float(N))),yonder_item:new(Alloc(),raw_meat,Q,N*0.3)),Removed#{player=>P2} end end;
world_action(_,_,_,_,_,_,_,_) -> fail(<<"Unknown action">>).

%% Flatten is geometry, not a material. Preserve soil/material and bedrock;
%% choose the nearest decimetre to the four-corner average.
flatten_edits(W,{X,Y}) ->
 Corners=maps:get(corners,W),
 Points=[{{CX,CY},yonder_terrain:get({CX,CY},Corners)} || {CX,CY}<-[{X,Y},{X+1,Y},{X,Y+1},{X+1,Y+1}]],
 Height=round(lists:sum([yonder_map:corner_height(C)||{_,C}<-Points])/4),
 ensure(lists:all(fun({_,C})->Height>=yonder_map:corner_rock(C) end,Points),<<"Cannot flatten below bedrock">>),
 ensure(lists:any(fun({_,C})->yonder_map:corner_height(C)=/=Height end,Points),<<"This tile is already flat">>),
 [{XY,C,{Height,yonder_map:corner_material(C),yonder_map:corner_rock(C)}} || {XY,C}<-Points].

consume_metal(P,M,Kg,Hot) ->
 Is=[I || I<-maps:get(inventory,P),maps:get(type,I)=:=metal,yonder_item:material(I)=:=M,not Hot orelse yonder_metal:working(I,erlang:system_time(millisecond))],
 ensure(lists:sum([yonder_item:weight(I)||I<-Is])>=Kg,yonder_craft:material_error(#{type=>metal,material=>M},Kg,lists:sum([yonder_item:weight(I)||I<-Is]))),
 element(1,lists:foldl(fun(I,{Acc,N})->Take=min(N,yonder_item:weight(I)),{consume_if(Acc,I,Take),N-Take} end,{P,Kg},Is)).
at(I,{X,Y}) -> I#{tile_x=>X,tile_y=>Y,ox=>0.5,oy=>0.5}.
xy(I) -> {maps:get(tile_x,I),maps:get(tile_y,I)}.
new(Alloc,T,Now) -> (yonder_item:new(Alloc(),T,1.0))#{last_decay_ms=>Now}.
tile({tile,X,Y}) -> {X,Y};tile(_) -> fail(<<"Select a tile">>).
tile_target(W,P,{item,_}=T) -> xy(target(W,P,T));tile_target(_,_,T) -> tile(T).
edge({K,A,X,Y}) when K=:=edge;K=:=wall -> {A,X,Y};edge(_) -> fail(<<"Select a tile edge">>).
edge_tile(W,{_,X,Y}) -> {min(X,maps:get(width,W)-1),min(Y,maps:get(height,W)-1)}.
dry(W,{X,Y}) -> yonder_map:tile_in_map(X,Y,maps:get(width,W),maps:get(height,W)) andalso
 yonder_map:height_at(maps:get(corners,W),X+0.5,Y+0.5,maps:get(width,W),maps:get(height,W))>=0.
objects(W) -> maps:values(maps:get(items,W,#{})).
building(W,XY) -> first([I || #{type:=building_plan,tiles:=Ts}=I<-objects(W),lists:member(XY,Ts)]).
require_building(W,XY) -> case building(W,XY) of none->fail(<<"No building plan here">>);B->B end.
first([I|_]) -> I;first([]) -> none.
adjacent_plan(W,XY) ->
 Bs=lists:usort([B || N<-neighbors(XY),B<-[building(W,N)],B=/=none,not maps:get(finished,B,false)]),
 case Bs of [B]->B;[]->fail(<<"Add a tile adjacent to an existing plan">>);_->fail(<<"This tile touches multiple plans">>) end.
edge_building(W,E) -> first([B || #{type:=building_plan,sections:=S}=B<-objects(W),maps:is_key(E,S)]).
edge_object(W,E) -> first([I || #{edge:=Edge}=I<-objects(W),Edge=:=E]).
surface(W,XY) -> case first([I || #{slot:={surface,Pos}}=I<-objects(W),Pos=:=XY]) of none->absent;I->I end.
neighbors({X,Y}) -> [{X-1,Y},{X+1,Y},{X,Y-1},{X,Y+1}].
connected([]) -> false;connected([H|_]=Ts) -> length(flood([H],maps:from_list([{T,true}||T<-Ts]),#{}))=:=length(Ts).
flood([],_,Seen) -> maps:keys(Seen);
flood([H|Rest],Allowed,Seen) -> case maps:is_key(H,Seen) orelse not maps:is_key(H,Allowed) of true->flood(Rest,Allowed,Seen);false->flood(neighbors(H)++Rest,Allowed,Seen#{H=>true}) end.
no_holes(Ts) ->
 Xs=[X||{X,_}<-Ts],Ys=[Y||{_,Y}<-Ts],X0=lists:min(Xs)-1,Y0=lists:min(Ys)-1,
 %% Reject pathological spans before materializing a flood grid.
 case (lists:max(Xs)-X0+2)*(lists:max(Ys)-Y0+2)=<66564 of false->false;true->
 Outside=[{X,Y}||X<-lists:seq(X0,lists:max(Xs)+1),Y<-lists:seq(Y0,lists:max(Ys)+1),not lists:member({X,Y},Ts)],
 length(flood([{X0,Y0}],maps:from_list([{T,true}||T<-Outside]),#{}))=:=length(Outside) end.
boundary(Ts) ->
 Counts=lists:foldl(fun({X,Y},Acc)->lists:foldl(fun(E,A)->maps:update_with(E,fun(N)->N+1 end,1,A) end,Acc,[{h,X,Y},{h,X,Y+1},{v,X,Y},{v,X+1,Y}]) end,#{},Ts),
 [E||{E,1}<-maps:to_list(Counts)].
check_plan_size(P,Tiles) ->
 Required=length(Tiles)+length(boundary(Tiles)),
 ensure(Required=<construction_skill(P),iolist_to_binary(io_lib:format(
  "This plan needs Construction ~B (~B floor tiles + ~B exterior walls)",
  [Required,length(Tiles),Required-length(Tiles)]))).
check_plan_ground(W,Tiles) ->
 ensure(lists:all(fun({X,Y})->yonder_map:tile_in_map(X,Y,maps:get(width,W),maps:get(height,W)) end,Tiles),
  <<"Choose ground inside the map">>),
 Corners=maps:get(corners,W),
 Heights=lists:usort([yonder_map:corner_height(yonder_terrain:get(XY,Corners)) || {X,Y}<-Tiles,
  XY<-[{X,Y},{X+1,Y},{X,Y+1},{X+1,Y+1}]]),
 ensure(length(Heights)=:=1,<<"Level the ground across the entire house plan first">>).
section(W,P,{item,_}=T) -> O=target(W,P,T),case maps:find(construction,O) of {ok,S}->{O,construction,S};_->fail(<<"Select a construction section">>) end;
section(W,_,{tile,X,Y}) -> B=require_building(W,{X,Y}),case maps:find({X,Y},maps:get(roofs,B,#{})) of {ok,S}->{B,{roofs,{X,Y}},S};_->fail(<<"No roof here">>) end;
section(W,_,T) -> E=edge(T),case edge_object(W,E) of none->case edge_building(W,E) of none->fail(<<"No structure here">>);B->{B,{sections,E},maps:get(E,maps:get(sections,B))} end;O->{O,construction,maps:get(construction,O)} end.
change_section(Plan,O,construction,N) -> ground(Plan,O,O#{construction=>N});
change_section(Plan,O,{Field,E},N) -> M=maps:get(Field,O),ground(Plan,O,O#{Field=>M#{E=>N}}).
complete(S) -> maps:get(progress,S,0)>=maps:get(required,S,1).
%% Keep the perimeter claim and construction actions after a wall is lost,
%% but remember whether it was ever built so ruins do not become new plans.
collapsed_section(S) ->
 #{type=>boundary_frame,progress=>0,required=>10,damage=>0,quality=>1.0,
   ruined=>maps:get(ruined,S,false) orelse (maps:get(type,S)=/=boundary_frame andalso complete(S))}.
contribute(P,T,Old,Roll) ->
 {A,AK,B,BK,Count}=spec(T),Metal=maps:get(material,Old,iron),Density=maps:get(density,yonder_metal:properties(Metal)),
 Materials=[{A,case A of metal->AK*Density;_->AK end},{B,BK}],
 case A of metal->ensure(lists:sum([yonder_item:weight(I)||I<-maps:get(inventory,P),maps:get(type,I)=:=metal,yonder_item:material(I)=:=Metal,yonder_metal:working(I,erlang:system_time(millisecond))])+0.000001>=AK*Density,<<"Heat the gate metal before working it">>);_->ok end,
 Take=fun(F)->lists:foldl(fun({Ty,K},Acc)->case Ty of metal->consume_metal(Acc,Metal,K*F,true);_->consume_type(Acc,Ty,K*F) end end,P,Materials) end,
 Consumed=Take(1.0),Skill=construction,
 Success=roll(construction_chance(P,T),Roll),
 P0=case Success of true->Consumed;false->damage_attempted_materials(P,Consumed) end,
 Worn=wear(P0,selected(P)),P1=case Roll of validate->Worn;_->tick(Worn,Skill) end,
 N=maps:get(progress,Old,0),Q=yonder_primitive:quality(T,q(P,Skill,construction_ql(P,T),Roll)),
 {P1,Old#{type=>T,progress=>N+case Success of true->1;false->0 end,required=>Count,damage=>maps:get(damage,Old,0),quality=>case Success of true->(maps:get(quality,Old,0)*N+Q)/(N+1);false->maps:get(quality,Old,1.0) end}}.
%% Use the validated consumption result to identify exactly which stacks the
%% attempt would use, including partial stacks and material-specific metal.
damage_attempted_materials(P,Consumed) ->
 Remaining=maps:from_list([{maps:get(id,I),yonder_item:weight(I)}||I<-maps:get(inventory,Consumed)]),
 lists:foldl(fun(I,Acc)->
  Id=maps:get(id,I),
  case maps:get(Id,Remaining,0.0)<yonder_item:weight(I) of
   false->Acc;
   true->case yonder_item:apply_damage(I,1) of
    gone->{ok,_,Next}=yonder_player:take_id(Acc,Id),Next;
    {_,Damaged}->{ok,Next}=yonder_player:replace_id(Acc,Id,Damaged),Next
   end
  end
 end,P,maps:get(inventory,P)).
attempt(P,A,Materials,Roll) ->
 Consumed=case A>=500 andalso A<508 of
  true->[{_,Kg}]=Materials,consume(P,maps:get(id,selected(P)),Kg);
  false->lists:foldl(fun({T,K},Acc)->consume_type(Acc,T,K) end,P,Materials)
 end,
 S=roll(chance(P,A,#{quality=>100.0}),Roll),
 P1=case S of
  true->Consumed;
  false when A>=500,A<508->P;
  false->damage_attempted_materials(P,Consumed)
 end,
 Worn=case A>=500 andalso A<508 of true->P1;false->wear(P1,selected(P)) end,
 {case Roll of validate->Worn;_->tick(Worn,action_skill(A)) end,S}.
spill(Plan,O) ->
 Cs=yonder_item:contents(O)++yonder_lock:released(O,gone),ensure(length(Cs)=<61,<<"Container spill exceeds transaction budget">>),
 B=ground(Plan,O,gone),
 lists:foldl(fun(I,A)->ground(A,absent,yonder_mining:locate(at(yonder_item:strip_world(I),xy(O)),O)) end,B,Cs).
seed(C) -> list_to_existing_atom(atom_to_list(C)++"_seed").
crop_type(C) -> list_to_existing_atom(atom_to_list(C)++"_crop").
growth(potato) -> 24*?HOUR;growth(flower)->24*?HOUR;growth(_)->48*?HOUR.
furnishing(T) -> lists:member(T,[lean_to,wooden_spoon,reed_table_basket,clay_salt_cellar,ceramic_mug,folded_napkin,metal_tankard]) orelse yonder_primitive:is_type(T) orelse lists:member(T,yonder_homestead:types()) orelse lists:member(T,yonder_hearths:types()) orelse lists:member(T,[carved_hare,carved_deer,model_rowboat]) orelse lists:member(T,[reed_mat,ornate_mirror,ornate_chair,goblet,tanning_vat,drying_rack,standing_mirror,animal_feeder,table,chair,bench,stool,bed,shelf,cupboard,chest,barrel,pelt_rug,candle,candleholder,flower_pot,campfire,furnace,brick_oven,small_anvil,large_anvil,wooden_planter,stone_urn,raised_planter,basket_planter,birdbath,birdhouse,insect_hotel,sundial,garden_trellis,garden_arch,garden_bench,potting_bench,compost_bin,pressed_flower_frame]).
heat_source(T) -> lists:member(T,[campfire,furnace,brick_oven,stone_hearth]).
heat_ceiling(T)->case T of furnace->1600.0;brick_oven->1200.0;candle->20.0;_->case yonder_hearths:light(T) of true->20.0;false->1300.0 end end.

%% Time-dependent changes are pure functions of persisted timestamps. Smelting
%% trials use the persisted batch seed and attempt index, never process RNG.
evolve(I,Now) -> yonder_trap:expire(yonder_heat:cool(evolve_state(I,Now),Now),Now).
evolve_state(#{type:=well}=I,Now)->yonder_well:evolve(I,Now);
evolve_state(#{apparel_batch:=_}=I,Now) -> yonder_apparel:evolve(I,Now);
evolve_state(#{garden:=_}=I,Now) -> yonder_gardening:evolve(I,Now);
evolve_state(#{type:=mine_section}=I,Now) ->
    Updated=yonder_mining:upgrade_collapse(I),M=maps:get(mining,Updated),
    Updated#{mining=>M#{status=>yonder_mining:status(Updated,Now),visual_at=>Now}};
evolve_state(#{crop:=_}=I,Now) ->
 Last=maps:get(crop_at,I,Now),D=maps:get(crop_damage,I,0.0),
 I#{crop_damage=>min(100.0,D+2*max(0,Now-Last)/?HOUR),crop_at=>max(Last,Now)};
evolve_state(#{lit:=true}=I,Now) -> evolve_fire(I,Now);
evolve_state(#{temperature:=T,heat_tick:=Last}=I,Now) ->
 Start=maps:get(cool_at,I,Last),From=maps:get(cool_from,I,T),
 Final=max(20.0,From-(From-20)*max(0,Now-Start)/600000),
 End=min(Now,Start+600000),AtEnd=max(20.0,From-(From-20)*max(0,End-Start)/600000),
 Cs=[cool_contents(C,[{Last,End,T,AtEnd}],Now,Final)||C<-yonder_item:contents(I)],
 I#{temperature=>Final,heat_tick=>max(Last,Now),cool_at=>Start,cool_from=>From,contents=>Cs};
evolve_state(#{temperature:=_,heat_at:=_}=I,Now) -> I#{render_temperature=>yonder_metal:temperature(I,Now),thermal_tick=>Now};
evolve_state(I,_) -> I.
%% Settle at reaction boundaries so live ticks and offline replay consume the
%% same batches, including when different ores finish at different times.
evolve_fire(I,Now) ->
 Last=maps:get(heat_tick,I,Now),Burn=min(max(0,Now-Last),maps:get(fuel_ms,I,0)),
 Max=heat_ceiling(maps:get(type,I)),
 Rate=case maps:get(type,I) of furnace->1180/300000;_->1180/600000 end,
 Next=next_heat_event(yonder_item:contents(I),Last,maps:get(temperature,I,20.0),Rate,Max),
 case Next=/=infinity andalso Next<Now andalso Next=<Last+Burn of
  true->evolve_state(heat_step(I,Next),Now);
  false->heat_step(I,Now)
 end.
next_heat_event(Cs,Last,T,Rate,Max) ->
 Times=[begin
  {Product,_,Ratio,Threshold}=heat_recipe(maps:get(type,C)),
  Own=case Product=/=none andalso Max>=Threshold andalso yonder_item:damage(C)<100 andalso yonder_item:weight(C)>=Ratio*0.001 of
   true->max(maps:get(batch_next,C,0),max(maps:get(loaded_at,C,Last)+60000,Last+ceil(max(0.0,Threshold-T)/Rate)));
   false->infinity end,
  min(Own,next_heat_event(yonder_item:contents(C),Last,T,Rate,Max))
 end||C<-Cs],
 lists:min([yonder_alloy:next(Cs,Last,T,Rate,Max)|Times]).
cool_contents(C,Segments,Now,Final) ->
 Heated=yonder_metal:stamp(yonder_heat:expose(C,Segments,Now,Final),Final,Now),
 case yonder_item:contents(C) of []->Heated;Cs->Heated#{contents=>[cool_contents(X,Segments,Now,Final)||X<-Cs]} end.
heat_step(I,Now) ->
 Last=maps:get(heat_tick,I,Now),Dt=max(0,Now-Last),Fuel=maps:get(fuel_ms,I,0),Burn=min(Dt,Fuel),
 Max=heat_ceiling(maps:get(type,I)),
 Rate=case maps:get(type,I) of furnace->1180/300000;_->1180/600000 end,
 T0=maps:get(temperature,I,20.0),Hot=min(Max,T0+Burn*Rate),T=max(20.0,Hot-(Hot-20)*max(0,Dt-Burn)/600000),
 Cs=[heat_item(C,I,Last,Now,Burn,T0,Rate,Max,T) || C<-yonder_item:contents(I)],
 I#{temperature=>T,heat_tick=>max(Last,Now),cool_at=>Last+Burn,cool_from=>Hot,fuel_ms=>max(0,Fuel-Burn),lit=>Fuel>Burn,contents=>yonder_alloy:react(Cs,T,Now)}.

heat_item(C,_Source,Last,Now,Burn,T0,Rate,Max,Final) ->
 Loaded=maps:get(loaded_at,C,Last),
 {Product,Mat,Ratio,Threshold}=heat_recipe(maps:get(type,C)),
 Ready=max(Loaded+60000,Last+ceil(max(0.0,Threshold-T0)/Rate)),End=Last+Burn,
 Out=case Product=/=none andalso Max>=Threshold andalso End>=Ready andalso yonder_item:damage(C)<100 of
 true->First=max(Ready,maps:get(batch_next,C,Ready)),Tries=min(256,1+max(0,End-First) div 60000),
  case First=<End of true->heat_trials(C,Product,Mat,Ratio,First,Tries);false->C end;
 false->C end,
 RampEnd=min(End,Last+max(0.0,(Max-T0)/Rate)),Hot=min(Max,T0+Burn*Rate),
 CoolEnd=min(Now,End+600000),CoolFinal=max(20.0,Hot-(Hot-20)*max(0,CoolEnd-End)/600000),
 Segments=[{Last,RampEnd,T0,min(Max,T0+max(0,RampEnd-Last)*Rate)},
           {RampEnd,End,Hot,Hot},{End,CoolEnd,Hot,CoolFinal}],
 Heated=case maps:take(heat_processed_at,Out) of
  {At,ProductItem}->
   Attempted=maps:merge(C,maps:with([damage,decay_state],ProductItem)),
   Before=yonder_heat:expose(Attempted,clip_heat(Segments,At),At,Final),
   case yonder_item:damage(Before)>=100 of
    true->Before;
    false->yonder_heat:expose(maps:merge(ProductItem,maps:with([damage,decay_state,burn_at],Before)),Segments,Now,Final) end;
  error->yonder_heat:expose(Out,Segments,Now,Final) end,
 Stamped=yonder_metal:stamp(Heated,Final,Now),
 case yonder_item:contents(C) of
  []->Stamped;
  Cs->Nested=[heat_item(X,C,Last,Now,Burn,T0,Rate,Max,Final)||X<-Cs],
   Stamped#{contents=>yonder_alloy:react(Nested,Final,Now)}
 end.
heat_recipe(Type0) ->
 Type=case yonder_fishing:raw(Type0) of true->raw_fish;false->Type0 end,
 case Type of
 iron_ore->{metal,iron,20.0,1200.0};copper_ore->{metal,copper,20.0,1085.0};tin_ore->{metal,tin,20.0,232.0};
 silver_ore->{metal,silver,20.0,962.0};gold_ore->{metal,gold,20.0,1064.0};lead_ore->{metal,lead,20.0,328.0};
 unfired_clay_rattle->{clay_rattle,stone,1.0,700.0};
 mushroom->{cooked_mushroom,none,1.0,200.0};shellfish->{cooked_shellfish,none,1.0,200.0};
 crushed_limestone->{lime,stone,1.0,900.0};raw_meat->{cooked_meat,none,1.0,200.0};raw_fish->{cooked_fish,none,1.0,200.0};dough->{bread,none,1.0,200.0};log->{charcoal,none,1.0,500.0};_->{none,none,1.0,0.0} end.
clip_heat(Segments,At)->[{A,min(B,At),T0,T0+(T1-T0)*(min(B,At)-A)/(B-A)}||{A,B,T0,T1}<-Segments,B>A,A<At].
heat_trials(C,_,_,_,_,0) -> C;
heat_trials(#{damage:=D}=C,_,_,_,_,_) when D>=100 -> C;
heat_trials(C,clay_rattle,Mat,_,At,_)->maps:without([batch_next,batch_seed,batch_attempt,batch_skill],C#{type=>clay_rattle,material=>Mat,heat_processed_at=>At});
heat_trials(C,Product,Mat,Ratio,At,N) ->
 Skill=maps:get(batch_skill,C,1.0),SkillChance=yonder_craft:success_chance(Skill,20,maps:get(quality,C)),
 %% Food does not train the saved blacksmithing skill. Give ordinary cooking
 %% a novice floor while retaining hot-load time, minute retries and damage.
 %% Advanced skill can still improve chance and determines quality as before.
 Chance=case Product of
  Food when Food=:=cooked_fish;Food=:=cooked_meat;Food=:=cooked_mushroom;Food=:=cooked_shellfish;Food=:=bread->max(75.0,SkillChance);
  _->SkillChance end,
 Index=maps:get(batch_attempt,C,0),Trial=erlang:phash2({maps:get(batch_seed,C,maps:get(id,C)),Index},1000000)/10000,
 %% Ore reduction is driven by heat; skill still determines metal quality.
 %% Repeated failed rolls used to leave small finds as unsmeltable residue.
 case (Product=:=metal orelse Trial<Chance) andalso yonder_item:weight(C)+0.0000001>=Ratio*0.001 of
 true->maps:without([batch_next,batch_seed,batch_attempt,batch_skill],C#{heat_processed_at=>At,type=>Product,material=>Mat,weight=>yonder_item:weight(C)/Ratio,quality=>max(1.0,min(Skill,maps:get(quality,C))*0.85)});
 false->Damaged=yonder_item:add_damage(C,1),
  Next=Damaged#{batch_attempt=>Index+1,batch_next=>At+60000},
  case yonder_item:weight(Next)>=Ratio*0.001 of true->heat_trials(Next,Product,Mat,Ratio,At+60000,N-1);false->Next end end.

forage(Face,_Skill) ->
 N=rand:uniform(100),
 Candidate=case Face of
 rock when N=<10->iron_ore;
 rock when N=<18->lists:nth(N-10,[copper_ore,tin_ore,silver_ore,gold_ore,lead_ore,limestone,limestone,rock]);
 rock->rock;
 %% 10% direct plus 50% of the basic table's 10% gives 15% fibre overall.
 grass when N=<10->fibre;
 grass when N=<60->yonder_craft:forage_find();
 grass when N=<70->garden_seed;
 grass when N=<94->seed(lists:nth(1+(N rem 8),crops()));grass when N=<97->wax;grass->blackberry;
 dirt when N=<25->seed(lists:nth(1+(N rem 8),crops()));dirt->rock;
 peat when N=<20->seed(hemp);peat->peat;_->yonder_habitat:forage(Face,N) end,
 Candidate.

blocked_edges(Items) ->
 lists:foldl(fun(I,Acc)->
  Parts=case maps:find(edge,I) of {ok,E}->[{E,maps:get(construction,I,#{})}];error->maps:to_list(maps:get(sections,I,#{})) end,
  lists:foldl(fun({E,S},A)->case complete(S) andalso not maps:get(open,S,false) of true->A#{E=>{maps:get(type,S),maps:get(quality,S,1.0)}};false->A end end,Acc,Parts)
 end,#{},maps:values(Items)).

%% Presentation descriptors are produced by the server. The client only draws
%% type, position, scale/reveal, yaw and tint; no crop/temperature/construction rules.
render(#{type:=unfinished_craft,craft_project:=#{product:=Product}}=I,_Now)->
 [{Product,0.0,0.0,0.0,1.0,1.0,1.0,maps:get(yaw,I,0.0),0.65,0.65,0.6}];
render(I,Now)->yonder_furniture:render(I,render_body(I,Now)++yonder_trap:attachment_render(I)++civic_banner_render(I))++
    [Part||{Part,_,_,_}<-yonder_surface:render_entries(I,Now)].
civic_banner_render(#{type:=settlement_marker,civic:=#{installed_banner:=Id}}=I)->
 case [B||#{id:=Bid,type:=banner}=B<-yonder_item:contents(I),Bid=:=Id] of
  [B]->{R,G,Blue}=yonder_dye:rgb(maps:get(dye,B,0)),
   [{banner,0.0,1.8,0.0,1.0,1.0,1.0,0.0,R,G,Blue}];
  _->[]
 end;
civic_banner_render(_)->[].
render_body(#{type:=handcart}=I,_) -> [{handcart,0.0,0.0,0.0,1.0,1.0,1.0,maps:get(yaw,I,0.0),1.0,1.0,1.0}];
render_body(#{rappel:=_}=I,_)->yonder_rappel:render(I);
render_body(#{type:=well}=I,_)->yonder_well:render(I);
render_body(#{trap:=_}=I,_) -> yonder_trap:render(I);
render_body(#{type:=ceramic_vase}=I,Now) -> yonder_vase:render(I,Now);
render_body(#{dye:=C}=I,_) when C>=1,C=<3 ->
 {R,G,B}=yonder_dye:rgb(C),[{maps:get(type,I),0.0,0.0,0.0,1.0,1.0,1.0,0.0,R,G,B}];
render_body(#{gem:=_}=I,_) -> yonder_goldsmithing:render(I);
render_body(#{type:=T}=I,_) when T=:=jewelry_ring;T=:=necklace;T=:=bracelet;T=:=crown;T=:=sceptre;T=:=ornate_mirror;T=:=goblet;T=:=ornate_chair -> yonder_goldsmithing:render(I);
render_body(#{type:=standing_mirror}=I,_) -> [{standing_mirror,0.0,0.0,0.0,1.0,1.0,1.0,maps:get(mirror_yaw,I,0.0),1.0,1.0,1.0}];
render_body(#{garden:=_}=I,Now) -> yonder_gardening:render(I,Now);
render_body(#{plant_material:=_}=I,Now) -> yonder_gardening:render(I,Now);
render_body(#{floral:=_}=I,Now) -> yonder_gardening:render(I,Now);
render_body(#{vessel:=_}=I,_)->yonder_vessel:render(I);
render_body(#{animal:=A}=I,Now)->
 Scale=min(1.0,max(0.35,0.35+0.65*(Now-maps:get(born_at,A))/maps:get(maturity_ms,yonder_animal:spec(maps:get(type,I))))),
 [{maps:get(type,I),0.0,0.0,0.0,Scale,Scale,Scale,maps:get(yaw,A,0.0),1.0,1.0,1.0}]++horse_tack_render(I,Scale);
render_body(#{type:=mine_section},_) -> [];
render_body(#{type:=flower_bed},_) -> [];
render_body(I,Now) ->
 Base={maps:get(type,I),0.0,0.0,0.0,1.0,1.0,1.0,0.0,1.0,1.0,1.0},
 case I of
 #{civic:=#{project:=#{complete:=false}=Project}}->
  Mass=maps:get(mass,Project),Total=Mass+lists:sum(maps:values(maps:get(remaining,Project))),
  [{element(1,Base),0.0,0.0,0.0,1.0,max(0.08,Mass/max(1.0,Total)),1.0,0.0,0.7,0.7,0.65}];
 #{type:=felled_tree}->
  Source=maps:get(felled_from,I,#{}),Scale=max(0.15,maps:get(scale,Source,128)/128.0),
  [{felled_tree,0.0,0.0,0.0,Scale,Scale,Scale,maps:get(yaw,Source,0)*2*math:pi()/256,1.0,1.0,1.0}];
 #{type:=building_plan,tiles:=Tiles,sections:=Sections}->
  X0=maps:get(tile_x,I)+0.5,Y0=maps:get(tile_y,I)+0.5,
  %% Tile descriptors expand into perimeter frames on the client. Once the
  %% plan is fixed, only the explicit sections may request those frames.
  [{building_plan,(X+0.5-X0)*yonder_map:tile_metres(),0.02,(Y+0.5-Y0)*yonder_map:tile_metres(),1.0,1.0,1.0,0.0,0.3,0.8,0.8} || {X,Y}<-Tiles,not maps:get(finished,I,false)]++
  [render_section(E,S,X0,Y0,0.0)||{E,S}<-maps:to_list(Sections),visible_section(I,S)]++
  [{roof_visual(maps:get(type,S)),(X+0.5-X0)*yonder_map:tile_metres(),2.8,(Y+0.5-Y0)*yonder_map:tile_metres(),max(0.1,maps:get(progress,S,0)/maps:get(required,S,10)),case maps:get(type,S) of brush_roof->1.0;_->0.05 end,case maps:get(type,S) of brush_roof->1.0;_->25.0 end,0.0,element(1,roof_colour(maps:get(type,S))),element(2,roof_colour(maps:get(type,S))),element(3,roof_colour(maps:get(type,S)))}||{{X,Y},S}<-maps:to_list(maps:get(roofs,I,#{}))];
 #{edge:=E,construction:=S}->[render_section(E,S,maps:get(tile_x,I)+0.5,maps:get(tile_y,I)+0.5,0.0)];
 #{crop:=C}->
  O=evolve(I,Now),Age=min(1.0,max(0.1,(Now-maps:get(planted_at,O))/growth(C))),
  D=maps:get(crop_damage,O),Pot=maps:get(type,I)=:=flower_pot,
  (case Pot of true->[Base];false->[] end)++[{crop_type(C),0.0,case Pot of true->0.4;false->0.0 end,0.0,1.0,Age,1.0,0.0,case D>=100 of true->0.5;false->0.4 end,case D>=100 of true->0.25;false->0.9 end,0.25}];
 #{type:=flower_pot,soil:=true}->[Base,{clay,0.0,0.3,0.0,1.2,0.1,1.2,0.0,0.4,0.25,0.1}];
 %% The client derives flames from remaining fuel; render only the physical object.
 #{lit:=true}->[Base];
 _->Temp=yonder_metal:temperature(I,Now),Hot=case Temp>100 of true->0.3;false->1.0 end,
  [{element(1,Base),0.0,0.0,0.0,1.0,1.0,1.0,0.0,1.0,Hot*(1-yonder_item:damage(I)/150),Hot*(1-yonder_item:damage(I)/150)}]
 end.

%% Animal attachment offsets are in the authored animal frame. The client
%% rotates them with the interpolated (or ridden) animal, including selection.
horse_tack_render(#{type:=horse,horse_tack:=Tack},Scale)->
 Blanket=case maps:is_key(saddle_blanket,Tack) of true->0.04;false->0.0 end,
 [{Type,0.0,Y*Scale,Z*Scale,Scale,Scale,Scale,0.0,1.0,1.0,1.0} ||
  {Type,Y,Z}<-[{saddle_blanket,1.35,0.0},{saddle,1.37+Blanket,0.0},{bridle,1.55,-1.02}],
  maps:is_key(Type,Tack)];
horse_tack_render(_,_) -> [].
visible_section(I,S) ->
 Empty=maps:get(type,S)=:=boundary_frame orelse maps:get(progress,S,0)=:=0,
 %% History provenance also covers ruins imported before the section marker.
 not (Empty andalso (maps:get(ruined,S,false) orelse maps:is_key(history,I))).
%% Open leaves move away from their section's midpoint. Keep their context
%% target attached to the original edge rather than inferring it from position.
open_section_edge(I,T,DX,DY)->
 first([E||{E,S}<-maps:to_list(maps:get(sections,I,#{})),maps:get(open,S,false),
    {Type,X,_,Y,_,_,_,_,_,_,_}<-[render_section(E,S,maps:get(tile_x,I)+0.5,maps:get(tile_y,I)+0.5,0.0)],
    Type=:=T,abs(X-DX)<0.000001,abs(Y-DY)<0.000001]).

render_section({Axis,X,Y},S,X0,Y0,Z) ->
 {Mx,My,Yaw}=case Axis of h->{X+0.5,Y,0.0};v->{X,Y+0.5,1.570796327} end,
 Progress=maps:get(progress,S,0),Required=maps:get(required,S,10),
 Type=case Progress of 0->boundary_frame;_->maps:get(type,S) end,
 Height=case Progress of 0->1.0;_->min(1.0,Progress/Required) end,
 Turn=case maps:get(open,S,false) of true->math:pi()/2;false->0.0 end,
 %% Meshes are centred. Translate the rotated centre to keep the leaf's
 %% negative-X edge fixed at its hinge. Game Y is the client's negative Z.
 HalfWidth=yonder_map:tile_metres()*case Type of wooden_door->0.12;_->0.5 end,
 Dx=HalfWidth*(math:cos(Yaw+Turn)-math:cos(Yaw)),
 Dy=HalfWidth*(math:sin(Yaw)-math:sin(Yaw+Turn)),
 {Type,(Mx-X0)*yonder_map:tile_metres()+Dx,Z,(My-Y0)*yonder_map:tile_metres()+Dy,1.0,Height,1.0,Yaw+Turn,1.0,1-maps:get(damage,S,0)/150,1-maps:get(damage,S,0)/150}.

component_kg(I,Kg) -> case lists:member(yonder_item:material(I),yonder_metal:metals()) of
    true->Kg*maps:get(density,yonder_metal:properties(yonder_item:material(I)));
    false->Kg end.

damage_action(W,P,T,Base) ->
 {O,Key,S}=case T of {item,_}->I=target(W,P,T),case maps:find(construction,I) of {ok,C}->{I,construction,C};error->{I,body,I} end;_->section(W,P,T) end,
 Tool=selected(P),Amount=damage_amount(P,S#{material=>maps:get(material,S,yonder_item:material(O))}),
 Damage=min(case {maps:get(type,O),yonder_civic_actions:project_complete(O)} of {watchtower,true}->99;_->100 end,maps:get(damage,S,0)+Amount),N=S#{damage=>Damage},
 B=Base#{player=>wear(P,Tool),civic=>[{damage,maps:get(id,O),xy(O)}]},
 case {Damage>=100 andalso not yonder_vessel:is_vessel(O),Key} of
 {true,body}->spill(B,O);{true,construction}->spill(B,O);
 {true,{roofs,XY}}->ground(B,O,O#{roofs=>maps:remove(XY,maps:get(roofs,O))});
 {true,_}->Changed=change_section(B,O,Key,collapsed_section(S)),
    lists:foldl(fun(L,Acc)->ground(Acc,absent,yonder_mining:locate(at(yonder_item:strip_world(L),xy(O)),O)) end,Changed,yonder_lock:released(S,gone));
 {false,body}->ground(B,O,N);_->change_section(B,O,Key,N) end.

damage_amount(P,S) ->
 Tool=selected(P),Material=maps:get(material,S,pine),SkillName=case Material of stone->masonry;_->carpentry end,
 Skill=maps:get(SkillName,maps:get(skills,P),1.0),
 Resistance=case Material of stone->2.0;M->case lists:member(M,yonder_metal:metals()) of true->3.0*yonder_metal:effectiveness(#{type=>metal,material=>M});false->1.0 end end,
 max(1,min(25,round((5+Skill/10+yonder_craft:effective_ql(Tool)/10)/(Resistance*(case yonder_primitive:is_type(maps:get(type,S,none)) of true->0.5;false->1.0 end)*(1+maps:get(quality,S,1.0)/100))))).

spill_contents(O) -> [yonder_mining:locate(at(yonder_item:strip_world(I),xy(O)),O)||I<-yonder_item:contents(O)++yonder_lock:released(O,gone)].

roof_visual(T) when T=:=reed_thatch_roof;T=:=heather_thatch_roof->wooden_roof;
roof_visual(slate_roof)->stone_roof;roof_visual(T)->T.
roof_colour(reed_thatch_roof)->{1.0,0.85,0.55};
roof_colour(heather_thatch_roof)->{0.75,0.65,0.5};
roof_colour(slate_roof)->{0.45,0.5,0.6};roof_colour(_)->{1.0,1.0,1.0}.

describe(W,P,{deck_item,_,_}=T,Now)->yonder_vessel_deck:describe(W,P,T,Now);
describe(W,P,T,Now) ->
 try
  O=case T of {item,_}->target(W,P,T);{inv,_}->target(W,P,T);_->try section(W,P,T) of {Root,_,S} when is_map(Root),is_map(S)->S catch throw:{expansion,_}->#{} end end,
  I=evolve(O,Now),
  Temperature=case maps:is_key(temperature,I) of true->io_lib:format(" Temperature: ~B C.",[round(case heat_source(maps:get(type,I,none)) of true->maps:get(temperature,I);false->yonder_metal:temperature(I,Now) end)]);false->[] end,
  Fuel=fuel_description(I),
  Progress=case maps:find(construction,I) of {ok,C}->C;error->I end,
  Unfinished=maps:is_key(progress,Progress) andalso not complete(Progress),
  Temporary=case Unfinished andalso yonder_primitive:is_type(maps:get(type,Progress,none)) of true-><<" Temporary construction: at most 10 QL.">>;false-><<>> end,
  Construction=case Unfinished of true->io_lib:format(" Construction: ~B / ~B contributions; damage ~B.",[maps:get(progress,Progress),maps:get(required,Progress),maps:get(damage,Progress,0)]);false->[] end,
  Crop=case maps:find(crop,I) of {ok,CropType}->
      Stage=case maps:get(crop_damage,I,0.0)>=100 of true->"The crop has withered.";false->
          case Now-maps:get(planted_at,I)>=growth(CropType) of true->"Ready to harvest.";false->"The crop is growing." end end,
      io_lib:format(" Crop damage: ~.1f. ~s",[maps:get(crop_damage,I),Stage]);error->[] end,
  iolist_to_binary([yonder_underwater:describe(W,P,T,Now),yonder_trap:describe(W,P,T,Now),case maps:get(salted,I,false) of true-><<" Salted: remaining freshness preserved sevenfold.">>;false-><<>> end,yonder_lock:describe(Progress),Temperature,Fuel,Temporary,Construction,Crop,yonder_vessel:describe(I),yonder_gardening:describe(I,Now),yonder_homestead:describe(I),yonder_cart:describe(I),yonder_trail_crafts:describe(I),yonder_hearths:describe(I),yonder_table_crafts:describe(I),yonder_water:describe(I),yonder_well:describe(I),yonder_rappel:describe(I),yonder_vase:describe(I),yonder_bell:describe(I),yonder_document_actions:describe(I),yonder_apparel:describe(I,Now),yonder_equipment:describe(I),yonder_goldsmithing:describe(I)])
 catch throw:{expansion,_}-><<>> end.

alive(#{type:=hand},_) -> true;
alive(I,Now) -> case yonder_item:settle(I,Now) of {ok,Next}->maps:get(type,Next)=:=maps:get(type,I);_->false end.


fuel_description(I) ->
 case heat_source(maps:get(type,I,none)) orelse maps:get(type,I,none)=:=candle orelse yonder_hearths:light(maps:get(type,I,none)) of
  false -> [];
  true ->
   Fuel=maps:get(fuel_ms,I,case maps:get(type,I) of candle->3600000;_->0 end),
   case {maps:get(lit,I,false),Fuel} of
    {_,0} -> "\nIt has no fuel left.";
    {false,_} -> "\nIt is unlit, but still has fuel.";
    {true,F} when F=<60000 -> "\nIt looks like it will go out very soon.";
    {true,F} when F=<300000 -> "\nIt looks like it will go out soon.";
    {true,F} when F=<900000 -> "\nIt looks like it will keep burning for a while.";
    _ -> "\nIt looks like it will burn for a long time."
   end
 end.

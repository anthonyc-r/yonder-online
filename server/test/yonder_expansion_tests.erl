-module(yonder_expansion_tests).
-include_lib("eunit/include/eunit.hrl").
world(Is) -> #{items=>maps:from_list([{maps:get(id,I),I}||I<-Is]),walls=>#{},corners=>maps:from_list([{{X,Y},{10,dirt,0}}||X<-lists:seq(0,40),Y<-lists:seq(0,40)]),width=>40,height=>40}.
p(Is) -> (yonder_player:new(<<"builder">>,{10.5,10.5}))#{id=>1,entity_id=>yonder_identity:entity(player,1),inventory=>Is,selected=>0}.
i(Id,T,W) -> yonder_item:new(yonder_identity:entity(item,Id),T,80.0,float(W)).
pos(I) -> I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
action(T) -> [A|_]=[A||#{action:=A,product:=P}<-yonder_catalogue:recipes(),P=:=T],A.
alloc() -> yonder_identity:entity(item,999).

nails_mass_temperature_and_material_test() ->
 Now=erlang:system_time(millisecond),Metal=yonder_metal:stamp((i(2,metal,1))#{material=>copper},900.0,Now),Anvil=pos(i(3,small_anvil,1)),
 P=p([Metal]),T={item,maps:get(id,Anvil)},A=action(small_nail),
 {ok,Plan}=yonder_expansion:plan(world([Anvil]),P,A,T,Now,fun alloc/0,success),
 [Left,Nail]=maps:get(inventory,maps:get(player,Plan)),
 ?assertEqual(copper,yonder_item:material(Nail)),?assert(abs(yonder_item:weight(Nail)-0.0228)<0.001),
 ?assert(abs(yonder_item:weight(Left)+yonder_item:weight(Nail)-1)<0.001),
 ?assertMatch({error,_},yonder_expansion:plan(world([Anvil]),P,A,T,Now+600001,fun alloc/0,success)).

failed_recipe_loses_only_attempted_fraction_test() ->
 Now=erlang:system_time(millisecond),Metal=yonder_metal:stamp(i(2,metal,1),1200.0,Now),Anvil=pos(i(3,small_anvil,1)),
 {ok,Plan}=yonder_expansion:plan(world([Anvil]),p([Metal]),action(small_nail),{item,maps:get(id,Anvil)},Now,fun alloc/0,fail),
 [Left]=maps:get(inventory,maps:get(player,Plan)),?assertEqual(0.998,yonder_item:weight(Left)).

bootstrap_and_mallet_knife_test() ->
 Knife=i(2,crude_knife,0.15),Stick=i(3,stick,0.3),P=p([Knife,Stick]),
 ?assertEqual(ok,yonder_expansion:check(world([]),P,action(fire_drill),{inv,maps:get(id,Stick)})),
 Log=i(4,log,20),?assertMatch({error,_},yonder_expansion:check(world([]),p([Knife,Log]),action(mallet_head),{inv,maps:get(id,Log)})).

packing_requires_shovel_test() ->
 T={tile,10,10},W=world([]),
 ?assertMatch({ok,_},yonder_expansion:plan(W,p([i(2,shovel,1.2)]),423,T,1000,fun alloc/0,success)),
 ?assertMatch({error,_},yonder_expansion:plan(W,p([i(2,mallet,1.1)]),423,T,1000,fun alloc/0,success)).

construction_atomic_pair_and_progress_test() ->
 P=p([i(2,mallet,1.1),i(3,plank,20),i(4,small_nail,0.2)]),
 {ok,Plan}=yonder_expansion:plan(world([]),P,600,{edge,h,10,10},1000,fun alloc/0,success),
 [{put,O}]=maps:get(ground,Plan),?assertMatch(#{progress:=1,required:=10},maps:get(construction,O)),
 ?assertEqual(#{},yonder_expansion:blocked_edges(#{maps:get(id,O)=>O})),
 ?assertMatch({error,_},yonder_expansion:plan(world([]),p([i(2,mallet,1.1),i(3,plank,20)]),600,{edge,h,10,10},1000,fun alloc/0,success)).

failed_construction_preserves_material_stacks_test() ->
 Now=erlang:system_time(millisecond),
 %% Both partial planks are needed; the spare plank must remain untouched.
 Is=[i(2,mallet,1.1),i(3,plank,1),i(4,plank,2),i(5,plank,2),
     (i(6,small_nail,0.0228))#{material=>copper}],P=p(Is),
 {ok,Plan}=yonder_expansion:plan(world([]),P,600,{edge,h,10,10},Now,fun alloc/0,fail),
 ?assertEqual([],maps:get(ground,Plan)),
 After=maps:get(player,Plan),
 lists:foreach(fun(I)->
  {ok,Left}=yonder_player:item_by_id(After,maps:get(id,I)),
  ?assertEqual(yonder_item:weight(I),yonder_item:weight(Left)),
  Hit=case maps:get(id,I)=:=yonder_identity:entity(item,5) of true->0;false->1 end,
  ?assertEqual(Hit,yonder_item:damage(Left))
 end,Is),
 %% A failure must leave enough complete nails for the next successful attempt.
 {ok,Retry}=yonder_expansion:plan(world([]),After,600,{edge,h,10,10},Now,fun alloc/0,success),
 [{put,Fence}]=maps:get(ground,Retry),?assertMatch(#{progress:=1},maps:get(construction,Fence)),
 ?assertEqual(none,yonder_player:item_by_id(maps:get(player,Retry),yonder_identity:entity(item,6))).

failed_house_contributions_preserve_progress_test() ->
 Now=erlang:system_time(millisecond),Edge={h,10,10},
 Wall=#{type=>stone_wall,progress=>3,required=>10,quality=>75.0,damage=>4},
 Roof=#{type=>wooden_roof,progress=>2,required=>10,quality=>70.0,damage=>0},
 House=(pos(i(10,building_plan,20)))#{fixed=>true,finished=>true,tiles=>[{10,10}],
   sections=>#{Edge=>Wall},roofs=>#{{10,10}=>Roof}},
 P=p([i(2,mallet,1.1),i(3,brick,20),i(4,mortar,1),i(5,plank,2),i(6,large_nail,0.05)]),
 lists:foreach(fun({Target,Used})->
  {ok,Plan}=yonder_expansion:plan(world([House]),P,414,Target,Now,fun alloc/0,fail),
  ?assertEqual([{put,House}],maps:get(ground,Plan)),
  After=maps:get(player,Plan),
  lists:foreach(fun(I)->
   {ok,Left}=yonder_player:item_by_id(After,maps:get(id,I)),
   ?assertEqual(yonder_item:weight(I),yonder_item:weight(Left)),
   ?assertEqual(case lists:member(maps:get(type,I),[mallet|Used]) of true->1;false->0 end,yonder_item:damage(Left))
  end,maps:get(inventory,P))
 end,[{{edge,h,10,10},[brick,mortar]},{{tile,10,10},[plank,large_nail]}]),
 Complete=House#{sections=>#{Edge=>Wall#{progress=>10}},roofs=>#{}},
 {ok,FailedRoof}=yonder_expansion:plan(world([Complete]),P,613,{tile,10,10},Now,fun alloc/0,fail),
 ?assertEqual([],maps:get(ground,FailedRoof)).

failed_metal_gate_damages_only_eligible_material_test() ->
 Now=erlang:system_time(millisecond),
 Cold=(i(3,metal,3))#{material=>gold},
 Wrong=yonder_metal:stamp(i(4,metal,3),1600.0,Now),
 Gold=yonder_metal:stamp((i(5,metal,2.45))#{material=>gold},1600.0,Now),
 P=p([i(2,mallet,1.1),Cold,Wrong,Gold,i(6,large_nail,0.05)]),
 {ok,Plan}=yonder_expansion:plan(world([]),P,626,{edge,h,10,10},Now,fun alloc/0,fail),
 After=maps:get(player,Plan),
 lists:foreach(fun(I)->?assertEqual({ok,I},yonder_player:item_by_id(After,maps:get(id,I))) end,[Cold,Wrong]),
 {ok,Left}=yonder_player:item_by_id(After,maps:get(id,Gold)),
 ?assertEqual(2.45,yonder_item:weight(Left)),?assertEqual(1,yonder_item:damage(Left)).

failed_paving_preserves_material_weight_test() ->
 Now=erlang:system_time(millisecond),
 Ground=(pos(i(10,packed_dirt,20)))#{fixed=>true,slot=>{surface,{10,10}}},
 lists:foreach(fun({A,Type})->
  P=p([i(2,mallet,1.1),i(3,Type,20)]),
  {ok,Plan}=yonder_expansion:plan(world([Ground]),P,A,{tile,10,10},Now,fun alloc/0,fail),
  ?assertEqual([],maps:get(ground,Plan)),
  {ok,Left}=yonder_player:item_by_id(maps:get(player,Plan),yonder_identity:entity(item,3)),
  ?assertEqual(20.0,yonder_item:weight(Left)),?assertEqual(1,yonder_item:damage(Left))
 end,[{425,cobblestones},{426,paving_slab}]).

crop_elapsed_time_test() ->
 Crop=(pos(i(2,wheat_crop,0.2)))#{crop=>wheat,planted_at=>1000,crop_at=>1000,crop_damage=>0.0},
 Half=yonder_expansion:evolve(Crop,1000+12*3600000),?assertEqual(24.0,maps:get(crop_damage,Half)),
 ?assertEqual(yonder_expansion:evolve(Crop,1000+24*3600000),yonder_expansion:evolve(Half,1000+24*3600000)).

heat_batch_is_replay_stable_test() ->
 Ore=(i(2,iron_ore,20))#{loaded_at=>1000,batch_skill=>100.0,batch_seed=>1234},
 Fire=(pos(i(3,furnace,20)))#{lit=>true,heat_tick=>1000,temperature=>20.0,fuel_ms=>3600000,contents=>[Ore]},
 A=yonder_expansion:evolve(Fire,1000+600000),B=yonder_expansion:evolve(Fire,1000+600000),?assertEqual(A,B),
 [Out]=maps:get(contents,A),?assertEqual(metal,maps:get(type,Out)),?assert(yonder_item:weight(Out)=<1.0).

all_metals_support_forging_test() ->
 Now=erlang:system_time(millisecond),Anvil=pos(i(3,large_anvil,5)),
 lists:foreach(fun(M)->Metal=yonder_metal:stamp((i(2,metal,20))#{material=>M},1600.0,Now),
 {ok,Plan}=yonder_expansion:plan(world([Anvil]),p([Metal]),action(metal_longsword_blade),{item,maps:get(id,Anvil)},Now,fun alloc/0,success),
 Out=lists:last(maps:get(inventory,maps:get(player,Plan))),?assertEqual(M,yonder_item:material(Out)) end,yonder_metal:metals()).

small_anvil_preserves_uneven_excess_test() ->
 Now=erlang:system_time(millisecond),A=yonder_metal:stamp(i(2,metal,2),1200.0,Now),B=yonder_metal:stamp(i(3,metal,0.1),1200.0,Now),
 {ok,Plan}=yonder_expansion:plan(world([]),p([A,B]),action(small_anvil),{inv,maps:get(id,B)},Now,fun alloc/0,success),
 Inv=maps:get(inventory,maps:get(player,Plan)),?assert(abs(lists:sum([yonder_item:weight(I)||I<-Inv])-2.1)<0.001),
 ?assertEqual(1.0,yonder_item:weight(lists:last(Inv))).

all_material_gates_and_collision_test() ->
 P=p([i(2,mallet,1.1),yonder_metal:stamp((i(3,metal,20))#{material=>gold},1600.0,erlang:system_time(millisecond)),i(4,large_nail,0.5)]),
 {ok,Plan}=yonder_expansion:plan(world([]),P,626,{edge,h,10,10},1000,fun alloc/0,success),
 [{put,O}]=maps:get(ground,Plan),?assertEqual(gold,yonder_item:material(O)),
 S=maps:get(construction,O),Closed=O#{construction=>S#{progress=>10}},
 W=yonder_expansion:blocked_edges(#{1=>Closed}),
 {_,Y}=yonder_collision:move(W,{10.5,9.5},{10.5,10.5}),?assert(Y<10.0),
 Open=Closed#{construction=>(maps:get(construction,Closed))#{open=>true}},
 ?assertEqual(#{},yonder_expansion:blocked_edges(#{1=>Open})),
 {OX,OY}=yonder_collision:move(#{},{10.5,9.5},{10.5,10.5}),
 ?assert(abs(OX-10.5)<0.000001 andalso abs(OY-10.5)<0.000001).

building_frames_and_roof_dependency_test() ->
 W=world([]),P=p([i(2,mallet,1.1)]),
 {ok,Start}=yonder_expansion:plan(W,P,410,{tile,10,10},1000,fun alloc/0,success),
 [{put,B}]=maps:get(ground,Start),W1=W#{items=>#{maps:get(id,B)=>B}},
 {ok,Finished}=yonder_expansion:plan(W1,P,413,{tile,10,10},1000,fun alloc/0,success),
 [{put,Frame}]=maps:get(ground,Finished),?assertEqual(4,map_size(maps:get(sections,Frame))),
 W2=W#{items=>#{maps:get(id,Frame)=>Frame}},
 ?assertMatch({error,_},yonder_expansion:plan(W2,P,613,{tile,10,10},1000,fun alloc/0,success)),
 ?assertMatch({error,_},yonder_expansion:plan(W1,P,411,{tile,12,10},1000,fun alloc/0,success)).

fractional_seeds_combine_test() ->
 A=i(2,wheat_seed,0.008),B=i(3,wheat_seed,0.008),
 {ok,Combined}=yonder_item:combine(A,B),?assertEqual(0.016,yonder_item:weight(Combined)).

large_plan_payload_is_bounded_test() ->
 Tiles=[{X,10}||X<-lists:seq(0,255)],B=(pos(i(2,building_plan,20)))#{tiles=>Tiles,sections=>#{},roofs=>#{},fixed=>true,finished=>false},
 W=(world([B]))#{width=>512},P=p([i(3,mallet,1.1)]),
 {ok,Plan}=yonder_expansion:plan(W,P,413,{tile,10,10},1000,fun alloc/0,success),
 [{put,Frame}]=maps:get(ground,Plan),?assertEqual(514,map_size(maps:get(sections,Frame))),
 Roof=#{type=>stone_roof,progress=>10,required=>10,damage=>0,quality=>80.0},
 Full=Frame#{roofs=>maps:from_list([{T,Roof}||T<-Tiles])},
 ?assert(byte_size(yonder_transfer_pg:item_payload(Full))<65536),
 ?assert(length(yonder_expansion:render(Full,1000))=<1536).

catalogue_all_recipes_are_executable_test() ->
 Now=erlang:system_time(millisecond),
 lists:foreach(fun(R)->
   TT=maps:get(tool,R),MT=maps:get(material,R),
   Tool=yonder_metal:stamp(i(2,TT,1000),1600.0,Now),Material=yonder_metal:stamp(i(3,MT,1000),1600.0,Now),
   Extras=[i(10+N,T,1000)||{{T,_},N}<-lists:zip(maps:get(extra,R,[]),lists:seq(1,length(maps:get(extra,R,[]))))],
   Is=case TT of hand->[Material|Extras];_->[Tool,Material|Extras] end,
   Player=case TT of hand->(p(Is))#{selected=>none};_->p(Is) end,
   {ok,Plan}=yonder_expansion:plan(world([]),Player,maps:get(action,R),{inv,maps:get(id,Material)},Now,fun alloc/0,success),
   ?assertEqual(maps:get(product,R),maps:get(type,lists:last(maps:get(inventory,maps:get(player,Plan)))))
 end,yonder_catalogue:recipes()).

heat_incremental_matches_restart_test() ->
 Ore=(i(2,iron_ore,20))#{loaded_at=>1000,batch_skill=>40.0,batch_seed=>12},
 Fire=(pos(i(3,furnace,20)))#{lit=>true,heat_tick=>1000,temperature=>20.0,fuel_ms=>900000,contents=>[Ore]},
 Once=yonder_expansion:evolve(Fire,901000),
 Steps=lists:foldl(fun(T,I)->yonder_expansion:evolve(I,T) end,Fire,lists:seq(31000,901000,30000)),
 [A]=maps:get(contents,Once),[B]=maps:get(contents,Steps),
 ?assertEqual(maps:with([type,material,weight,batch_attempt],A),maps:with([type,material,weight,batch_attempt],B)),
 ?assertEqual(false,maps:get(lit,Once)),?assertEqual(0,maps:get(fuel_ms,Once)).

harvest_tending_and_public_damage_test() ->
 Now=erlang:system_time(millisecond),Crop=(pos(i(2,potato_crop,0.2)))#{fixed=>true,crop=>potato,planted_at=>Now-86400000,crop_at=>Now,crop_damage=>48.0,seed_quality=>80.0},
 P=p([i(3,metal_rake,1.2)]),W=world([Crop]),T={item,maps:get(id,Crop)},
 {ok,Tend}=yonder_expansion:plan(W,P,421,T,Now,fun alloc/0,success),[{put,Healthy}]=maps:get(ground,Tend),?assertEqual(23.0,maps:get(crop_damage,Healthy)),
 put(expansion_test_alloc,1000),Alloc=fun()->N=get(expansion_test_alloc),put(expansion_test_alloc,N+1),yonder_identity:entity(item,N) end,
 {ok,Harvest}=yonder_expansion:plan(world([Healthy]),maps:get(player,Tend),422,T,Now,Alloc,success),
 Inv=maps:get(inventory,maps:get(player,Harvest)),?assert(lists:any(fun(I)->maps:get(type,I)=:=potato end,Inv)),?assert(lists:any(fun(I)->maps:get(type,I)=:=potato_seed end,Inv)),
 Chest=(pos(i(4,chest,20)))#{damage=>99},
 ?assertMatch({ok,_},yonder_expansion:plan(world([Chest]),(p([]))#{selected=>none},400,{item,maps:get(id,Chest)},Now,Alloc,success)).

storage_rejects_nesting_and_capacity_test() ->
 Now=erlang:system_time(millisecond),Chest=pos(i(2,chest,20)),T={item,maps:get(id,Chest)},
 ?assertMatch({error,_},yonder_expansion:plan(world([Chest]),p([i(3,barrel,20)]),401,T,Now,fun alloc/0,success)),
 Full=Chest#{contents=>[i(N,rock,0.2)||N<-lists:seq(10,69)]},
 ?assertMatch({error,_},yonder_expansion:plan(world([Full]),p([i(3,rock,0.2)]),401,T,Now,fun alloc/0,success)).

cooling_and_refueling_preserve_elapsed_heat_test() ->
 Now=erlang:system_time(millisecond),Fire=(pos(i(2,campfire,20)))#{lit=>true,heat_tick=>Now-300000,temperature=>20.0,fuel_ms=>600000,contents=>[]},
 {ok,Plan}=yonder_expansion:plan(world([Fire]),p([i(3,log,2)]),402,{item,maps:get(id,Fire)},Now,fun alloc/0,success),
 [{put,Refueled}]=maps:get(ground,Plan),?assert(abs(maps:get(temperature,Refueled)-610.0)<0.000001),
 Out=yonder_expansion:evolve(Fire,Now+300000),?assertEqual(false,maps:get(lit,Out)),
 Cold=lists:foldl(fun(T,O)->yonder_expansion:evolve(O,T) end,Out,lists:seq(Now+330000,Now+900000,30000)),
 ?assertEqual(20.0,maps:get(temperature,Cold)).

complete_furnished_house_progression_test() ->
 Now=erlang:system_time(millisecond),put(expansion_test_alloc,2000),
 Alloc=fun()->N=get(expansion_test_alloc),put(expansion_test_alloc,N+1),yonder_identity:entity(item,N) end,
 P=p([i(2,mallet,1.1),i(3,plank,500),i(4,large_nail,10),i(5,brick,500),i(6,mortar,50)]),
 Step=fun(A,T,{W,P0})->{ok,Plan}=yonder_expansion:plan(W,P0,A,T,Now,Alloc,success),
   Is=lists:foldl(fun({put,I},Acc)->Acc#{maps:get(id,I)=>I};({delete,Id},Acc)->maps:remove(Id,Acc) end,maps:get(items,W),maps:get(ground,Plan)),
   {W#{items=>Is},maps:get(player,Plan)} end,
 Start=Step(413,{tile,10,10},Step(410,{tile,10,10},{world([]),P})),
 Walls=lists:foldl(fun({A,T},Acc)->First=Step(A,T,Acc),lists:foldl(fun(_,St)->Step(414,T,St) end,First,lists:seq(1,9)) end,Start,
   [{604,{edge,h,10,10}},{606,{edge,v,10,10}},{608,{edge,h,10,11}},{605,{edge,v,11,10}}]),
 RoofStart=Step(613,{tile,10,10},Walls),
 {W1,P1}=lists:foldl(fun(_,St)->Step(414,{tile,10,10},St) end,RoofStart,lists:seq(1,9)),
 [House]=maps:values(maps:get(items,W1)),?assert(lists:all(fun(S)->maps:get(progress,S)=:=10 end,maps:values(maps:get(sections,House)))),
 ?assertEqual(10,maps:get(progress,maps:get({10,10},maps:get(roofs,House)))),
 {_,P2}=Step(action(table),{inv,yonder_identity:entity(item,3)},{W1,P1}),
 ?assertEqual(table,maps:get(type,lists:last(maps:get(inventory,P2)))),
 {W2,_}=Step(415,{edge,h,10,11},{W1,P2}),
 ?assertNot(maps:is_key({h,10,11},yonder_expansion:blocked_edges(maps:get(items,W2)))).

metal_nails_contribute_whole_units_test() ->
 Now=erlang:system_time(millisecond),Nail=(i(4,small_nail,0.0228))#{material=>copper},
 {ok,Plan}=yonder_expansion:plan(world([]),p([i(2,mallet,1.1),i(3,plank,2),Nail]),600,{edge,h,10,10},Now,fun alloc/0,success),
 ?assertEqual(none,yonder_player:item_by_id(maps:get(player,Plan),maps:get(id,Nail))).

plan_removal_and_holes_test() ->
 Now=erlang:system_time(millisecond),P=p([i(2,mallet,1.1)]),
 Line=(pos(i(3,building_plan,20)))#{fixed=>true,finished=>false,tiles=>[{9,10},{10,10},{11,10}],sections=>#{},roofs=>#{}},
 ?assertMatch({error,_},yonder_expansion:plan(world([Line]),P,412,{tile,10,10},Now,fun alloc/0,success)),
 Ring=[{X,Y}||X<-lists:seq(9,11),Y<-lists:seq(9,11),{X,Y}=/={10,10},{X,Y}=/={10,9}],
 Open=Line#{tiles=>Ring},
 ?assertMatch({error,_},yonder_expansion:plan(world([Open]),P,411,{tile,10,9},Now,fun alloc/0,success)).

server_render_states_test() ->
 Now=erlang:system_time(millisecond),Base=(pos(i(2,wooden_fence,20)))#{edge=>{h,10,10}},
 S=#{type=>wooden_fence,progress=>0,required=>10,quality=>80.0,damage=>0},
 [Frame]=yonder_expansion:render(Base#{construction=>S},Now),?assertEqual(boundary_frame,element(1,Frame)),
 ?assertEqual(-2.0,element(4,Frame)),
 [Partial]=yonder_expansion:render(Base#{construction=>S#{progress=>3}},Now),
 [Full]=yonder_expansion:render(Base#{construction=>S#{progress=>10}},Now),?assert(element(6,Partial)<element(6,Full)),
 [Open]=yonder_expansion:render(Base#{construction=>S#{progress=>10,open=>true}},Now),?assert(element(8,Open)>element(8,Full)),
 [Hurt]=yonder_expansion:render(Base#{construction=>S#{progress=>10,damage=>80}},Now),?assert(element(10,Hurt)<element(10,Full)),
 Fire=(pos(i(3,campfire,20)))#{lit=>true},?assertEqual(2,length(yonder_expansion:render(Fire,Now))).

decayed_tool_invalidates_construction_test() ->
 Now=erlang:system_time(millisecond),Mallet=(i(2,mallet,1.1))#{damage=>100},
 ?assertMatch({error,_},yonder_expansion:plan(world([]),p([Mallet,i(3,plank,20),i(4,small_nail,0.2)]),600,{edge,h,10,10},Now,fun alloc/0,success)).

failed_forging_wears_workstation_test() ->
 Now=erlang:system_time(millisecond),Metal=yonder_metal:stamp(i(2,metal,1),1200.0,Now),Anvil=pos(i(3,small_anvil,1)),
 {ok,Plan}=yonder_expansion:plan(world([Anvil]),p([Metal]),action(small_nail),{item,maps:get(id,Anvil)},Now,fun alloc/0,fail),
 [{put,Worn}]=maps:get(ground,Plan),?assert(yonder_item:damage(Worn)>yonder_item:damage(Anvil)).

mind_awarded_for_crafting_not_preview_test() ->
 Knife=i(2,crude_knife,0.15),Stick=i(3,stick,0.3),P=p([Knife,Stick]),
 A=action(fire_drill),T={inv,maps:get(id,Stick)},Now=erlang:system_time(millisecond),
 Mind=fun(Plan)->maps:get(mind,maps:get(skills,maps:get(player,Plan))) end,
 {ok,Preview}=yonder_expansion:plan(world([]),P,A,T,Now,fun alloc/0,validate),
 {ok,Success}=yonder_expansion:plan(world([]),P,A,T,Now,fun alloc/0,success),
 {ok,Failure}=yonder_expansion:plan(world([]),P,A,T,Now,fun alloc/0,fail),
 ?assertEqual(1.0,Mind(Preview)),?assert(Mind(Success)>1.0),
 ?assertEqual(Mind(Success),Mind(Failure)).

construction_trains_mind_at_trade_cap_test() ->
 P0=p([i(2,mallet,1.1),i(3,plank,20),i(4,small_nail,0.2)]),
 P=P0#{skills=>(maps:get(skills,P0))#{carpentry=>100.0}},
 {ok,Plan}=yonder_expansion:plan(world([]),P,600,{edge,h,10,10},1000,fun alloc/0,success),
 ?assert(maps:get(mind,maps:get(skills,maps:get(player,Plan)))>1.0).

clay_requires_own_ground_material_test() ->
    P=p([i(2,shovel,1.2)]), W=world([]), T={tile,10,10},
    ?assertNot(lists:keymember(430,1,yonder_expansion:actions(W,P,T))),
    ?assertMatch({error,_},yonder_expansion:plan(W,P,430,T,1000,fun alloc/0,success)),
    Clay=W#{corners=>maps:map(fun(_,{H,_,R})->{H,clay,R} end,maps:get(corners,W))},
    ?assert(lists:keymember(430,1,yonder_expansion:actions(Clay,P,T))),
    {ok,Plan}=yonder_expansion:plan(Clay,P,430,T,1000,fun alloc/0,success),
    ?assertEqual(clay,maps:get(type,lists:last(maps:get(inventory,maps:get(player,Plan))))).

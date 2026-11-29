-module(yonder_alloy_tests).
-include_lib("eunit/include/eunit.hrl").
item(Id,T,W)->(yonder_item:new(Id,T,80.0,W))#{last_decay_ms=>1000,loaded_at=>1000,batch_skill=>100.0,batch_seed=>1234}.
metal(Id,M,W)->(item(Id,metal,W))#{material=>M}.
fire(Type,T,Cs)->(item(100,Type,20.0))#{lit=>true,heat_tick=>1000,temperature=>T,fuel_ms=>900000,contents=>Cs}.
contents(F,At)->yonder_item:contents(yonder_expansion:evolve(F,At)).
mass(Cs,M)->lists:sum([yonder_item:weight(I)||I<-Cs,maps:get(type,I)=:=metal,yonder_item:material(I)=:=M]).
near(A,B)->?assert(abs(A-B)<0.0000001).

bronze_is_automatic_with_excess_test()->
 Cs=contents(fire(campfire,1100.0,[metal(1,copper,1.8),metal(2,tin,0.1)]),61000),
 near(1.0,mass(Cs,bronze)),near(0.9,mass(Cs,copper)),near(0.0,mass(Cs,tin)),
 ?assertEqual(2,length(lists:usort([maps:get(id,I)||I<-Cs]))).

cold_or_incomplete_melts_do_not_alloy_test()->
 Cs=[metal(1,copper,0.9),metal(2,tin,0.1)],
 ?assertEqual(Cs,yonder_alloy:react(Cs,1000.0,61000)),
 ?assertEqual([hd(Cs)],yonder_alloy:react([hd(Cs)],1600.0,61000)),
 ?assertEqual(Cs,yonder_alloy:react(Cs,1600.0,1000)).

multiple_stacks_and_quality_test()->
 Cs=[(metal(1,copper,0.4))#{quality=>50.0},(metal(2,copper,0.5))#{quality=>50.0},metal(3,tin,0.2)],
 Out=yonder_alloy:react(Cs,1100.0,61000),near(1.0,mass(Out,bronze)),near(0.1,mass(Out,tin)),
 [Bronze]=[I||I<-Out,yonder_item:material(I)=:=bronze],near(53.0,maps:get(quality,Bronze)),
 ?assertEqual(2,length(lists:usort([maps:get(id,I)||I<-Out]))).

steel_uses_charcoal_in_same_melt_test()->
 Cs=contents(fire(furnace,20.0,[metal(1,iron,1.0),item(2,charcoal,0.1)]),901000),
 near(1.0,mass(Cs,steel)),near(0.0,mass(Cs,iron)),
 ?assertEqual([], [I||I<-Cs,maps:get(type,I)=:=charcoal]),
 Camp=contents(fire(campfire,20.0,[metal(1,iron,1.0),item(2,charcoal,0.1)]),901000),
 near(0.0,mass(Camp,steel)),near(1.0,mass(Camp,iron)).

ore_to_alloy_in_each_hot_source_test()->
 lists:foreach(fun(Source)->
  Cs=contents(fire(Source,1100.0,[item(1,copper_ore,18.0),item(2,tin_ore,2.0)]),301000),
  ?assert(mass(Cs,bronze)>0.0),?assert(mass(Cs,bronze)=<1.0)
 end,[campfire,furnace,brick_oven]).

all_ores_smelt_without_menu_actions_test()->
 lists:foreach(fun({Ore,Mat})->
  Cs=contents(fire(furnace,1400.0,[item(1,Ore,20.0)]),301000),
  ?assert(mass(Cs,Mat)>0.0),?assert(mass(Cs,Mat)=<1.0)
 end,[{iron_ore,iron},{copper_ore,copper},{tin_ore,tin},{silver_ore,silver},{gold_ore,gold},{lead_ore,lead}]).

crucibles_keep_batches_separate_test()->
 A=(item(10,crucible,2.0))#{contents=>[metal(1,copper,0.9)]},
 B=(item(11,crucible,2.0))#{contents=>[metal(2,tin,0.1)]},
 Cs=contents(fire(furnace,1200.0,[A,B,metal(3,tin,0.1)]),61000),
 [CA,CB,_]=Cs,near(0.9,mass(yonder_item:contents(CA),copper)),near(0.1,mass(yonder_item:contents(CB),tin)),
 near(0.0,mass(Cs,bronze)),
 Full=A#{contents=>[metal(1,copper,0.9),metal(2,tin,0.1)]},
 [Done]=contents(fire(furnace,1200.0,[Full]),61000),near(1.0,mass(yonder_item:contents(Done),bronze)),
 ?assertEqual(0,yonder_item:damage(Done)),
 ?assert(yonder_metal:temperature(hd(yonder_item:contents(Done)),61000)>=1200.0).

ore_alloy_replay_and_cooling_test()->
 A=(item(10,crucible,2.0))#{contents=>[item(1,copper_ore,18.0),item(2,tin_ore,2.0)]},
 F=fire(furnace,20.0,[A,item(3,iron_ore,20.0),item(4,charcoal,0.1)]),
 Once=yonder_expansion:evolve(F,1501000),
 Steps=lists:foldl(fun(T,I)->yonder_expansion:evolve(binary_to_term(term_to_binary(I)),T) end,F,lists:seq(11000,1501000,10000)),
 Summary=fun Rec(I)->{maps:with([id,type,material,weight,quality,batch_attempt],I),[Rec(C)||C<-yonder_item:contents(I)]} end,
 ?assertEqual(Summary(Once),Summary(Steps)),
 ?assertEqual(Once,yonder_expansion:evolve(Once,1501000)),
 [Crucible|_]=yonder_item:contents(Once),near(20.0,yonder_metal:temperature(hd(yonder_item:contents(Crucible)),1501000)),
 ?assert(mass(yonder_item:contents(Crucible),bronze)>0.0),?assert(mass(yonder_item:contents(Once),steel)>0.0).

removed_crucible_cools_contents_test()->
 C=(item(10,crucible,2.0))#{contents=>[metal(1,copper,0.9)]},
 [Hot]=contents(fire(furnace,1200.0,[C]),61000),
 {ok,Cool}=yonder_item:settle(Hot,661000),
 near(20.0,yonder_metal:temperature(hd(yonder_item:contents(Cool)),661000)),
 ?assertEqual(0,yonder_item:damage(Cool)).

retired_actions_are_rejected_test()->
 F=(fire(campfire,1200.0,[]))#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5},
 P=yonder_player:new(<<"smelter">>,{10.5,10.5}),W=#{width=>32,height=>32,items=>#{100=>F}},
 lists:foreach(fun(A)->
  ?assertNot(lists:keymember(A,1,yonder_expansion:actions(W,P,{item,100}))),
  ?assertMatch({error,_},yonder_expansion:plan(W,P,A,{item,100},1000,fun()->999 end,success))
 end,[434,435]).

crucible_storage_round_trip_test()->
 P=(yonder_player:new(<<"smelter">>,{10.5,10.5}))#{inventory=>[item(10,crucible,2.0),item(1,copper_ore,18.0),item(2,tin_ore,2.0)]},
 F=(fire(furnace,1200.0,[]))#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5},W=#{width=>32,height=>32,items=>#{100=>F}},
 {ok,B1}=yonder_container:store(W,P,10,1,1000),
 {ok,B2}=yonder_container:store(W,maps:get(player,B1),10,2,1000),
 {ok,B3}=yonder_container:store(W,maps:get(player,B2),100,10,1000),
 [{put,Loaded}]=maps:get(ground,B3),
 [C]=yonder_item:contents(Loaded),?assertEqual(2,length(yonder_item:contents(C))),
 ?assert(lists:all(fun(I)->maps:get(loaded_at,I)=:=1000 end,yonder_item:contents(C))),
 {ok,Take}=yonder_transfer:take_stored(W#{items=>#{100=>Loaded}},maps:get(player,B3),Loaded,10),
 ?assertMatch({ok,#{contents:=[_,_]}},yonder_player:item_by_id(maps:get(player,Take),10)).

crucible_rejects_wrong_contents_and_overfill_test()->
 C=(item(10,crucible,2.0))#{contents=>[item(1,iron_ore,20.0)]},
 P=(yonder_player:new(<<"smelter">>,{10.5,10.5}))#{inventory=>[C,item(2,metal,0.1),item(3,log,1.0)]},
 ?assertEqual({error,<<"A crucible holds at most 20 kg">>},yonder_container:store(#{},P,10,2,1000)),
 ?assertEqual({error,<<"Crucibles hold only ore, metal and charcoal">>},yonder_container:store(#{},P,10,3,1000)).

steel_ore_in_preheated_furnace_test()->
 Cs=contents(fire(furnace,1600.0,[item(1,iron_ore,20.0),item(2,charcoal,0.1)]),301000),
 ?assert(mass(Cs,steel)>0.0).

legacy_ingots_and_minimal_batches_test()->
 Cs=[maps:remove(loaded_at,metal(1,copper,0.9)),maps:remove(loaded_at,metal(2,tin,0.1))],
 near(1.0,mass(contents(fire(furnace,1200.0,Cs),61000),bronze)),
 Tiny=[metal(1,copper,0.000009),metal(2,tin,0.000001)],
 Out=contents(fire(furnace,1200.0,Tiny),61000),
 near(0.00001,mass(Out,bronze)),?assertEqual(1,length(Out)).


novice_can_smelt_small_foraged_iron_in_campfire_test() ->
 Ores=[(item(N,iron_ore,W))#{quality=>1.0,batch_skill=>1.0}||{N,W}<-[{1,0.5},{2,2.0}]],
 F=fire(campfire,1300.0,Ores),
 Cold=contents(F,60999),?assertEqual([iron_ore,iron_ore],[maps:get(type,I)||I<-Cold]),
 Done=yonder_expansion:evolve(F,61000),
 ?assertEqual([metal,metal],[maps:get(type,I)||I<-yonder_item:contents(Done)]),
 near(0.125,mass(yonder_item:contents(Done),iron)),
 Steps=lists:foldl(fun(T,I)->yonder_expansion:evolve(I,T) end,F,lists:seq(2000,61000,1000)),
 ?assertEqual(yonder_item:contents(Done),yonder_item:contents(Steps)),
 ?assertEqual(Done,yonder_expansion:evolve(Done,61000)),
 Below=contents(fire(campfire,20.0,Ores),61000),
 ?assertEqual([iron_ore,iron_ore],[maps:get(type,I)||I<-Below]).

-module(yonder_vessel_tests).
-include_lib("eunit/include/eunit.hrl").

ship(T)->yonder_vessel:new(1,T,{100.0,100.0},0.0,erlang:system_time(millisecond)).
player(Items)->P=yonder_player:new(<<"shipwright">>,{25.0,25.0}),
    P#{id=>2,entity_id=>2,inventory=>Items,selected=>0}.
item(Id,T,Kg)->yonder_item:new(Id,T,90.0,Kg).
paired_planking_test()->
    I=ship(rowboat),V=maps:get(vessel,I),N=I#{vessel=>V#{remaining=>[{planking,100}]}},
    P=player([item(10,mallet,1.1),item(11,plank,20.0),item(12,large_nail,1.0)]),
    {After,Built}=yonder_vessel_actions:contribute(P,N,success),
    {ok,Plank}=yonder_player:item_by_id(After,11),{ok,Nails}=yonder_player:item_by_id(After,12),
    ?assertEqual(18.0,yonder_item:weight(Plank)),?assertEqual(0.9,yonder_item:weight(Nails)),
    ?assertEqual({planking,99},yonder_vessel:next_requirement(Built)).
missing_nails_no_spend_test()->
    I=ship(rowboat),V=maps:get(vessel,I),N=I#{vessel=>V#{remaining=>[{planking,100}]}},
    P=player([item(10,mallet,1.1),item(11,plank,20.0),item(12,large_nail,0.05)]),
    ?assertThrow({expansion,_},yonder_vessel_actions:contribute(P,N,success)),
    {ok,Plank}=yonder_player:item_by_id(P,11),?assertEqual(20.0,yonder_item:weight(Plank)).
one_rib_test()->
    I=ship(rowboat),P=player([item(10,mallet,1.1),item(11,hull_rib,12.0)]),
    {After,N}=yonder_vessel_actions:contribute(P,I,success),
    {ok,Ribs}=yonder_player:item_by_id(After,11),?assertEqual(8.0,yonder_item:weight(Ribs)),
    ?assertEqual({hull_rib,9},yonder_vessel:next_requirement(N)).
failure_keeps_material_weight_test()->
    I=ship(rowboat),P=player([item(10,mallet,1.1),item(11,hull_rib,12.0)]),
    {After,N}=yonder_vessel_actions:contribute(P,I,fail),
    ?assertEqual(I,N),{ok,Ribs}=yonder_player:item_by_id(After,11),
    ?assertEqual(12.0,yonder_item:weight(Ribs)),?assertEqual(1,yonder_item:damage(Ribs)).
transform_roundtrip_test()->
    I=ship(galleon),V=maps:get(vessel,I),N=I#{vessel=>V#{yaw=>1.37}},
    {X,Y}=yonder_vessel:local_to_world(N,2.0,-3.0),{A,B}=yonder_vessel:world_to_local(N,X,Y),
    ?assert(abs(A-2.0)<1.0e-9),?assert(abs(B+3.0)<1.0e-9).
wind_and_tacking_test()->
    ?assertEqual(0.0,yonder_vessel:sail_factor(caravel,0.0)),
    ?assert(yonder_vessel:sail_factor(caravel,0.9)>0.0),
    ?assertEqual(0.0,yonder_vessel:sail_factor(carrack,0.9)),
    ?assertEqual(#{x=>1.0,y=>0.0},yonder_vessel:wind(#{systems=>[]},0.0,0.0)).
shoal_inside_hull_test()->
    I=ship(galleon),
    ?assertNot(yonder_vessel:sweep(I,I,fun(X,Y,_)->abs(X-100)>0.1 orelse abs(Y-100)>0.1 end)).
rotating_bow_collision_test()->
    I=ship(galleon),V=maps:get(vessel,I),N=I#{vessel=>V#{yaw=>0.1}},
    ?assertNot(yonder_vessel:sweep(I,N,fun(X,_,_)->X<105.0 end)).
hold_budget_test()->
    ?assertEqual([60,60,60,60,60,60],yonder_vessel:hold_capacities(carrack)),
    ?assertEqual([20],yonder_vessel:hold_capacities(rowboat)).
disabled_hull_survives_test()->
    I=ship(galleon),{ok,N}=yonder_item:apply_damage(I,100),
    ?assertEqual(100,yonder_item:damage(N)),?assertNot(yonder_vessel:ready(N)),
    ?assertMatch({ok,_},yonder_item:settle(N,erlang:system_time(millisecond)+10000000)).
deck_geometry_test()->
    I=ship(caravel),?assertEqual(outside,yonder_vessel:deck_height(I,3.0,0.0)),
    ?assertEqual({ok,1.85},yonder_vessel:deck_height(I,0.0,0.0)),
    ?assertEqual({ok,3.2},yonder_vessel:deck_height(I,0.0,-6.8)).

all_ship_material_totals_test()->
    lists:foreach(fun({T,Planks,Ribs,Masts,Sails,Rope})->
        R=yonder_vessel:requirements(T),
        ?assertEqual(Planks,proplists:get_value(planking,R)),
        ?assertEqual(Ribs,proplists:get_value(hull_rib,R)),
        ?assertEqual(Masts,proplists:get_value(mast,R,0)),
        ?assertEqual(Sails,proplists:get_value(sail,R,0)),
        ?assertEqual(Rope,proplists:get_value(rope,R)*0.5)
    end,[{rowboat,100,10,0,0,5.0},{small_sailing_boat,250,20,1,1,15.0},
         {caravel,600,40,2,3,40.0},{carrack,1000,70,3,6,100.0},{galleon,1400,100,4,8,120.0}]).

cargo_capacity_and_identity_test()->
    I=ship(rowboat),V=maps:get(vessel,I),
    H=(item(30,ship_hold,1.0))#{contents=>[],fixed=>true,hold_capacity=>20,ship_id=>1},
    N=I#{vessel=>V#{launched=>true,holds=>[30]},contents=>[H]},
    P=player([item(10,plank,2.0)]),W=#{items=>#{1=>N}},
    Plan=yonder_vessel_cargo:load(W,P,N,H),[{put,Loaded}]=maps:get(ground,Plan),
    ?assertEqual([],maps:get(inventory,maps:get(player,Plan))),
    ?assertEqual(2.0,yonder_vessel:cargo_weight(Loaded)),
    {ok,Take}=yonder_vessel_cargo:take(W#{items=>#{1=>Loaded}},maps:get(player,Plan),30,10),
    ?assertMatch([#{id:=10}],maps:get(inventory,maps:get(player,Take))),
    ?assertThrow({expansion,_},yonder_vessel_cargo:load(W,player([item(11,rock,251.0)]),N,H)),
    ?assertThrow({expansion,_},yonder_vessel_cargo:load(W,player([item(11,chest,1.0)]),N,H)),
    Full=H#{contents=>[item(K,rock,1.0)||K<-lists:seq(40,59)]},
    ?assertThrow({expansion,_},yonder_vessel_cargo:load(W,P,N#{contents=>[Full]},Full)).

fully_loaded_checkpoint_is_root_only_test()->
    Id=yonder_identity:entity(item,1),I0=(ship(carrack))#{id=>Id},V=maps:get(vessel,I0),
    Holds=[(item(yonder_identity:entity(item,K),ship_hold,1.0))#{contents=>
        [item(yonder_identity:entity(item,K*100+N),rock,1.0)||N<-lists:seq(1,60)]}||K<-lists:seq(2,7)],
    I=I0#{contents=>Holds,vessel=>V#{launched=>true}},
    Row=#{id=>Id,kind=>item,container_id=>null,payload=>yonder_transfer_pg:item_payload(I),
        revision=>1,owner_epoch=>1,deleted=>false,buried=>false,region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0},
    Next=I#{vessel=>V#{launched=>true,x=>101.0}},
    {ok,{mutate,_,_,_,_,_,Locks,Writes,_}}=yonder_burial_pg:ground_decay(<<"world">>,1,<<"op">>,crypto:hash(sha256,<<"ship">>),{I,Next},#{Id=>Row}),
    ?assertEqual(1,length(Locks)),?assertEqual(1,length(Writes)).

pregnant_animal_reserves_berth_test()->
    Now=erlang:system_time(millisecond),P=player([]),
    I0=ship(caravel),I=I0#{vessel=>(maps:get(vessel,I0))#{launched=>true}},
    A0=yonder_animal:new(55,horse,{24.0,25.0},Now,1),
    Baby=yonder_animal:new(56,horse,{24.0,25.0},Now+100000,2),
    A=A0#{animal=>(maps:get(animal,A0))#{owner=>2,pregnancy=>#{due=>Now+100000,child=>Baby}}},
    Corners=maps:from_list([{{X,Y},{case X=<24 of true->0;false->-100 end,dirt,-110}}||X<-lists:seq(0,50),Y<-lists:seq(0,50)]),
    W=#{width=>50,height=>50,corners=>Corners,walls=>#{},items=>#{1=>I,55=>A}},
    Plan=yonder_vessel_animals:load(W,P,A,Now),
    [{put,N},{delete,55}]=maps:get(ground,Plan),
    V=maps:get(vessel,N),Member=maps:get(55,maps:get(animals,V)),
    ?assertEqual(1,length(maps:get(reserved,Member))),
    ?assertEqual(yonder_item:weight(A)+yonder_item:weight(Baby),maps:get(animal_kg,V)),
    B=A0#{id=>57,animal=>(maps:get(animal,A0))#{owner=>2}},
    ?assertThrow({expansion,_},yonder_vessel_animals:load(W#{items=>#{1=>N,57=>B}},P,B,Now)),
    ?assertThrow({expansion,_},yonder_vessel_animals:load(W,P#{entity_id=>999},A,Now)),
    [Attached]=yonder_item:contents(N),
    Out=yonder_vessel_animals:unload(W#{items=>#{1=>N}},P,Attached,Now),
    [{put,Empty},{put,OnShore}]=maps:get(ground,Out),
    ?assertEqual(#{},maps:get(animals,maps:get(vessel,Empty))),
    ?assertNot(maps:is_key(ship_id,OnShore)),
    ?assertEqual(55,maps:get(id,OnShore)).

full_deck_still_admits_death_test()->
    Base=ship(galleon),V=maps:get(vessel,Base),Pose=#{x=>0.0,y=>0.0,z=>2.0,slot=>0,rowing=>false},
    P=(player([item(88,plank,2.0)]))#{ship_id=>1,ship_local=>Pose,yaw=>0.0},
    Loose=maps:from_list([{100+N,Pose#{slot=>N,death=>false}}||N<-lists:seq(0,59)]),
    I=Base#{vessel=>V#{launched=>true,passengers=>#{maps:get(id,P)=>Pose},loose=>Loose}},
    W=#{items=>#{1=>I}},
    ?assertMatch({error,_},yonder_vessel_deck:drop(W,P,item(88,plank,2.0))),
    D=yonder_death:plan(P,999,{25,25,0.0,0.0},{20.0,20.0},10000,10000),
    {Plan,After,Corpse}=yonder_vessel_deck:death(W,P,D),
    ?assertEqual(1,maps:get(ship_id,Corpse)),
    ?assertNot(maps:is_key(ship_id,After)),
    {_,Next}=maps:get(vessel_death,Plan),
    ?assertEqual(61,map_size(maps:get(loose,maps:get(vessel,Next)))),
    ?assertEqual(0,map_size(maps:get(passengers,maps:get(vessel,Next)))).

vessel_protocol_roundtrip_test()->
    I=ship(galleon),
    {ok,[{vessel_state,Decoded}],<<>>}=yonder_proto:decode_frames(yonder_proto:encode({vessel_state,I})),
    ?assertEqual(191,maps:get(type,Decoded)),
    ?assertEqual(8000.0,maps:get(capacity_kg,Decoded)),
    ?assertEqual(24,maps:get(people,Decoded)).

paired_repair_restores_disabled_hull_test()->
    Base=ship(rowboat),V=maps:get(vessel,Base),
    I=Base#{damage=>100,vessel=>V#{launched=>true,remaining=>[]}},
    P=player([item(10,mallet,1.1),item(11,plank,2.0),item(12,large_nail,0.1)]),
    {ok,Plan}=yonder_vessel_actions:plan(#{items=>#{1=>I}},P,807,{item,1},erlang:system_time(millisecond),fun()->99 end,success),
    [{put,Repaired}]=maps:get(ground,Plan),After=maps:get(player,Plan),
    ?assertEqual(99,yonder_item:damage(Repaired)),?assert(yonder_vessel:ready(Repaired)),
    ?assertEqual(none,yonder_player:item_by_id(After,11)),
    ?assertEqual(none,yonder_player:item_by_id(After,12)),
    {ok,Failed}=yonder_vessel_actions:plan(#{items=>#{1=>I}},P,807,{item,1},erlang:system_time(millisecond),fun()->99 end,fail),
    [{put,Unrepaired}]=maps:get(ground,Failed),?assertEqual(100,yonder_item:damage(Unrepaired)).

rowing_exhaustion_second_rower_and_cargo_test()->
    Base=ship(rowboat),V=maps:get(vessel,Base),
    I=Base#{vessel=>V#{launched=>true,remaining=>[],anchored=>false,helm=>2,throttle=>1.0}},
    Clear=fun(_,_,_)->true end,Wind=#{x=>1.0,y=>0.0},
    Run=fun(Ship,Rowers)->lists:foldl(fun(_,A)->yonder_vessel:step(A,#{rowers=>Rowers},Wind,0.1,Clear) end,Ship,lists:seq(1,100)) end,
    Exhausted=Run(I,0),Solo=Run(I,1),Pair=Run(I,2),
    Loaded=Run(I#{vessel=>(maps:get(vessel,I))#{cargo_kg=>250.0}},2),
    Speed=fun(Ship)->maps:get(speed,maps:get(vessel,Ship)) end,
    ?assertEqual(0.0,Speed(Exhausted)),?assert(Speed(Pair)>Speed(Solo)),
    ?assert(Speed(Loaded)<Speed(Pair)),?assert(Speed(Pair)=<3.0).

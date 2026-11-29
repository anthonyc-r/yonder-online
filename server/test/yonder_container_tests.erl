-module(yonder_container_tests).
-include_lib("eunit/include/eunit.hrl").

item(Id,T)->yonder_item:new(Id,T,70.0).
ground(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
world(Is)->#{width=>32,height=>32,items=>maps:from_list([{maps:get(id,I),I}||I<-Is])}.
player(Is)->(yonder_player:new(<<"storage">>,{10.5,10.5}))#{inventory=>Is,selected=>none}.

drag_identity_and_round_trip_test()->
    C=ground(item(1,chest)),I=item(2,rock),Other=item(3,stick),
    P=(player([Other,I]))#{selected=>0},
    {ok,Plan}=yonder_container:store(world([C]),P,1,2,1000),
    After=maps:get(player,Plan),[{put,Loaded}]=maps:get(ground,Plan),
    ?assertEqual([Other],maps:get(inventory,After)),
    ?assertEqual([I],yonder_item:contents(Loaded)),
    ?assertEqual(P,maps:get(before,Plan)),
    ?assertEqual([{1,C}],maps:get(expected_ground,Plan)),
    {ok,Take}=yonder_transfer:take_stored(world([Loaded]),After,Loaded,2),
    ?assertEqual([Other,I],maps:get(inventory,maps:get(player,Take))).

carried_container_test()->
    C=item(1,chest),I=item(2,rock),P=player([C,I]),
    {ok,Plan}=yonder_container:store(world([]),P,1,2,1000),
    [Loaded]=maps:get(inventory,maps:get(player,Plan)),
    ?assertEqual([I],yonder_item:contents(Loaded)),
    ?assertEqual([],maps:get(ground,Plan)),
    ?assertMatch({error,_},yonder_container:store(world([]),P,1,1,1000)).

missing_remote_and_nested_test()->
    C=ground(item(1,chest)),P=player([item(2,barrel)]),
    ?assertMatch({error,_},yonder_container:store(world([C]),P,1,99,1000)),
    ?assertEqual({error,<<"Containers cannot be nested">>},yonder_container:store(world([C]),P,1,2,1000)),
    ?assertMatch({error,_},yonder_container:store(world([C]),P#{x=>30.0},1,2,1000)).

settlement_coins_test()->
    C=ground(item(1,settlement_marker)),Coins=(item(2,silver_coin))#{coins=>5},
    {ok,Plan}=yonder_container:store(world([C]),player([Coins]),1,2,1234),
    [{put,Loaded}]=maps:get(ground,Plan),[Stored]=yonder_item:contents(Loaded),
    ?assertEqual(1234,maps:get(upkeep_deposited_at,Stored)),
    ?assertMatch({error,_},yonder_container:store(world([C]),player([item(2,rock)]),1,2,1234)),
    ?assertMatch({error,_},yonder_container:store(world([C]),player([Coins#{fund=>tax}]),1,2,1234)).

no_selected_storage_action_test()->
    P=(player([item(2,rock)]))#{selected=>0},
    lists:foreach(fun(T)->C=ground(item(1,T)),W=world([C]),
        ?assertNot(lists:keymember(401,1,yonder_expansion:actions(W,P,{item,1}))),
        ?assertMatch({error,_},yonder_expansion:plan(W,P,401,{item,1},1000,fun()->99 end,success))
    end,[campfire,furnace,brick_oven,chest,barrel,cupboard,bookcase,settlement_marker]).

container_wire_test()->
    lists:foreach(fun(Op)->Cmd={container_command,Op,123,456},
        ?assert(yonder_proto:durable_command(Cmd)),
        ?assertMatch({ok,[{command,_,_,Cmd}],<<>>},yonder_proto:decode_frames(yonder_proto:encode_client(Cmd)))
    end,[1,2]),
    Close={container_command,0,123,0},
    ?assertNot(yonder_proto:durable_command(Close)),
    ?assertEqual({ok,[Close],<<>>},yonder_proto:decode_frames(yonder_proto:encode_client(Close))).

deck_fire_storage_uses_cooking_rules_test()->
    Now=erlang:system_time(millisecond),
    Base=yonder_vessel:new(9,caravel,{42.0,42.0},0.0,Now),V=maps:get(vessel,Base),
    Local=#{x=>1.0,y=>0.0,z=>1.85,slot=>0,death=>false},
    Fire=(item(1,campfire))#{ship_id=>9,ship_local=>Local,lit=>true,heat_tick=>Now-60000,fuel_ms=>180000},
    Ship=Base#{vessel=>V#{launched=>true,remaining=>[],loose=>#{1=>Local}},contents=>[Fire]},
    Food=item(2,raw_meat),P=(player([Food]))#{ship_id=>9,ship_local=>Local},
    {ok,Plan}=yonder_container:store(world([Ship]),P,1,2,Now),
    [{put,Loaded}]=maps:get(ground,Plan),{ok,Hot}=yonder_item:content_by_id(Loaded,1),
    [Stored]=yonder_item:contents(Hot),
    ?assertEqual(Now,maps:get(loaded_at,Stored)),?assertEqual(Now,maps:get(burn_at,Stored)),
    ?assertEqual(120000,maps:get(fuel_ms,Hot)),
    ?assertEqual([{9,Ship}],maps:get(expected_ground,Plan)),
    ?assertEqual([],maps:get(inventory,maps:get(player,Plan))),
    ?assert(maps:get(heat_due,maps:get(vessel,Loaded))>Now),
    %% Full crucibles are valid fire contents, but other loaded containers are not.
    Crucible=(item(3,crucible))#{contents=>[item(4,charcoal)]},
    ?assertMatch({ok,_},yonder_container:store(world([Ship]),player([Crucible]),1,3,Now)),
    FullChest=(item(5,chest))#{contents=>[Food]},
    ?assertMatch({error,_},yonder_container:store(world([Ship]),player([FullChest]),1,5,Now)),
    Heavy=Food#{weight=>3001.0},
    ?assertEqual({error,<<"The ship cannot carry that much weight">>},
        yonder_container:store(world([Ship]),player([Heavy]),1,2,Now)).

deck_container_restrictions_and_heat_tick_test()->
    Now=erlang:system_time(millisecond),
    Base=yonder_vessel:new(9,caravel,{42.0,42.0},0.0,Now),V=maps:get(vessel,Base),
    Local=#{x=>1.0,y=>0.0,z=>1.85,slot=>0,death=>false},
    Chest=(item(1,chest))#{ship_id=>9,ship_local=>Local},
    Ship=Base#{vessel=>V#{launched=>true,remaining=>[],loose=>#{1=>Local}},contents=>[Chest]},
    ?assertEqual({error,<<"Containers cannot be nested">>},
        yonder_container:store(world([Ship]),player([item(2,barrel)]),1,2,Now)),
    %% Several children ensure the rotating ordinary-cargo index cannot starve heat.
    Fire=(item(2,campfire))#{ship_id=>9,ship_local=>Local#{slot=>1},lit=>true,heat_tick=>Now,fuel_ms=>600000},
    Fire2=Fire#{id=>3,ship_local=>Local#{slot=>2}},
    Burning=yonder_vessel_cargo:refresh(Ship#{contents=>[Chest,Fire,Fire2]}),
    ?assertEqual(Now+30000,maps:get(heat_due,maps:get(vessel,Burning))),
    {ok,Advanced}=yonder_item:settle(Burning,Now+60000),
    lists:foreach(fun(Id)->{ok,F}=yonder_item:content_by_id(Advanced,Id),
        ?assertEqual(540000,maps:get(fuel_ms,F)),?assert(maps:get(temperature,F)>20.0)
    end,[2,3]),
    ?assertEqual(Now+90000,maps:get(heat_due,maps:get(vessel,Advanced))).

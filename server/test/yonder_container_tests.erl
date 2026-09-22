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

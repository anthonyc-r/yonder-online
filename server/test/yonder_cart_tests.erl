-module(yonder_cart_tests).
-include_lib("eunit/include/eunit.hrl").
i(Id,T)->yonder_item:new(Id,T,70.0).
p(Is)->(yonder_player:new(<<"carter">>,{10.5,10.5}))#{id=>1,inventory=>Is,selected=>none}.
ground(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
w(Is)->#{width=>32,height=>32,items=>maps:from_list([{maps:get(id,I),I}||I<-Is])}.

load_pull_stop_test()->
    StoreAt=erlang:system_time(millisecond),Cart=ground(i(10,handcart)),Cargo=(i(11,rock))#{weight=>250.0},P=p([Cargo]),
    {ok,Stored}=yonder_container:store(w([Cart]),P,10,11,StoreAt),
    [{put,Loaded}]=maps:get(ground,Stored),Empty=maps:get(player,Stored),
    {ok,Pull}=yonder_cart:plan(w([Loaded]),Empty,Loaded),
    Pulled=maps:get(player,Pull),[{put,Attached}]=maps:get(ground,Pull),
    ?assertEqual(10,yonder_cart:id(Pulled)),?assertEqual([],maps:get(inventory,Pulled)),
    ?assertEqual(yonder_item:contents(Loaded),yonder_item:contents(Attached)),
    ?assertEqual(0,round(maps:get(kg,yonder_strength:load(yonder_strength:refresh(Pulled))))),
    ?assert(lists:member({5,<<"Stop dragging">>},yonder_context:actions(w([Attached]),Pulled,{item,10}))),
    ?assertMatch({error,_},yonder_transfer:take_ground(w([Attached]),(p([]))#{id=>2},Attached)),
    ?assertMatch({error,<<"Someone is already dragging this cart">>},yonder_cart:plan(w([Attached]),(p([]))#{id=>2},Attached)),
    ?assertMatch({error,_},yonder_cart:plan(w([Cart]),Pulled,Cart#{id=>12})),
    {ok,Stop}=yonder_cart:plan(w([Attached]),Pulled#{y=>11.0},Attached),
    [{put,Stopped}]=maps:get(ground,Stop),?assertEqual(0,yonder_cart:id(maps:get(player,Stop))),
    ?assertNot(maps:is_key(cart_puller,Stopped)),?assertEqual(10.575,maps:get(tile_y,Stopped)+maps:get(oy,Stopped)),
    {ok,Taken}=yonder_transfer:take_stored(w([Stopped]),maps:get(player,Stop),Stopped,11),
    ?assertEqual(250.0,maps:get(kg,yonder_strength:load(yonder_strength:refresh(maps:get(player,Taken))))).

pile_cart_transfer_stays_inventory_transfer_test()->
    Cart=(ground(i(10,handcart)))#{pile_key=>{10,10,0,0}},
    {ok,Plan}=yonder_transfer:take_ground(w([Cart]),p([]),Cart),
    P=maps:get(player,Plan),?assertEqual(0,yonder_cart:id(P)),
    ?assertMatch({ok,#{type:=handcart}},yonder_player:item_by_id(P,10)),
    ?assertNot(maps:is_key(cart_action,Plan)),?assertEqual([{delete,10}],maps:get(ground,Plan)).

capacity_and_access_test()->
    Cart=ground(i(10,handcart)),Stone=(i(11,rock))#{weight=>250.0001},
    ?assertMatch({error,_},yonder_container:store(w([Cart]),p([Stone]),10,11,1000)),
    [?assertNot(yonder_cart:can_store(Cart,i(12,T)))||T<-[water,ink,chest,handcart]],
    ?assertMatch({error,_},yonder_transfer:take_ground(w([Cart]),(p([]))#{x=>30.0},Cart)),
    ?assertMatch({error,_},yonder_equipment:equip(p([Cart]),main_hand,10)),
    Full=Cart#{contents=>[i(N,stick)||N<-lists:seq(100,159)]},
    ?assertMatch({error,<<"Containers hold at most 60 items">>},yonder_container:store(w([Full]),p([i(11,rock)]),10,11,1000)).

motion_test()->
    P=(p([]))#{cart_id=>10,yaw=>0.0},Cart=ground(i(10,handcart)),
    ?assertEqual(0.9,yonder_locomotion:speed_scale(P)),
    ?assertEqual(0,yonder_cart:id(p([Cart]))),
    ?assertEqual({10.5,10.075},yonder_cart:pose(10.5,10.5,0)),
    [begin
        Surface=fun(X,Y)->#{z=>20.05+4*Gx*X+4*Gy*Y,gx=>Gx,gy=>Gy,swimming=>Swim} end,
        Move=fun(Base)->yonder_condition:with_config(fun()->yonder_locomotion:step(Base,0.0,1.0,0.0,0.05,Surface,fun(_,N)->N end) end) end,
        Normal=Move(P#{cart_id=>0}),Dragging=Move(P),
        ?assert(abs(maps:get(y,Dragging)-10.5-0.9*(maps:get(y,Normal)-10.5))<1.0e-7),
        ?assertEqual(yonder_locomotion:mode(Normal),yonder_locomotion:mode(Dragging)),
        Follow=yonder_cart:follow(w([]),Dragging,Cart),
        ?assertEqual(maps:get(y,Dragging)-0.425,maps:get(tile_y,Follow)+maps:get(oy,Follow))
    end||{Gx,Gy,Swim}<-[{0,0,false},{0,-0.5,false},{0,2,false},{0,0,true}]],
    Underground=P#{mine_cell=>99,floor_z=>-20.0},Follow=yonder_cart:follow(w([]),Underground,Cart),
    ?assertEqual(99,maps:get(mine_cell,Follow)),?assertEqual(-20.0,maps:get(floor_z,Follow)),
    ?assertEqual(ok,yonder_cart:can_pull(Underground#{cart_id=>0})),
    ?assertEqual(10,maps:get(cart_id,binary_to_term(yonder_checkpoints:payload(P)))).

simulation_index_only_tracks_claimed_carts_test()->
    Index=yonder_animal_sim:new(),Cart=ground(i(10,handcart)),
    try
        ok=yonder_animal_sim:put(Index,Cart),?assertEqual(0,ets:info(Index,size)),
        ok=yonder_animal_sim:put(Index,Cart#{cart_puller=>1}),?assertEqual(1,ets:info(Index,size)),
        ok=yonder_animal_sim:put(Index,Cart),?assertEqual(0,ets:info(Index,size))
    after ets:delete(Index) end.

live_world_follow_and_release_test()->
    ets:new(yonder_player_replicas,[named_table,public,set]),
    ets:new(yonder_region_routes,[named_table,public,set]),
    Token=make_ref(),ets:insert(yonder_region_routes,{{0,0},self(),Token}),
    try
        Cart=(ground(i(10,handcart)))#{cart_puller=>1,cart_seen_at=>1000},
        P=(p([]))#{owner=>self(),region=>{0,0},token=>Token,cart_id=>10,x=>12.0,mine_cell=>99,floor_z=>-20.0},
        ets:insert(yonder_player_replicas,{1,P}),
        {Cart,Follow}=yonder_cart:sim(w([]),Cart,1100),
        ?assertEqual(12.0,maps:get(tile_x,Follow)+maps:get(ox,Follow)),
        ?assertEqual(99,maps:get(mine_cell,Follow)),
        ets:insert(yonder_player_replicas,{1,P#{cart_id=>0}}),
        {Follow,Released}=yonder_cart:sim(w([]),Follow,1200),?assertNot(maps:is_key(cart_puller,Released)),
        ets:delete(yonder_player_replicas,1),
        ?assertEqual(none,yonder_cart:sim(w([]),Cart,9999)),
        {Cart,Expired}=yonder_cart:sim(w([]),Cart,12000),?assertNot(maps:is_key(cart_puller,Expired))
    after ets:delete(yonder_player_replicas),ets:delete(yonder_region_routes) end.

recipe_and_wire_test()->
    P=(p([i(1,mallet),(i(2,plank))#{weight=>20.0},(i(3,shaft))#{weight=>4.0},
        (i(4,large_nail))#{weight=>0.5},(i(5,rope))#{weight=>0.5},i(6,metal_saw)]))#{selected=>0},
    ?assert(lists:keymember(2030,1,yonder_expansion:actions(w([]),P,{inv,2}))),
    Now=erlang:system_time(millisecond),
    {ok,Started}=yonder_expansion:plan(w([]),P,2030,{inv,2},Now,fun()->100 end,success),
    ?assertEqual(0,yonder_cart:id(maps:get(player,Started))),
    {ok,Made}=yonder_craft_test_support:complete(w([]),{ok,Started},Now,success),
    Out=maps:get(player,Made),?assertEqual(0,yonder_cart:id(Out)),
    ?assertMatch({ok,#{type:=handcart}},yonder_player:item_by_id(Out,100)),
    ?assertEqual(510,yonder_catalogue:type_id(handcart)),
    ?assertEqual(20000,yonder_context:duration_ms(2030,P)),
    ?assertEqual({ok,[yonder_equipment:message(Out)],<<>>},yonder_proto:decode_frames(yonder_proto:encode(yonder_equipment:message(Out)))),
    {ok,Failed}=yonder_expansion:plan(w([]),P,2030,{inv,2},erlang:system_time(millisecond),fun()->100 end,fail),
    ?assertEqual(0,yonder_cart:id(maps:get(player,Failed))),
    ?assertMatch({ok,_},yonder_expansion:plan(w([]),P#{inventory=>maps:get(inventory,P)++[i(20,handcart)]},2030,{inv,2},erlang:system_time(millisecond),fun()->100 end,success)).

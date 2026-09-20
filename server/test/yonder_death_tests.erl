-module(yonder_death_tests).
-include_lib("eunit/include/eunit.hrl").

nested_death_projection_and_epoch_test() ->
    A = yonder_identity:entity(player,1), B = yonder_identity:entity(item,2),
    Child = yonder_item:new(yonder_identity:entity(item,3),rock,40.0), C = yonder_identity:entity(item,4),
    Bag = yonder_item:make_corpse(B,<<"bag">>,[Child],1000),
    P = (yonder_player:new(<<"mortal">>,{300.1,12.1}))#{entity_id=>A,inventory=>[Bag],selected=>0},
    {Plan,After,Corpse} = yonder_death:plan(P,C,{300,12,0.1,0.1},{10.1,10.1},1000,2000),
    Rows = #{A=>row(A,player,null,yonder_transfer_pg:player_payload(P)),
        B=>row(B,item,A,yonder_transfer_pg:item_payload(Bag)),C=>absent},
    {ok,{mutate,_,_,_,_,_,Locks,Changes,_}} = request(Plan,Rows),
    ?assertEqual(3,length(Locks)), ?assertEqual(3,length(Changes)),
    [{put,PR},{put,CR},{put,BR}] = Changes,
    ?assertEqual(2,maps:get(owner_epoch,PR)),
    ?assertEqual(0,maps:get(region_x,PR)),
    ?assertEqual(C,maps:get(container_id,BR)),
    ?assertEqual(1,maps:get(region_x,CR)),
    #{life_state:=Life,inventory_order:=[]} = binary_to_term(maps:get(payload,PR),[safe]),
    ?assertEqual(10.1,maps:get(x,Life)),
    ?assertNot(maps:is_key(last_condition_us,maps:get(condition,Life))),
    #{item:=Body} = binary_to_term(maps:get(payload,CR),[safe]),
    ?assertNot(maps:is_key(death_spawn,Body)),
    ?assertEqual([],maps:get(inventory,After)), ?assertEqual([Bag],yonder_item:contents(Corpse)),
    ?assertEqual({error,{cache_miss,B}},request(Plan,maps:remove(B,Rows))).
request(Plan,Rows) -> yonder_death_pg:request(<<"world">>,1,<<"op">>,crypto:hash(sha256,<<"death">>),Plan,Rows).
row(Id,Kind,Parent,Payload) -> #{id=>Id,kind=>Kind,container_id=>Parent,payload=>Payload,revision=>1,
    owner_epoch=>1,region_x=>1,region_y=>0,chunk_x=>9,chunk_y=>0,payload_version=>1,deleted=>false}.

large_inventory_death_test()->
    A=yonder_identity:entity(player,1),C=yonder_identity:entity(item,1000),
    Items=[yonder_item:new(yonder_identity:entity(item,N),rock,40.0)||N<-lists:seq(2,104)],
    P=(yonder_player:new(<<"mortal">>,{300.1,12.1}))#{entity_id=>A,inventory=>Items,selected=>0},
    {Plan,_,_}=yonder_death:plan(P,C,{300,12,0.1,0.1},{10.1,10.1},1000,2000),
    Rows=maps:merge(#{A=>row(A,player,null,yonder_transfer_pg:player_payload(P)),C=>absent},
        maps:from_list([{maps:get(id,I),row(maps:get(id,I),item,A,yonder_transfer_pg:item_payload(I))}||I<-Items])),
    {ok,Q}=request(Plan,Rows),
    ?assertEqual(105,length(element(7,Q))),?assert(yonder_pg:valid_request(Q)),
    ?assertNot(yonder_pg:valid_request(setelement(9,Q,<<"ordinary mutation">>))).

confirmation_protocol_test() ->
    ?assertEqual({ok,[respawn],<<>>},yonder_proto:decode_frames(yonder_proto:encode_client(respawn))),
    ?assertEqual({ok,[player_died],<<>>},yonder_proto:decode_frames(yonder_proto:encode(player_died))).

waiting_checkpoint_test() ->
    P=(yonder_player:new(<<"waiting">>,{20.1,12.1}))#{awaiting_respawn=>true,pending_death=>true,respawn_confirmed=>true},
    Payload=yonder_transfer_pg:player_snapshot_payload(P),
    {ok,Restored}=yonder_checkpoints:restore(1,#{owner_epoch=>1,revision=>1,payload=>Payload},none),
    ?assertEqual(true,maps:get(awaiting_respawn,Restored)),
    ?assertEqual(true,maps:get(pending_death,Restored)),
    ?assertEqual(false,maps:get(respawn_confirmed,Restored)),
    {_,After,_}=yonder_death:plan(P,123,{20,12,0.1,0.1},{10.1,10.1},1000,2000),
    ?assertNot(maps:is_key(awaiting_respawn,After)),
    ?assertNot(maps:is_key(respawn_confirmed,After)),
    ?assertNot(maps:is_key(pending_death,After)),
    {ok,Alive}=yonder_checkpoints:restore(1,#{owner_epoch=>2,revision=>2,payload=>yonder_transfer_pg:player_snapshot_payload(After)},none),
    ?assertNot(maps:is_key(awaiting_respawn,Alive)).

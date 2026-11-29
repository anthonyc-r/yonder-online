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
    ?assertEqual({ok,[{respawn,body}],<<>>},yonder_proto:decode_frames(yonder_proto:encode_client({respawn,body}))),
    ?assertEqual({error,bad_msg},yonder_proto:decode_frames(<<3:32/little,18:16/little,2:8>>)),
    ?assertEqual({error,bad_msg},yonder_proto:decode_frames(<<2:32/little,18:16/little>>)),
    Died={player_died,3600,true,<<"You fell.">>,<<"Use a rope.">>,<<>>},
    ?assertEqual({ok,[Died],<<>>},yonder_proto:decode_frames(yonder_proto:encode(Died))).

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

beginner_refuge_respawn_never_grants_replacement_items_test()->
    A=yonder_identity:entity(player,1),C=yonder_identity:entity(item,1000),
    Old=yonder_item:new(yonder_identity:entity(item,2),rope,40.0),
    P=(yonder_player:new(<<"beginner">>,{300.1,12.1}))#{entity_id=>A,inventory=>[Old],
        selected=>0,playtime_ms=>86399999},
    {Plan,After,Corpse}=yonder_death:plan(P,C,{300,12,0.1,0.1},{10.1,10.1},1000,2000),
    ?assertEqual([],maps:get(inventory,After)),
    ?assertEqual([Old],yonder_item:contents(Corpse)),
    ?assertEqual(none,maps:get(selected,After)),
    ?assertEqual(86399999,maps:get(playtime_ms,After)),
    Rows=maps:from_list([{A,row(A,player,null,yonder_transfer_pg:player_payload(P))},
        {maps:get(id,Old),row(maps:get(id,Old),item,A,yonder_transfer_pg:item_payload(Old))},
        {C,absent}]),
    {ok,Q={mutate,_,_,_,_,_,Locks,Writes,_}}=yonder_civic_actions:decorate(request(Plan,Rows),Plan),
    ?assert(yonder_pg:valid_request(Q)),
    ?assertEqual(3,length(Locks)),
    ?assertEqual([],[R||{put,#{container_id:=Parent}=R}<-Writes,Parent=:=A]),
    ?assertEqual({error,invalid_death_state},request(Plan#{player=>After#{inventory=>[Old]}},Rows)).

protected_body_respawn_uses_normal_corpse_transaction_test()->
    P=protected_player(),A=maps:get(entity_id,P),C=yonder_identity:entity(item,1000),
    {Plan,After,Corpse}=yonder_death:plan(P,C,{300,12,0.1,0.1},{300.1,12.1},1000,2000),
    ?assertEqual({death,C},maps:get(lifecycle,Plan)),
    ?assertEqual(maps:get(inventory,P),yonder_item:contents(Corpse)),
    ?assertEqual([],maps:get(inventory,After)),?assertEqual(none,maps:get(selected,After)),
    ?assertEqual(none,maps:get(selected_water,After)),
    ?assertEqual(yonder_equipment:empty(),maps:get(equipment,After)),
    ?assertEqual(0.0,yonder_condition:total_damage(maps:get(condition,After))),
    ?assertEqual(yonder_condition:cfg(max_stamina),maps:get(stamina,maps:get(condition,After))),
    [?assertNot(maps:is_key(K,After))||K<-[death_info,death_cause,awaiting_respawn,pending_death,
        respawn_confirmed,respawn_mode,locomotion]],
    Rows=maps:from_list([{A,row(A,player,null,yonder_transfer_pg:player_snapshot_payload(P))},{C,absent}|
        [{maps:get(id,I),row(maps:get(id,I),item,A,yonder_transfer_pg:item_payload(I))}||I<-maps:get(inventory,P)]]),
    {ok,Q={mutate,_,A,_,_,_,Locks,[{put,Next},{put,CR}|Children],Result}}=
        yonder_economy_pg:request(<<"world">>,1,<<"op">>,crypto:hash(sha256,<<"death">>),Plan,Rows,#{}),
    ?assert(yonder_pg:valid_request(Q)),?assertEqual(4,length(Locks)),
    ?assertEqual(2,maps:get(owner_epoch,Next)),
    ?assertMatch(#{action:=death,corpse:=C},binary_to_term(Result,[safe])),
    [?assertEqual(C,maps:get(container_id,R))||{put,R}<-Children],
    [?assertEqual(maps:get(payload,maps:get(maps:get(id,R),Rows)),maps:get(payload,R))||{put,R}<-Children],
    ?assertEqual({error,identity_conflict},request(Plan,Rows#{C=>CR})).

protected_body_respawn_requires_frozen_protection_test()->
    P=protected_player(),C=yonder_identity:entity(item,1000),
    [?assertError(_,yonder_death:plan(Bad,C,{300,12,0.1,0.1},{300.1,12.1},1000,2000))||Bad<-[
        P#{death_info=>#{remaining_ms=>0}},maps:remove(death_info,P),
        P#{awaiting_respawn=>false}]],
    %% Waiting on the dialog does not remove protection frozen at this death.
    {_,After,Corpse}=yonder_death:plan(P#{playtime_ms=>86400001},C,{300,12,0.1,0.1},{300.1,12.1},1000,2000),
    ?assertEqual([],maps:get(inventory,After)),
    ?assertEqual(maps:get(inventory,P),yonder_item:contents(Corpse)).

protected_body_respawn_keeps_mine_floor_test()->
    P=(protected_player())#{mine_cell=>9,floor_z=>-10.0},
    {_,After,Corpse}=yonder_death:plan(P,yonder_identity:entity(item,1000),{300,12,0.1,0.1},{300.1,12.1},1000,2000),
    ?assertEqual([],maps:get(inventory,After)),
    ?assertEqual(9,maps:get(mine_cell,After)),?assertEqual(-10.0,maps:get(floor_z,After)),
    ?assertMatch(#{mine_cell:=9,floor_z:=-10.0},maps:get(life_state,After)),
    ?assertEqual(9,maps:get(mine_cell,Corpse)),
    {_,Spawn,_}=yonder_death:plan(P#{respawn_mode=>spawn},yonder_identity:entity(item,1001),{300,12,0.1,0.1},{10.1,10.1},1000,2000),
    ?assertEqual(0,maps:get(mine_cell,Spawn)),?assertEqual(0.0,maps:get(floor_z,Spawn)).

protected_player()->
    A=yonder_identity:entity(player,1),
    Candle=(yonder_item:new(yonder_identity:entity(item,2),candle,12.0))#{damage=>19.0,fuel_ms=>123456,lit=>false},
    Tool=(yonder_item:new(yonder_identity:entity(item,3),metal_axe,20.0))#{damage=>37.0},
    P=yonder_player:new(<<"protected">>,{300.1,12.1}),
    {dead,C}=yonder_condition:apply_damage(maps:get(condition,P),torso,100.0,#{type=>wound}),
    P#{entity_id=>A,owner_epoch=>1,inventory=>[Candle,Tool],selected=>1,
        equipment=>(yonder_equipment:empty())#{main_hand=>maps:get(id,Tool)},
        condition=>C#{stamina=>0.0},death_info=>#{remaining_ms=>3600000},death_cause=>fall,
        awaiting_respawn=>true,pending_death=>true,respawn_confirmed=>true,respawn_mode=>body,
        locomotion=>#{mode=>falling,fall_origin=>40.0}}.

experienced_respawn_does_not_grant_kit_test()->
    [?assertEqual([],maps:get(inventory,begin
        P=(yonder_player:new(<<"veteran">>))#{playtime_ms=>Duration},
        {_,After,_}=yonder_death:plan(P,123,{0,0,0.0,0.0},{1.0,1.0},1000,2000),After
    end))||Duration<-[86400000,172800000]],
    Session=(yonder_player:new(<<"just-experienced">>))#{playtime_ms=>86399999,playtime_started_ms=>999},
    {_,After,_}=yonder_death:plan(Session,123,{0,0,0.0,0.0},{1.0,1.0},1000,1000000),
    ?assertEqual([],maps:get(inventory,After)),?assertEqual(86400000,maps:get(playtime_ms,After)).

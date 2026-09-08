-module(yonder_transfer_tests).
-include_lib("eunit/include/eunit.hrl").

round_trip_preserves_identity_test() ->
    Child = yonder_item:new(2,stick,40.0),
    Container = yonder_item:make_corpse(1,<<"owner">>,[Child],1000),
    P = (yonder_player:new(<<"owner">>,{10.5,10.5}))#{inventory=>[Container],selected=>0},
    {ok,Drop} = yonder_transfer:drop(P,1,{10,10,0.5,0.5}),
    [{put,Ground}] = maps:get(ground,Drop),
    ?assertEqual([Child],yonder_item:contents(Ground)),
    Empty = maps:get(player,Drop),
    ?assertEqual([],maps:get(inventory,Empty)),
    {ok,Take} = yonder_transfer:take_ground(#{width=>32,height=>32},Empty,Ground),
    ?assertEqual([yonder_item:normalize(Container)],maps:get(inventory,maps:get(player,Take))),
    ?assertEqual([{delete,1}],maps:get(ground,Take)),
    ?assertEqual(P,maps:get(before,Drop)).

container_transfer_and_reach_test() ->
    Child = yonder_item:new(2,stick,40.0),
    C = yonder_item:make_corpse(1,<<"owner">>,[Child],1000),
    P = (yonder_player:new(<<"owner">>,{10.5,10.5}))#{inventory=>[C],selected=>0},
    {ok,Plan} = yonder_transfer:take_carried(P,1,2),
    [AfterC,Taken] = maps:get(inventory,maps:get(player,Plan)),
    ?assertEqual([],yonder_item:contents(AfterC)),
    ?assertEqual(2,maps:get(id,Taken)),
    ?assertEqual([],maps:get(ground,Plan)),
    Ground = C#{tile_x=>30,tile_y=>30,ox=>0.5,oy=>0.5},
    ?assertEqual({error,<<"Too far away">>},yonder_transfer:take_stored(#{width=>32,height=>32},P,Ground,2)),
    Duplicated = P#{inventory=>[C,Child]},
    ?assertEqual({error,<<"Item identity conflict">>},yonder_transfer:take_carried(Duplicated,1,2)).

commit_does_not_rewind_motion_or_replacement_session_test() ->
    P = (yonder_player:new(<<"owner">>,{10.5,10.5}))#{inventory=>[yonder_item:new(1,stick,40.0)],
        selected=>0,id=>1,session=>self()},
    {ok,Plan} = yonder_transfer:drop(P,1,{10,10,0.5,0.5}),
    Current = P#{x=>11.0,yaw=>1.5,condition=>#{stamina=>55.0}},
    {ok,Applied} = yonder_transfer:apply_player(Current,Plan),
    ?assertEqual([],maps:get(inventory,Applied)),
    ?assertEqual(11.0,maps:get(x,Applied)),
    ?assertEqual(1.5,maps:get(yaw,Applied)),
    ?assertEqual(#{stamina=>55.0},maps:get(condition,Applied)),
    ?assertEqual({error,revision_conflict},yonder_transfer:apply_player(Current#{inventory=>[]},Plan)),
    ?assertEqual({error,stale_player},yonder_transfer:apply_player(Current#{id=>2},Plan)),
    ?assertEqual({error,stale_player},yonder_transfer:apply_player(Current#{session=>none},Plan)).

pg_projection_avoids_descendant_writes_test() ->
    Pid = yonder_identity:entity(player,1), Id = yonder_identity:entity(item,2),
    Child = yonder_item:new(yonder_identity:entity(item,3),stick,20.0),
    C = yonder_item:make_corpse(Id,<<"owner">>,[Child],1000),
    P = (yonder_player:new(<<"owner">>,{10.5,10.5}))#{entity_id=>Pid,inventory=>[C],selected=>0},
    PR = row(Pid,player,null,yonder_transfer_pg:player_payload(P)),
    IR = row(Id,item,Pid,yonder_transfer_pg:item_payload(C)),
    {ok,Plan} = yonder_transfer:drop(P,Id,{10,10,0.5,0.5}),
    {ok,{mutate,_,Pid,_,_,_,Expected,Changes,_}} = yonder_transfer_pg:request(
        <<"world">>,1,<<"operation">>,crypto:hash(sha256,<<"drop">>),Plan,#{Pid=>PR,Id=>IR}),
    ?assertEqual([{Pid,1,1},{Id,1,1}],Expected),
    ?assertEqual(2,length(Changes)),
    [{put,_},{put,Moved}] = Changes,
    ?assertEqual(null,maps:get(container_id,Moved)),
    #{item:=Body} = binary_to_term(maps:get(payload,Moved),[safe]),
    ?assertNot(maps:is_key(contents,Body)),
    %% The child does not need to be resident or touched by the transaction.
    ?assertEqual({error,{cache_miss,Id}},yonder_transfer_pg:request(
        <<"world">>,1,<<"operation">>,crypto:hash(sha256,<<"drop">>),Plan,#{Pid=>PR})).

commit_gate_rejects_before_database_admission_test() ->
    Gate = yonder_commits:new(#{bytes=>1}),
    Request = {mutate,<<"world">>,1,<<"op">>,1,crypto:hash(sha256,<<"x">>),[],[],<<>>},
    ?assertEqual({error,busy,Gate},yonder_commits:submit(Gate,Request,#{},self())),
    ?assertEqual({[],Gate},yonder_commits:handle({yonder_db,make_ref(),{ok,<<>>,committed}},Gate)),
    ?assertEqual({error,refresh_not_pending,Gate},yonder_commits:refreshed(make_ref(),Gate)).

row(Id,Kind,Parent,Payload) ->
    #{id=>Id,kind=>Kind,container_id=>Parent,payload=>Payload,revision=>1,owner_epoch=>1,
      region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,payload_version=>1,deleted=>false}.

container_order_and_withdrawal_test() ->
    A=yonder_identity:entity(player,1), C=yonder_identity:entity(item,2),
    One=yonder_item:new(yonder_identity:entity(item,3),rock,40.0),
    Two=yonder_item:new(yonder_identity:entity(item,4),stick,40.0),
    Bag=yonder_item:make_corpse(C,<<"owner">>,[Two,One],1000),
    Payload=yonder_transfer_pg:item_payload(Bag),
    ?assertEqual([Two,One],yonder_transfer_pg:ordered_contents(Payload,[One,Two])),
    ?assertNot(yonder_transfer_pg:item_matches(Payload,Bag#{contents=>[One,Two]})),
    Legacy=term_to_binary(maps:remove(contents_order,binary_to_term(Payload))),
    ?assert(yonder_transfer_pg:item_matches(Legacy,Bag)),
    ?assertEqual([One,Two],yonder_transfer_pg:ordered_contents(Legacy,[One,Two])),
    ?assertError({badmatch,false},yonder_transfer_pg:ordered_contents(Payload,[One])),
    P=(yonder_player:new(<<"owner">>,{10.5,10.5}))#{entity_id=>A,inventory=>[Bag],selected=>0},
    PR=row(A,player,null,yonder_transfer_pg:player_payload(P)),
    CR=row(C,item,A,Payload), I=maps:get(id,One),
    IR=row(I,item,C,yonder_transfer_pg:item_payload(One)),
    {ok,Plan}=yonder_transfer:take_carried(P,C,I),
    {ok,{mutate,_,_,_,_,_,Locks,Changes,_}}=yonder_transfer_pg:request(
        <<"world">>,1,<<"op">>,crypto:hash(sha256,<<"withdraw">>),Plan,#{A=>PR,C=>CR,I=>IR}),
    ?assertEqual(3,length(Locks)), ?assertEqual(3,length(Changes)),
    [After]=[R || {put,#{id:=Id}=R}<-Changes,Id=:=C],
    ?assertEqual([Two],yonder_transfer_pg:ordered_contents(maps:get(payload,After),[Two])).

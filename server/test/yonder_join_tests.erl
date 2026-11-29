-module(yonder_join_tests).
-include_lib("eunit/include/eunit.hrl").

existing_request_uses_no_identity_pool_or_cached_rows_test()->
    Context=#{world=><<"world">>,generation=>1,runtime_epoch=>2,rows=>#{},allocations=>#{}},
    put(yonder_store_pg,Context),put({yonder_store_pg,ids,item},[]),put({yonder_store_pg,ids,player},[]),
    try
        lists:foreach(fun(_)->
            Q=yonder_store_pg:player_request(<<"existing">>,{10.5,10.5}),
            ?assertEqual({load_player,<<"world">>,1,<<"existing">>,{10.5,10.5},none},Q),
            ?assert(yonder_pg:valid_request(yonder_store_pg:fenced(Q)))
        end,lists:seq(1,32)),
        ?assertEqual([],get({yonder_store_pg,ids,item})),
        ?assertEqual([],get({yonder_store_pg,ids,player})),?assertEqual(Context,get(yonder_store_pg))
    after clear() end.

load_only_descriptor_is_explicit_and_validated_test()->
    Q={load_player,<<"world">>,1,<<"existing">>,{10.5,10.5},none},
    ?assert(yonder_pg:valid_request(Q)),
    [?assertNot(yonder_pg:valid_request(Bad))||Bad<-[
        setelement(6,Q,undefined),setelement(6,Q,#{}),setelement(5,Q,{bad,10.5}),
        setelement(5,Q,{10.5,bad}),setelement(5,Q,{10.5}),setelement(4,Q,<<>>),
        setelement(3,Q,0),setelement(2,Q,world)]].

new_player_still_reserves_one_character_and_atomic_starter_kit_test()->
    Players=[yonder_identity:entity(player,N)||N<-lists:seq(1,129)],
    Items=[yonder_identity:entity(item,N)||N<-lists:seq(1,129)],
    put(yonder_store_pg,#{world=><<"world">>,generation=>1,rows=>#{},allocations=>#{}}),
    put({yonder_store_pg,ids,item},Items),put({yonder_store_pg,ids,player},Players),
    try
        Q={load_player,_,_,_,_,Row}=yonder_store_pg:create_player_request(<<"newcomer">>,{10.5,10.5}),
        ?assert(yonder_pg:valid_request(Q)),?assertEqual(hd(Players),maps:get(id,Row)),
        ?assertEqual(lists:sublist(Items,11),[maps:get(id,I)||I<-maps:get(initial_items,Row)]),
        ?assertEqual(tl(Players),get({yonder_store_pg,ids,player})),
        ?assertEqual(lists:nthtail(11,Items),get({yonder_store_pg,ids,item})),
        ?assertEqual(12,map_size(maps:get(rows,get(yonder_store_pg)))),
        ?assertEqual(12,length(yonder_starter:rows(Row)))
    after clear() end.

insufficient_creation_pool_consumes_no_partial_kit_test()->
    Players=[yonder_identity:entity(player,1)],Items=[yonder_identity:entity(item,N)||N<-lists:seq(1,9)],
    Context=#{world=><<"world">>,generation=>1,rows=>#{},allocations=>#{make_ref()=>{item,make_ref()}}},
    put(yonder_store_pg,Context),put({yonder_store_pg,ids,item},Items),put({yonder_store_pg,ids,player},Players),
    try
        ?assertThrow({storage_busy,identities},yonder_store_pg:create_player_request(<<"newcomer">>,{10.5,10.5})),
        ?assertEqual(Players,get({yonder_store_pg,ids,player})),
        ?assertEqual(Items,get({yonder_store_pg,ids,item})),?assertEqual(Context,get(yonder_store_pg))
    after clear() end.

join_load_creation_and_uncertain_retry_share_original_deadline_test()->
    ets:new(yonder_db_pool,[named_table,public,set]),
    A=atomics:new(2,[]),atomics:put(A,2,1),ets:insert(yonder_db_pool,{handle,self(),A,4}),
    Query={load_player,<<"world">>,1,<<"existing">>,{10.5,10.5},none},
    Deadline=erlang:monotonic_time(millisecond)+1500,Context=#{phase=>join,deadline=>Deadline},
    try
        {ok,Token,Sent}=yonder_commands:request(yonder_commands:new(),Query,Context),
        Ref=receive {submit,_,R,Query,Until}->?assertEqual(Deadline,Until),R after 1000->error(missing_submit) end,
        {[{retry_command,Token}],Uncertain}=yonder_commands:handle({yonder_db,Ref,{error,outcome_unknown}},Sent),
        Entry=maps:get(Token,maps:get(queries,Uncertain)),ExpiredContext=Context#{deadline=>erlang:monotonic_time(millisecond)-1},
        Expired=Uncertain#{queries=>#{Token=>Entry#{context=>ExpiredContext}}},
        {expired,ExpiredContext,Released}=yonder_commands:retry(Token,Expired),
        ?assertMatch(#{queries:=0,bytes:=0},yonder_commands:status(Released)),
        ?assertMatch({error,busy,_},yonder_commands:request(yonder_commands:new(),Query,ExpiredContext))
    after ets:delete(yonder_db_pool) end.

clear()->erase(yonder_store_pg),erase({yonder_store_pg,ids,item}),erase({yonder_store_pg,ids,player}),
    erase({yonder_store_pg,prune_dirty}),ok.

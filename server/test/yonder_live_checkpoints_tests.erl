-module(yonder_live_checkpoints_tests).
-include_lib("eunit/include/eunit.hrl").

checkpoint_mutation_ordering_test() ->
    with_pool(fun(P,Now)->
        CP=yonder_live_checkpoints:register(yonder_live_checkpoints:new(),P),
        Submitted=yonder_live_checkpoints:tick(CP,#{1=>P},Now+5000),
        {Ref,Rows}=checkpoint_job(),
        ?assert(yonder_store_pg:pending_player(1)),
        ?assertEqual(1,maps:get(entity_revision,hd(Rows))),
        %% A handoff/logout plan cannot advance the checkpoint's revision.
        ?assertEqual({error,conflict_in_flight},yonder_store_pg:submit_economy(yonder_economy:plan(P,P,[]),#{kind=>handoff})),
        %% Removing the scheduler entry must not release an in-flight write.
        Removed=yonder_live_checkpoints:remove(Submitted,1),
        ?assert(yonder_store_pg:pending_player(1)),
        _=yonder_live_checkpoints:handle({yonder_db,Ref,ok},Removed,Now+5001),
        ?assertNot(yonder_store_pg:pending_player(1))
    end).

mutation_defers_checkpoint_test() ->
    with_pool(fun(P,Now)->
        CP=yonder_live_checkpoints:register(yonder_live_checkpoints:new(),P),
        C=get(yonder_store_pg),Gate=maps:get(commits,C),
        %% Model a mutation reservation retained until the owner applies its reply.
        put(yonder_store_pg,C#{commits=>Gate#{resources=>#{{entity,<<"test">>,1}=>make_ref()}}}),
        Deferred=yonder_live_checkpoints:tick(CP,#{1=>P},Now+5000),
        receive {submit,_,_,_,_}->error(checkpoint_during_mutation) after 0->ok end,
        %% Its retry must snapshot the newly committed revision, not the old row.
        #{rows:=#{1:=Row}}=C,
        put(yonder_store_pg,C#{rows=>#{1=>Row#{revision=>2}}}),
        Submitted=yonder_live_checkpoints:tick(Deferred,#{1=>P},Now+6000),
        {Ref,[NewRow]}=checkpoint_job(),?assertEqual(2,maps:get(entity_revision,NewRow)),
        _=yonder_live_checkpoints:handle({yonder_db,Ref,ok},Submitted,Now+6001),
        ?assertNot(yonder_store_pg:pending_player(1))
    end).

handoff_and_logout_defer_checkpoint_test() ->
    with_pool(fun(P,Now)->
        lists:foreach(fun(Extra)->
            CP=yonder_live_checkpoints:register(yonder_live_checkpoints:new(),P),
            _=yonder_live_checkpoints:tick(CP,#{1=>maps:merge(P,Extra)},Now+5000),
            receive {submit,_,_,_,_}->error(checkpoint_during_departure) after 0->ok end
        end,[#{leaving=>true},#{handoff=>{make_ref(),draining}}])
    end).

with_pool(F)->
    ets:new(yonder_db_pool,[named_table,public,set]),A=atomics:new(2,[]),atomics:put(A,2,1),
    ets:insert(yonder_db_pool,{handle,self(),A,36}),
    P=(yonder_player:new(<<"test">>,{10.0,10.0}))#{id=>1,entity_id=>1},
    Row=#{id=>1,kind=>player,container_id=>null,owner_epoch=>1,revision=>1,
        region_x=>0,region_y=>0,chunk_x=>0,chunk_y=>0,payload_version=>1,deleted=>false,
        payload=>yonder_transfer_pg:player_snapshot_payload(P)},
    put(yonder_store_pg,#{world=><<"test">>,generation=>1,rows=>#{1=>Row},
        commits=>yonder_commits:new(),width=>512,height=>512,chunks=>#{},cooldowns=>#{}}),
    try F(P,erlang:monotonic_time(millisecond))
    after ets:delete(yonder_db_pool),erase(yonder_store_pg),erase({yonder_store_pg,checkpoint,1}) end.
checkpoint_job()->receive {submit,_,Ref,{checkpoint,_,_,Rows},_}->{Ref,Rows} after 100->error(no_checkpoint) end.

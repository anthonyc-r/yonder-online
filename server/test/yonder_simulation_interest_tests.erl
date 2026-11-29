-module(yonder_simulation_interest_tests).
-include_lib("eunit/include/eunit.hrl").

offline_and_runtime_startup_test()->
    ?assertEqual(all,yonder_simulation_interest:scope(world,animals)),
    ?assert(yonder_simulation_interest:active(world,1,1)),
    put({yonder_pg,runtime_epoch},7),
    try
        ?assertEqual([],yonder_simulation_interest:scope(world,animals)),
        ?assertNot(yonder_simulation_interest:active(world,1,1))
    after erase({yonder_pg,runtime_epoch}) end.

no_players_or_wrong_generation_test()->fixture(fun()->
    ?assertEqual([],yonder_simulation_interest:scope(world,animals)),
    ?assertNot(yonder_simulation_interest:active(world,10,10)),
    player(1,self(),first,[{10,10}]),
    ?assertEqual([],yonder_simulation_interest:scope(other,animals)),
    ?assertNot(yonder_simulation_interest:active(other,10,10)),
    put({yonder_pg,runtime_epoch},6),
    ?assertEqual([],yonder_simulation_interest:scope(world,animals)),
    ?assertNot(yonder_simulation_interest:active(world,10,10)),
    put({yonder_pg,runtime_epoch},7),
    ?assertEqual(9,length(yonder_simulation_interest:scope(world,animals)))
end).

subscription_halo_and_movement_test()->fixture(fun()->
    player(1,self(),first,[{10,10}]),
    ?assertEqual([{X,Y}||X<-[9,10,11],Y<-[9,10,11]],
        yonder_simulation_interest:scope(world,ecology)),
    ?assert(yonder_simulation_interest:active(world,9,9)),
    ?assertNot(yonder_simulation_interest:active(world,8,10)),
    %% An old bag entry alone must not keep a chunk active after movement.
    ets:insert(yonder_player_subscriptions,{{1,self()},sets:from_list([{20,20}],[{version,2}])}),
    ets:insert(yonder_chunk_subscribers,{{20,20},1,self()}),
    ?assertNot(yonder_simulation_interest:active(world,10,10)),
    ?assert(yonder_simulation_interest:active(world,20,20)),
    ?assertEqual([{X,Y}||X<-[19,20,21],Y<-[19,20,21]],
        yonder_simulation_interest:scope(world,ecology)),
    ets:delete(yonder_player_replicas,1),
    ?assertNot(yonder_simulation_interest:active(world,20,20)),
    ?assertEqual([],yonder_simulation_interest:scope(world,ecology))
end).

overlap_and_disconnected_combat_avatar_test()->fixture(fun()->
    player(1,self(),first,[{10,10}]),
    player(2,self(),second,[{11,10}]),
    ets:delete(yonder_player_replicas,1),
    ?assert(yonder_simulation_interest:active(world,10,10)),
    [{2,Pose}]=ets:lookup(yonder_player_replicas,2),
    ets:insert(yonder_player_replicas,{2,Pose#{leaving=>true,session=>undefined}}),
    ?assert(yonder_simulation_interest:active(world,10,10)),
    ets:delete(yonder_player_subscriptions,{2,self()}),
    ?assertNot(yonder_simulation_interest:active(world,10,10))
end).

owner_token_handoff_and_death_test()->fixture(fun()->
    player(1,self(),first,[{10,10}]),
    ets:insert(yonder_region_routes,{{1,0},self(),replacement}),
    ?assertNot(yonder_simulation_interest:active(world,10,10)),
    ?assertEqual([],yonder_simulation_interest:scope(world,animals)),
    Other=spawn(fun()->receive stop->ok end end),
    player(1,Other,replacement,[{20,20}]),
    ?assertNot(yonder_simulation_interest:active(world,10,10)),
    ?assert(yonder_simulation_interest:active(world,20,20)),
    Ref=monitor(process,Other),Other!stop,
    receive {'DOWN',Ref,process,Other,_}->ok end,
    ?assertNot(yonder_simulation_interest:active(world,20,20)),
    ?assertEqual([],yonder_simulation_interest:scope(world,animals))
end).

bounded_rotation_and_world_edges_test()->fixture(fun()->
    Chunks=[{X,Y}||X<-lists:seq(6,14),Y<-lists:seq(6,14)],
    player(1,self(),first,Chunks),
    player(2,self(),second,[{0,0}]),
    Samples=[yonder_simulation_interest:scope(world,ecology)||_<-lists:seq(1,4)],
    ?assertEqual([4,121],lists:usort([length(K)||K<-Samples])),
    ?assert(lists:all(fun(Keys)->length(Keys)=<256 end,Samples)),
    ?assertNot(yonder_simulation_interest:active(world,-1,0)),
    ?assertNot(yonder_simulation_interest:active(world,100,100)),
    %% Reusing the worker after router restart must discard its old ETS cursor.
    ets:delete(yonder_player_replicas),
    ets:new(yonder_player_replicas,[named_table,public,set]),
    player(3,self(),third,[{50,50}]),
    ?assertEqual(9,length(yonder_simulation_interest:scope(world,ecology)))
end).

bounded_override_restores_on_exception_test()->
    yonder_simulation_interest:with_scope(world,[{5,5},{1,1},{5,5}],fun()->
        ?assertEqual([{5,5},{1,1}],yonder_simulation_interest:scope(world,animal_habitat))
    end),
    yonder_simulation_interest:with_scope(world,[{1,1},{1,1}],fun()->
        ?assertEqual([{1,1}],yonder_simulation_interest:scope(world,animals)),
        ?assertNot(yonder_simulation_interest:active(world,2,2)),
        ?assertThrow(stopped,yonder_simulation_interest:with_scope(world,[{2,2}],fun()->
            ?assert(yonder_simulation_interest:active(world,2,2)),throw(stopped) end)),
        ?assert(yonder_simulation_interest:active(world,1,1))
    end),
    ?assertEqual(all,yonder_simulation_interest:scope(world,animals)),
    ?assertError(function_clause,yonder_simulation_interest:with_scope(world,
        lists:duplicate(257,{1,1}),fun()->ok end)),
    ?assertError({badmatch,false},yonder_simulation_interest:with_scope(world,[{-1,1}],fun()->ok end)).

habitat_work_follows_the_sampled_players_current_position_test()->fixture(fun()->
    Chunks=[{X,Y}||X<-lists:seq(6,14),Y<-lists:seq(6,14)],
    player(1,self(),first,Chunks),
    [{1,Pose}]=ets:lookup(yonder_player_replicas,1),
    ets:insert(yonder_player_replicas,{1,Pose#{x=>336.0,y=>336.0}}),
    Keys=yonder_simulation_interest:scope(world,animal_habitat),
    ?assertEqual({10,10},hd(Keys)),?assertEqual(121,length(Keys)),
    ?assertEqual(lists:sort(Keys),yonder_simulation_interest:scope(world,ecology)),
    %% A new pose changes priority without retaining the player's old location.
    ets:insert(yonder_player_replicas,{1,Pose#{x=>464.0,y=>464.0}}),
    ?assertEqual({14,14},hd(yonder_simulation_interest:scope(world,animal_habitat))),
    player(2,self(),second,[{50,50}]),
    [{2,Other}]=ets:lookup(yonder_player_replicas,2),
    ets:insert(yonder_player_replicas,{2,Other#{x=>1616.0,y=>1616.0}}),
    ?assertEqual([{14,14},{50,50}],lists:usort([
        hd(yonder_simulation_interest:scope(world,animal_habitat))||_<-lists:seq(1,4)]))
end).

rotation_is_shared_across_database_workers_test()->fixture(fun()->
    [player(Id,self(),Id,[{Id*5,10}])||Id<-lists:seq(1,16)],
    Parent=self(),
    %% A fresh process for each request models jobs dispatched to a pool.
    %% Sixteen requests must cover all sixteen players, regardless of worker.
    Samples=[begin Ref=make_ref(),spawn_link(fun()->
        Parent!{Ref,yonder_simulation_interest:scope(world,animals)} end),
        receive {Ref,Keys}->Keys after 1000->error(scope_timeout) end
    end||_<-lists:seq(1,16)],
    ?assertEqual(16,length(lists:usort(Samples))),
    %% A different scheduler owns an independent rotation, while router owner
    %% enumeration continues to contain region routes only.
    ?assertEqual(hd(Samples),yonder_simulation_interest:scope(world,ecology)),
    ?assertEqual(16,length(yonder_router:owners()))
end).

fixture(Fun)->
    Tables=[yonder_player_replicas,yonder_region_routes,yonder_player_subscriptions,yonder_chunk_subscribers],
    Previous=persistent_term:get({yonder_router,boot},undefined),
    [ets:new(T,[named_table,public,case T of yonder_chunk_subscribers->bag;_->set end])||T<-Tables],
    true=register(yonder_router,self()),
    persistent_term:put({yonder_router,boot},#{context=>#{world=>world,runtime_epoch=>7},width=>3200,height=>3200}),
    try Fun() after
        unregister(yonder_router),[ets:delete(T)||T<-Tables],
        erase({yonder_pg,runtime_epoch}),
        case Previous of undefined->persistent_term:erase({yonder_router,boot});
            _->persistent_term:put({yonder_router,boot},Previous) end
    end.

player(Id,Pid,Token,Keys)->
    Region={Id,0},
    ets:insert(yonder_region_routes,{Region,Pid,Token}),
    ets:insert(yonder_player_replicas,{Id,#{region=>Region,owner=>Pid,token=>Token}}),
    ets:insert(yonder_player_subscriptions,{{Id,Pid},sets:from_list(Keys,[{version,2}])}),
    [ets:insert(yonder_chunk_subscribers,{K,Id,Pid})||K<-Keys],ok.

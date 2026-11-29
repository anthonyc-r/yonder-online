-module(yonder_environment_cache_tests).
-export([log/2]).
-include_lib("eunit/include/eunit.hrl").

with_cache(Fun)->
    Old=application:get_env(yonder,environment_cache_pages),
    application:set_env(yonder,environment_cache_pages,16),
    ets:new(yonder_environment_cache,[named_table,public,set]),
    ets:new(yonder_chunk_subscribers,[named_table,public,bag]),
    try Fun(#{pages=>#{},queue=>#{},pending=>{make_ref(),{999,999},[]},urgent=>#{},retry=>false})
    after
        ets:delete(yonder_environment_cache),ets:delete(yonder_chunk_subscribers),
        erase({yonder_environment_cache,motion_snapshot}),erase({yonder_environment_cache,urgent}),
        case Old of undefined->application:unset_env(yonder,environment_cache_pages);
            {ok,V}->application:set_env(yonder,environment_cache_pages,V) end
    end.
fill(S)->
    At=erlang:system_time(millisecond)-5000,
    Keys=[{X,0}||X<-lists:seq(0,15)],
    [ets:insert(yonder_environment_cache,{K,1,ice(),0})||K<-Keys],
    S#{pages=>maps:from_keys(Keys,At)}.
ice()->binary:copy(<<0:16/little,500:16/little>>,1024).

urgent_preempts_far_view_at_hard_limit_test()->with_cache(fun(S0)->
    S=fill(S0),?assert(yonder_environment_cache:motion_ready({0,0})),
    {noreply,N}=yonder_environment_cache:handle_cast({urgent,{20,0}},S),
    ?assertEqual(16,map_size(maps:get(pages,N))),
    ?assert(maps:is_key({20,0},maps:get(pages,N))),
    ?assertMatch({1,_},yonder_environment_cache:peek({0,0})),
    ?assertEqual(15,ets:info(yonder_environment_cache,size)),
    ?assertEqual(none,yonder_environment_cache:peek({20,0})),
    ?assert(maps:is_key({20,0},maps:get(urgent,N)))
end).

ordinary_far_views_rotate_after_delivery_test()->with_cache(fun(S0)->
    S=fill(S0),{noreply,N}=yonder_environment_cache:handle_cast({watch,{20,0}},S),
    ?assert(maps:is_key({20,0},maps:get(pages,N))),
    ?assertEqual(16,map_size(maps:get(pages,N)))
end).

late_urgent_does_not_pin_completed_page_forever_test()->with_cache(fun(S0)->
    S=fill(S0),{noreply,N}=yonder_environment_cache:handle_cast({urgent,{0,0}},S),
    ?assertEqual(#{},maps:get(urgent,N)),
    ?assertEqual(#{},maps:get(queue,N)),
    [{{0,0},_,_,Lease}]=ets:lookup(yonder_environment_cache,{0,0}),
    ?assert(Lease>erlang:monotonic_time(millisecond))
end).

snapshot_survives_eviction_and_does_not_leak_context_test()->with_cache(fun(S0)->
    _=fill(S0),
    ?assertEqual({ready,50.0},yonder_environment_cache:with_motion([{0,0}],fun()->
        ets:delete(yonder_environment_cache,{0,0}),
        maps:get(ice,yonder_environment_cache:cell(0.5,0.5)) end)),
    ?assertEqual(undefined,get({yonder_environment_cache,motion_snapshot})),
    ?assertEqual(none,yonder_environment_cache:peek({0,0}))
end).

incomplete_snapshot_does_not_renew_ready_prefix_test()->with_cache(fun(S0)->
    _=fill(S0),
    ?assertEqual(pending,yonder_environment_cache:with_motion([{0,0},{20,0}],fun()->error(unready) end)),
    ?assertMatch([{{0,0},_,_,0}],ets:lookup(yonder_environment_cache,{0,0}))
end).

stream_snapshot_survives_eviction_test()->with_cache(fun(S0)->
    _=fill(S0),{ready,Snapshot}=yonder_environment_cache:snapshot({0,0}),
    ets:delete(yonder_environment_cache,{0,0}),
    yonder_environment_cache:send_snapshot(self(),{0,0},Snapshot),
    receive {push,{environment,0,0,1,B}}->?assertEqual(ice(),B)
        after 100->error(missing_captured_environment) end
end).

nonresident_break_survives_readmission_and_queue_limit_test()->with_cache(fun(S0)->
    Q=maps:from_list([{{X,0},[{0,1000}]}||X<-lists:seq(0,14)]),
    S=S0#{queue=>Q},
    {reply,busy,S}=yonder_environment_cache:handle_call({break,640,0,1234},none,S),
    {reply,ok,N}=yonder_environment_cache:handle_call({break,640,0,1234},none,S#{queue=>maps:remove({0,0},Q)}),
    ?assertEqual(15,map_size(maps:get(queue,N))),
    ?assertEqual([{0,1234}],maps:get({20,0},maps:get(queue,N))),
    {noreply,A}=yonder_environment_cache:handle_cast({watch,{20,0}},N),
    ?assertEqual([{0,1234}],maps:get({20,0},maps:get(queue,A))),
    ?assertEqual(15,map_size(maps:get(queue,A))),
    ?assertEqual(1,map_size(maps:get(pages,A))),
    ?assertEqual(none,yonder_environment_cache:peek({20,0}))
end).

break_preempts_only_unstarted_read_test()->with_cache(fun(S0)->
    Q=maps:from_list([{{X,0},[{0,1000}]}||X<-lists:seq(0,13)]),
    S=S0#{queue=>Q#{{14,0}=>[]}},
    {reply,ok,N}=yonder_environment_cache:handle_call({break,640,0,1234},none,S),
    ?assertEqual(15,map_size(maps:get(queue,N))),
    ?assertNot(maps:is_key({14,0},maps:get(queue,N))),
    [?assertEqual([{0,1000}],maps:get(K,maps:get(queue,N)))||K<-maps:keys(Q)]
end).

unobserved_tick_preserves_pending_and_queued_breaks_test()->with_cache(fun(S0)->
    S=fill(S0),K={0,0},P={1,0},
    {noreply,N}=yonder_environment_cache:handle_info(tick,S#{queue=>#{K=>[{0,1234}]},pending=>{make_ref(),P,[]}}),
    ?assert(maps:is_key(K,maps:get(pages,N))),
    ?assert(maps:is_key(P,maps:get(pages,N))),
    ?assertEqual([{0,1234}],maps:get(K,maps:get(queue,N))),
    ?assertEqual(2,map_size(maps:get(pages,N)))
end).

write_backpressure_retries_original_event_test()->with_cache(fun(_)->
    Parent=self(),Receiver=spawn(fun()->
        receive {'$gen_call',First,{break,1,2,At}}->
            gen_server:reply(First,busy),
            receive {'$gen_call',Second,{break,1,2,Again}}->
                gen_server:reply(Second,ok),Parent!{break_times,At,Again}
            end
        end end),
    true=register(yonder_environment_cache,Receiver),
    try
        ok=yonder_environment_cache:break(1,2),
        receive {break_times,At,Again}->?assertEqual(At,Again)
            after 100->error(write_was_not_retried) end
    after
        case whereis(yonder_environment_cache) of undefined->ok;_->unregister(yonder_environment_cache) end,
        exit(Receiver,kill)
    end
end).

evicted_current_view_is_refreshed_without_new_subscription_test()->with_cache(fun(S0)->
    ets:new(yonder_player_replicas,[named_table,public,set]),
    ets:new(yonder_region_routes,[named_table,public,set]),
    try
        K={20,0},Owner=self(),
        ets:insert(yonder_player_replicas,{1,#{owner=>Owner,session=>Owner,region=>{0,0},token=>current}}),
        ets:insert(yonder_region_routes,{{0,0},Owner,current}),
        ets:insert(yonder_chunk_subscribers,{K,1,Owner}),
        {noreply,N}=yonder_environment_cache:handle_info(tick,S0),
        ?assert(maps:is_key(K,maps:get(pages,N))),
        ?assert(maps:is_key(K,maps:get(queue,N))),
        ?assertEqual(none,yonder_environment_cache:peek(K))
    after ets:delete(yonder_player_replicas),ets:delete(yonder_region_routes) end
end).

unconditional_edit_dominates_queued_thin_edit_test()->with_cache(fun(S)->
    {reply,ok,A}=yonder_environment_cache:handle_call({break_thin,1,2,1000},none,S),
    {reply,ok,B}=yonder_environment_cache:handle_call({break,1,2,1001},none,A),
    {reply,ok,C}=yonder_environment_cache:handle_call({break_thin,1,2,1002},none,B),
    ?assertEqual([{65,1002}],maps:get({0,0},maps:get(queue,C)))
end).

inflight_thin_edit_does_not_swallow_unconditional_test()->with_cache(fun(S)->
    P=S#{pending=>{make_ref(),{0,0},[{65,1000,thin}]}},
    {reply,ok,N}=yonder_environment_cache:handle_call({break,1,2,1000},none,P),
    ?assertEqual([{65,1000}],maps:get({0,0},maps:get(queue,N)))
end).

stationary_current_player_keeps_only_motion_footprint_test()->with_cache(fun(S0)->
    ets:new(yonder_player_replicas,[named_table,public,set]),
    ets:new(yonder_region_routes,[named_table,public,set]),
    try
        Owner=self(),S=fill(S0),
        ets:insert(yonder_player_replicas,{1,#{owner=>Owner,session=>Owner,region=>{0,0},token=>current,x=>1.5,y=>1.5}}),
        ets:insert(yonder_region_routes,{{0,0},Owner,current}),
        [ets:insert(yonder_chunk_subscribers,{K,1,Owner})||K<-maps:keys(maps:get(pages,S))],
        {noreply,N}=yonder_environment_cache:handle_cast({urgent,{20,0}},S),
        ?assertMatch({1,_},yonder_environment_cache:peek({0,0})),
        ?assertEqual(none,yonder_environment_cache:peek({1,0})),
        ?assertEqual(16,map_size(maps:get(pages,N))),
        %% A replacement owner token invalidates even a nearby stale replica.
        ets:insert(yonder_region_routes,{{0,0},Owner,replaced}),
        {noreply,_}=yonder_environment_cache:handle_cast({urgent,{21,0}},N),
        ?assertEqual(none,yonder_environment_cache:peek({0,0}))
    after ets:delete(yonder_player_replicas),ets:delete(yonder_region_routes) end
end).

%% Exercise the real dispatch/admission path with an inert pool recipient.
%% Completions and monotonic retry eligibility are controlled by each test.
with_dispatch(Fun)->with_cache(fun(S)->
    ets:new(yonder_db_pool,[named_table,public,set]),
    ets:new(yonder_region_routes,[named_table,public,set]),
    ets:insert(yonder_region_routes,{climate,#{}}),
    Boot=try {ok,persistent_term:get({yonder_router,boot})} catch error:badarg->none end,
    persistent_term:put({yonder_router,boot},#{context=>#{runtime_epoch=>1,world=><<"test">>,generation=>1}}),
    A=atomics:new(2,[]),atomics:put(A,2,4),
    ets:insert(yonder_db_pool,{handle,self(),A,100}),
    ok=logger:add_handler(environment_cache_test,?MODULE,#{level=>warning,config=>#{receiver=>self()}}),
    try Fun(S,A) after
        logger:remove_handler(environment_cache_test),
        flush_warnings(),
        ets:delete(yonder_db_pool),ets:delete(yonder_region_routes),
        case Boot of none->persistent_term:erase({yonder_router,boot});
            {ok,B}->persistent_term:put({yonder_router,boot},B) end
    end
end).
log(Event,#{config:=#{receiver:=Pid}})->Pid!{environment_warning,Event},ok.
flush_warnings()->receive {environment_warning,_}->flush_warnings() after 0->ok end.
dispatch_job(S,A)->
    {Ref,K,Breaks}=maps:get(pending,S),
    receive {submit,_,Ref,_,_}->atomics:sub(A,1,1),{Ref,K,Breaks}
    after 100->error(missing_environment_job) end.
complete(Ref,S)->
    yonder_environment_cache:handle_info({yonder_db,Ref,{ok,#{revision=>1,cells=>ice(),
        moisture=>binary:copy(<<32768:16/little>>,1024),at=>erlang:system_time(millisecond)}}},S).
due(K,S)->S#{retry_at=>(maps:get(retry_at,S))#{K=>erlang:monotonic_time(millisecond)-1}}.

failed_urgent_page_yields_and_recovers_test()->with_dispatch(fun(S0,A)->
    First={10,10},Second={11,10},
    {noreply,S1}=yonder_environment_cache:handle_cast({urgent,First},S0),
    {noreply,S2}=yonder_environment_cache:handle_cast({urgent,Second},S1),
    {noreply,S3}=yonder_environment_cache:handle_info(retry,S2#{pending=>none}),
    {Ref1,First,[]}=dispatch_job(S3,A),
    {noreply,S4}=yonder_environment_cache:handle_info({yonder_db,Ref1,{error,database_error}},S3),
    {Ref2,Second,[]}=dispatch_job(S4,A),
    {noreply,S5}=complete(Ref2,S4),
    ?assertEqual(none,maps:get(pending,S5)),
    ?assertMatch({1,_},yonder_environment_cache:peek(Second)),
    {noreply,S6}=yonder_environment_cache:handle_info(retry,S5),
    ?assertEqual(none,maps:get(pending,S6)),
    receive {submit,_,_,_,_}->error(retry_ignored_backoff) after 0->ok end,
    {noreply,S7}=yonder_environment_cache:handle_info(retry,due(First,S6)),
    {Ref3,First,[]}=dispatch_job(S7,A),
    {noreply,S8}=complete(Ref3,S7),
    ?assertMatch({1,_},yonder_environment_cache:peek(First)),
    ?assertEqual(#{},maps:get(queue,S8)),
    ?assertEqual(#{},maps:get(retry_at,S8)),
    ?assertEqual(#{},maps:get(retry_attempts,S8)),
    ?assertEqual(0,atomics:get(A,1))
end).

failed_page_retries_stay_bounded_and_logs_are_throttled_test()->with_dispatch(fun(S0,A)->
    Key={10,10},
    {noreply,S1}=yonder_environment_cache:handle_cast({urgent,Key},S0),
    {noreply,S2}=yonder_environment_cache:handle_info(retry,S1#{pending=>none}),
    Last=lists:foldl(fun(_,S)->
        {Ref,Key,[]}=dispatch_job(S,A),
        {noreply,Failed}=yonder_environment_cache:handle_info({yonder_db,Ref,{error,database_error}},S),
        ?assertEqual(none,maps:get(pending,Failed)),
        ?assertEqual(1,map_size(maps:get(queue,Failed))),
        ?assertEqual(1,map_size(maps:get(queue_order,Failed))),
        ?assertEqual(1,map_size(maps:get(retry_at,Failed))),
        ?assert(maps:get(Key,maps:get(retry_attempts,Failed))=<6),
        Delay=maps:get(Key,maps:get(retry_at,Failed))-erlang:monotonic_time(millisecond),
        ?assert(Delay>0),?assert(Delay=<5000),
        {noreply,Next}=yonder_environment_cache:handle_info(retry,due(Key,Failed)),Next
    end,S2,lists:seq(1,20)),
    receive {environment_warning,#{msg:={Format,Args}}}->
        Text=unicode:characters_to_binary(io_lib:format(Format,Args)),
        ?assertNotEqual(nomatch,binary:match(Text,<<"environment page {10,10}">>)),
        ?assertNotEqual(nomatch,binary:match(Text,<<"database_error">>))
    after 100->error(missing_actionable_warning) end,
    receive {environment_warning,_}->error(repeated_warning) after 0->ok end,
    {Ref,Key,[]}=dispatch_job(Last,A),
    {noreply,_}=yonder_environment_cache:handle_info({yonder_db,Ref,{error,database_error}},
        Last#{error_logged_at=>erlang:monotonic_time(millisecond)-30000}),
    receive {environment_warning,_}->ok after 100->error(missing_later_warning) end
end).

pool_admission_retry_yields_without_warning_test()->with_dispatch(fun(S0,A)->
    First={10,10},Second={11,10},
    {noreply,S1}=yonder_environment_cache:handle_cast({urgent,First},S0),
    {noreply,S2}=yonder_environment_cache:handle_cast({urgent,Second},S1),
    ets:insert(yonder_db_pool,{handle,self(),A,0}),
    {noreply,S3}=yonder_environment_cache:handle_info(retry,S2#{pending=>none}),
    ?assertEqual(none,maps:get(pending,S3)),
    ?assert(maps:is_key(First,maps:get(retry_at,S3))),
    ?assertEqual(0,atomics:get(A,1)),
    receive {environment_warning,_}->error(busy_warning) after 0->ok end,
    ets:insert(yonder_db_pool,{handle,self(),A,100}),
    {noreply,S4}=yonder_environment_cache:handle_info(retry,S3),
    {_,Second,[]}=dispatch_job(S4,A)
end).

partial_settlement_yields_without_publishing_or_losing_breaks_test()->with_dispatch(fun(S0,A)->
    First={10,10},Second={11,10},
    {noreply,S1}=yonder_environment_cache:handle_cast({urgent,First},S0),
    {noreply,S2}=yonder_environment_cache:handle_cast({urgent,Second},S1),
    {noreply,S3}=yonder_environment_cache:handle_info(retry,S2#{pending=>none}),
    {Ref1,First,[]}=dispatch_job(S3,A),
    {noreply,S4}=yonder_environment_cache:handle_info({yonder_db,Ref1,{ok,#{complete=>false}}},S3),
    {Ref2,Second,[]}=dispatch_job(S4,A),
    ?assertEqual(none,yonder_environment_cache:peek(First)),
    ?assert(maps:is_key(First,maps:get(urgent,S4))),
    {noreply,S5}=complete(Ref2,S4),
    {Ref3,First,[]}=dispatch_job(S5,A),
    %% Keep a break already submitted with this catch-up step and a newer
    %% queued break. Neither is published before all history is settled.
    Breaking=S5#{pending=>{Ref3,First,[{65,1000}]},queue=>#{First=>[{66,1001,thin}]}},
    {noreply,S6}=yonder_environment_cache:handle_info({yonder_db,Ref3,{ok,#{complete=>false}}},Breaking),
    {_,First,Breaks}=dispatch_job(S6,A),
    ?assertEqual([{65,1000},{66,1001,thin}],Breaks),
    ?assertEqual(none,yonder_environment_cache:peek(First)),
    ?assert(maps:is_key(First,maps:get(urgent,S6))),
    ?assertEqual(#{},maps:get(retry_attempts,S6))
end).

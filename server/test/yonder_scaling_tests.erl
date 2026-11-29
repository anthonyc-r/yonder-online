-module(yonder_scaling_tests).
-include_lib("eunit/include/eunit.hrl").

bounded_decoder_test() ->
    Frame = yonder_proto:encode_client({move_intent, 7, 1.0, 1, 0}),
    Input = binary:copy(Frame, 1000),
    {ok, Msgs, Rest} = yonder_proto:decode_frames(Input, 64),
    ?assertEqual(64, length(Msgs)),
    ?assertEqual(byte_size(Frame)*936, byte_size(Rest)),
    ?assertEqual({error,bad_frame}, yonder_proto:decode_frames(<<1:32/little>>, 64)),
    ?assertEqual({error,too_large}, yonder_proto:decode_frames(<<1048577:32/little>>, 64)),
    <<Prefix:7/binary, Tail/binary>> = Frame,
    ?assertEqual({ok,[],Prefix}, yonder_proto:decode_frames(Prefix, 64)),
    ?assertMatch({ok,[{move_intent,7,1.0,1,0,0}],<<>>}, yonder_proto:decode_frames(<<Prefix/binary,Tail/binary>>,64)).

protocol_ack_test() ->
    Ack = {input_ack, 16#ffffffff, 2.0, 3.0, 4.0, 0.0},
    ?assertEqual({ok,[Ack],<<>>}, yonder_proto:decode_frames(yonder_proto:encode(Ack))),
    Probe = {probe, 16#ffffffffffffffff},
    ?assertEqual({ok,[Probe],<<>>}, yonder_proto:decode_frames(yonder_proto:encode_client(Probe))).

wide_identity_wire_test() ->
    Id = yonder_identity:entity(tree,(1 bsl 32)+7),
    Other = yonder_identity:entity(tree,(2 bsl 32)+7),
    ?assertNotEqual(Id,Other),
    ?assertEqual(Id band 16#ffffffff,Other band 16#ffffffff),
    lists:foreach(fun(Msg) ->
        case yonder_proto:durable_command(Msg) of
            true->?assertMatch({ok,[{command,_,0,Msg}],<<>>},yonder_proto:decode_frames(yonder_proto:encode_client(Msg)));
            false->?assertEqual({ok,[Msg],<<>>},yonder_proto:decode_frames(yonder_proto:encode_client(Msg)))
        end
    end,[{context_query,42,{7,0,0,0,Id}},{context_act,13,{7,0,0,0,Other}}]),
    ?assertMatch(<<10:32/little,105:16/little,Id:64/little>>,yonder_proto:encode({player_left,Id})),
    ?assertMatch(<<10:32/little,109:16/little,Id:64/little>>,yonder_proto:encode({item_removed,Id})),
    Tree = #{id=>Id,type=>0,stage=>3,tile_x=>1,tile_y=>2,ox=>0.5,oy=>0.5,yaw=>0,scale=>128},
    {ok,[{tree_updated,#{id:=Id}}],<<>>} = yonder_proto:decode_frames(yonder_proto:encode({tree_updated,Tree})),
    ?assertEqual({ok,[{container_closed,Other}],<<>>},
        yonder_proto:decode_frames(yonder_proto:encode({container_closed,Other}))).

sequence_wrap_test() ->
    ?assert(yonder_motion:newer(0, 16#ffffffff)),
    ?assert(yonder_motion:newer(0, none)),
    ?assertNot(yonder_motion:newer(16#ffffffff, 0)),
    ?assertNot(yonder_motion:newer(15, 15)),
    ?assertNot(yonder_motion:newer(16#80000000, 0)).

movement_clock_test() ->
    ?assertEqual(0.05, yonder_motion:step_seconds(true, 1000000, 1050000, 1049999)),
    ?assertEqual(0.01, yonder_motion:step_seconds(false, 1000000, 1050000, 1040000)),
    ?assertEqual(0.025, yonder_motion:step_seconds(true, 1000000, 1050000, 775000)),
    ?assertEqual(0.0, yonder_motion:step_seconds(true, 1000000, 1050000, 700000)).

intent_fencing_test() ->
    T = yonder_motion:new(),
    lists:foreach(fun(N) -> yonder_motion:submit(T, 1, self(), N, 0.0, 1, 0, N) end, lists:seq(1,10000)),
    ?assertEqual(1, ets:info(T,size)),
    ?assertMatch([{1,_,10000,_,_,_,_,_}], ets:tab2list(T)),
    ets:delete(T),
    Replacement = yonder_motion:new(),
    ?assertEqual({error,world_stopped}, yonder_motion:submit(T, 1, self(), 10001, 0.0, 1, 0, 0)),
    ?assertEqual(0, ets:info(Replacement,size)),
    ets:delete(Replacement).

enclosure_budget_test() ->
    Walls = maps:from_list([{E,true} || I <- lists:seq(0,99),
        E <- [{h,I,0},{h,I,100},{v,0,I},{v,100,I}]]),
    ?assertEqual({error,budget_exceeded}, yonder_map:is_enclosed(Walls,50,50,100,100)).

outbox_test() ->
    {ok, Pid} = yonder_outbox:start_link(),
    try
        Box = yonder_outbox:register(),
        lists:foreach(fun(N) -> yonder_outbox:push(self(), {player_moved,1,float(N),0.0,0.0,0.0}) end, lists:seq(1,10000)),
        yonder_outbox:push(self(), {item_removed,99}),
        receive flush_outbox -> ok after 100 -> error(no_wakeup) end,
        receive flush_outbox -> error(duplicate_wakeup) after 0 -> ok end,
        [Reliable,Pose] = yonder_outbox:drain(Box,64),
        ?assertEqual(yonder_proto:encode({item_removed,99}), Reliable),
        ?assertEqual(yonder_proto:encode({pose_batch,[{1,10000.0,0.0,0.0,0.0}]}), Pose),
        {_,Counters} = Box,
        ?assertEqual(0, atomics:get(Counters,1)),
        yonder_outbox:ready(Box),
        yonder_outbox:push(self(), {item_removed,100}),
        receive flush_outbox -> ok after 100 -> error(no_second_wakeup) end
    after gen_server:stop(Pid) end.

viewer_index_test() ->
    A = yonder_viewers:update(#{},1,none,100),
    B = yonder_viewers:update(A,2,none,100),
    C = yonder_viewers:update(B,1,100,200),
    ?assertEqual([2],yonder_viewers:members(C,100)),
    ?assertEqual([1],yonder_viewers:members(C,200)),
    ?assertEqual(B,yonder_viewers:update(B,1,100,100)),
    ?assertEqual(#{200 => #{1=>true}},yonder_viewers:update(C,2,100,none)).

chunk_subscriber_index_test() ->
    Empty = sets:new(), A = sets:from_list([{0,0},{1,0}]), B = sets:from_list([{1,0},{2,0}]),
    I1 = yonder_viewers:update_set(#{},1,Empty,A),
    I2 = yonder_viewers:update_set(I1,2,Empty,B),
    ?assertEqual([1,2],lists:sort(yonder_viewers:members_many(I2,[{0,0},{1,0},{2,0}]))),
    ?assertEqual(I2,yonder_viewers:update_set(I2,1,A,A)),
    I3 = yonder_viewers:update_set(I2,1,A,B),
    ?assertEqual([],yonder_viewers:members(I3,{0,0})),
    I4 = yonder_viewers:update_set(I3,2,B,Empty),
    ?assertEqual([1],yonder_viewers:members(I4,{1,0})),
    ?assertEqual(#{},yonder_viewers:update_set(I4,1,B,Empty)).

incremental_expiry_test() ->
    T = yonder_expiry:new(maps:from_list([{N,N} || N <- lists:seq(1,10000)])),
    yonder_expiry:replace(T,1,1,20000),
    ?assertEqual(lists:seq(2,129),yonder_expiry:due(T,15000,128)),
    ?assertEqual(9872,ets:info(T,size)),
    ?assertEqual([],yonder_expiry:due(T,128,128)),
    ets:delete(T).

outbox_disconnect_race_test() ->
    {ok,Registry} = yonder_outbox:start_link(),
    Parent = self(),
    Owner = spawn(fun() ->
        yonder_outbox:register(),
        Parent ! registered,
        receive stop -> ok end
    end),
    try
        receive registered -> ok after 1000 -> error(registration_timeout) end,
        %% Force the exact race: the public registry still references a deleted
        %% session table while the world's producer is publishing a pose.
        sys:suspend(Registry),
        Ref = monitor(process,Owner),
        Owner ! stop,
        receive {'DOWN',Ref,process,Owner,_} -> ok after 1000 -> error(exit_timeout) end,
        Msg={player_moved,1,0.0,0.0,0.0,0.0},
        ?assertEqual(ok,yonder_outbox:push(Owner,Msg)),
        ?assertEqual(ok,yonder_outbox:push_poses(Owner,[{Msg,yonder_proto:encode(Msg)}]))
    after sys:resume(Registry),gen_server:stop(Registry) end.

outbox_lifecycle_barrier_test() ->
    {ok,Registry} = yonder_outbox:start_link(),
    try
        Box = yonder_outbox:register(),
        yonder_outbox:push(self(),{input_ack,1,0.0,0.0,0.0,0.0}),
        yonder_outbox:push(self(),{player_moved,1,0.0,0.0,0.0,0.0}),
        Respawn = {player_respawned,100.0,100.0,0.0,0.0},
        yonder_outbox:push(self(),Respawn),
        ?assertEqual([yonder_proto:encode(Respawn)],yonder_outbox:drain(Box,64)),
        {_,Counters} = Box,
        ?assertEqual(0,atomics:get(Counters,1)),
        receive flush_outbox -> ok after 1000 -> error(no_wakeup) end
    after gen_server:stop(Registry) end.

outbox_terrain_cancellation_test() ->
    {ok,Registry} = yonder_outbox:start_link(),
    try
        Box = yonder_outbox:register(),
        Chunk = #{x=>1,y=>2,tw=>1,th=>1,corners=>lists:duplicate(4,{10,grass}),walls=>[],items=>[]},
        yonder_outbox:push(self(),{chunk_data,Chunk}),
        Edit = {corners_updated,[{32,64,11,grass}]},
        yonder_outbox:push(self(),Edit),
        yonder_outbox:push(self(),{chunk_unload,{1,2}}),
        ?assertEqual([yonder_proto:encode(Edit),yonder_proto:encode({chunk_unload,{1,2}})],
            yonder_outbox:drain(Box,64)),
        {_,Counters} = Box,
        ?assertEqual(0,atomics:get(Counters,1)),
        receive flush_outbox -> ok after 1000 -> error(no_wakeup) end
    after gen_server:stop(Registry) end.

typed_identity_test() ->
    Ids = [yonder_identity:entity(K,1) || K <- [player,item,wall,tree,animal]],
    ?assertEqual(5,length(lists:usort(Ids))),
    ?assertEqual([player,item,wall,tree,animal],[yonder_identity:kind(I) || I <- Ids]),
    ?assertEqual([1,1,1,1,1],[yonder_identity:serial(I) || I <- Ids]).

bounded_storage_requests_test() ->
    ?assert(yonder_pg:valid_request({entity_page,<<"world">>,0,0,0,256})),
    ?assertNot(yonder_pg:valid_request({entity_page,<<"world">>,0,0,0,257})),
    ?assertNot(yonder_pg:valid_request({query,"SELECT * FROM anything",[]})),
    ?assertNot(yonder_pg:valid_request({probe,1001})).

outbox_pose_batch_test() ->
    {ok,Registry} = yonder_outbox:start_link(),
    try
        Box = yonder_outbox:register(),
        Prepared = [begin Msg={player_moved,N,float(N),0.0,0.0,0.0},
            {Msg,yonder_proto:encode(Msg)} end || N<-lists:seq(1,300)],
        {FirstRows,LastRows} = lists:split(256,Prepared),
        yonder_outbox:push_poses(self(),FirstRows), yonder_outbox:push_poses(self(),LastRows),
        Replacements=[begin Msg={player_moved,N,float(N+1000),0.0,0.0,0.0},
            {Msg,yonder_proto:encode(Msg)} end || N<-lists:seq(1,16)],
        yonder_outbox:push_poses(self(),Replacements),
        {Table,Counters}=Box,
        ?assertEqual(300,ets:info(Table,size)),
        ?assertEqual(300*(byte_size(element(2,hd(Prepared)))+1024),atomics:get(Counters,1)),
        ?assertError(function_clause,yonder_outbox:push_poses(self(),lists:sublist(Prepared,257))),
        receive flush_outbox -> ok after 1000 -> error(no_wakeup) end,
        receive flush_outbox -> error(duplicate_wakeup) after 0 -> ok end,
        Ack = {input_ack,123,1.0,2.0,3.0,0.0},
        yonder_outbox:push(self(),Ack), yonder_outbox:push(self(),{player_left,5}),
        [Left,AckBin,First,Second] = yonder_outbox:drain(Box,512),
        ?assertEqual(yonder_proto:encode({player_left,5}),Left),
        ?assertEqual(yonder_proto:encode(Ack),AckBin),
        {ok,[{pose_batch,A}],<<>>} = yonder_proto:decode_frames(First),
        {ok,[{pose_batch,B}],<<>>} = yonder_proto:decode_frames(Second),
        ?assertEqual(256,length(A)), ?assertEqual(43,length(B)),
        ?assertEqual(lists:delete(5,lists:seq(1,300)),[Id || {Id,_,_,_,_} <- A++B]),
        ?assertEqual([{Id,float(case Id=<16 of true->Id+1000;false->Id end)}
            || Id<-lists:delete(5,lists:seq(1,300))],[{Id,X} || {Id,X,_,_,_}<-A++B]),
        ?assert(byte_size(First)=<6152),
        ?assertEqual(0,atomics:get(Counters,1)),
        receive flush_outbox -> error(duplicate_wakeup) after 0 -> ok end
    after gen_server:stop(Registry),receive flush_outbox->ok after 0->ok end end.

outbox_pose_batch_fallback_test() ->
    Msg={player_moved,1,2.0,3.0,4.0,0.0},Rows=[{Msg,yonder_proto:encode(Msg)}],
    %% Standalone callbacks and unregistered diagnostic sinks retain direct
    %% messages; capturing a registration must not change either fallback.
    yonder_outbox:push_poses(self(),Rows),
    receive {push,Msg}->ok after 1000->error(missing_standalone_pose) end,
    {ok,Registry}=yonder_outbox:start_link(),
    try
        yonder_outbox:push_poses(self(),Rows),
        receive {push,Msg}->ok after 1000->error(missing_diagnostic_pose) end,
        receive flush_outbox->error(unregistered_wakeup) after 0->ok end
    after gen_server:stop(Registry) end.

outbox_pose_batch_budget_test() ->
    {ok,Registry}=yonder_outbox:start_link(),Parent=self(),
    Owner=spawn(fun()->
        process_flag(trap_exit,true),
        Parent!{registered,self(),yonder_outbox:register()},
        receive stop->ok end
    end),
    Monitor=monitor(process,Owner),
    try
        Box=receive {registered,Owner,Registered}->Registered after 1000->error(registration_timeout) end,
        {Table,Counters}=Box,
        Prepared=[begin Msg={player_moved,N,float(N),0.0,0.0,0.0},
            {Msg,yonder_proto:encode(Msg)} end || N<-lists:seq(1,2048)],
        [yonder_outbox:push_poses(Owner,lists:sublist(Prepared,Start,256))
            || Start<-lists:seq(1,2048,256)],
        Cost=byte_size(element(2,hd(Prepared)))+1024,Accepted=2097152 div Cost,
        ?assertEqual(Accepted,ets:info(Table,size)),
        ?assertEqual(Accepted*Cost,atomics:get(Counters,1)),
        {messages,Messages}=process_info(Owner,messages),
        ?assertEqual(2048-Accepted,length([ok || {'EXIT',_,shutdown}<-Messages])),
        ?assertEqual(1,length([ok || flush_outbox<-Messages])),
        yonder_outbox:drain(Box,2048),
        ?assertEqual(0,atomics:get(Counters,1))
    after
        Owner!stop,
        receive {'DOWN',Monitor,process,Owner,_}->ok after 1000->error(owner_exit_timeout) end,
        gen_server:stop(Registry)
    end.

outbox_concurrent_pose_replacement_and_drain_test() ->
    {ok,Registry}=yonder_outbox:start_link(),
    Box={Table,Counters}=yonder_outbox:register(),Owner=self(),
    Workers=[spawn_monitor(fun()->
        receive publish->ok end,
        [begin
            Rows=[begin Msg={player_moved,Id,float(Worker*100+N),0.0,0.0,0.0},
                {Msg,yonder_proto:encode(Msg)} end || Id<-lists:seq(1,32)],
            yonder_outbox:push_poses(Owner,Rows)
        end || N<-lists:seq(1,50)]
    end) || Worker<-lists:seq(1,4)],
    try
        [P!publish || {P,_}<-Workers],
        await_pose_publishers(Workers,Box),
        %% Concurrent insert/CAS/take paths must account for exactly the
        %% retained rows once all publishers have finished reserving space.
        ?assertEqual(lists:sum([Cost || {_,_,Cost,_}<-ets:tab2list(Table)]),atomics:get(Counters,1)),
        ?assert(ets:info(Table,size)=<32),
        Final=[begin Msg={player_moved,Id,999.0,0.0,0.0,0.0},
            {Msg,yonder_proto:encode(Msg)} end || Id<-lists:seq(1,32)],
        yonder_outbox:push_poses(self(),Final),
        [Wire]=yonder_outbox:drain(Box,64),
        ?assertEqual({ok,[{pose_batch,[{Id,999.0,0.0,0.0,0.0} || Id<-lists:seq(1,32)]}],<<>>},
            yonder_proto:decode_frames(Wire)),
        ?assertEqual(0,atomics:get(Counters,1))
    after
        [begin demonitor(Ref,[flush]),exit(P,kill) end || {P,Ref}<-Workers],
        ets:delete(Table),gen_server:stop(Registry),
        clear_outbox_wakeups()
    end.

await_pose_publishers([],_) -> ok;
await_pose_publishers(Workers,Box) ->
    receive
        {'DOWN',Ref,process,Pid,normal} ->
            ?assert(lists:member({Pid,Ref},Workers)),
            await_pose_publishers(lists:delete({Pid,Ref},Workers),Box);
        {'DOWN',_,process,_,Reason} -> error({publisher_failed,Reason});
        flush_outbox ->
            yonder_outbox:drain(Box,7),yonder_outbox:ready(Box),
            await_pose_publishers(Workers,Box)
    after 1000 -> error(publisher_timeout)
    end.

clear_outbox_wakeups() ->
    receive flush_outbox->clear_outbox_wakeups() after 0->ok end.

runtime_request_validation_test() ->
    ?assertNot(yonder_pg:valid_request({runtime,1,{}})),
    ?assertNot(yonder_pg:valid_request({runtime,1,{runtime,1,health}})),
    ?assertNot(yonder_pg:valid_request({expire_cooldown_keys,<<"world">>,1,1000,[{0,0,1,900},{0,0,2,900}]})),
    ?assert(yonder_pg:valid_request({expire_cooldown_keys,<<"world">>,1,1000,[{0,0,1,900}]})).

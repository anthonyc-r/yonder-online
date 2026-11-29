#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).

main([Directory]) ->
    Root = filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true = code:add_patha(P) || P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,FixtureCode}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",FixtureCode),
    {ok,[]} = file:list_dir(Directory), ok = file:set_cwd(Directory),
    ok = application:load(yonder), {ok,_} = application:ensure_all_started(crypto),
    Path = filename:join(Directory,"fixture.ymap"),
    Tree = #{id=>1,type=>0,stage=>2,tile_x=>33,tile_y=>32,ox=>0.5,oy=>0.5,yaw=>0,scale=>128,planted_ms=>0,quality=>40.0,damage=>95},
    Corners = maps:from_list([{{X,Y},{80,grass,20}} || Y<-lists:seq(0,64),X<-lists:seq(0,384)]),
    ok = yonder_map:save(Path,#{width=>384,height=>64,spawn=>{32.1,32.1,0.0},corners=>Corners,trees=>#{1=>Tree}}),
    application:set_env(yonder,map_file,Path), ok = fixture_pg:prepare(Path), TreeId = fixture_pg:seed_tree(Tree),
    Soil = item(dirt,45.0), Wall = item(wooden_wall,10.0), Tool = item(hatchet,1.2),
    User = <<"editor">>,
    ok = fixture_pg:seed_player((yonder_player:new(User,{32.1,32.1}))#{inventory=>[Soil,Wall,Tool],selected=>0}),
    ok = fixture_pg:seed_player(yonder_player:new(<<"observer">>,{128.1,32.1})),
    ok = fixture_pg:seed_player(yonder_player:new(<<"outside">>,{350.1,32.1})),
    ok = fixture_pg:seed_player(yonder_player:new(<<"outer">>,{44.61,32.1})),
    [ok=fixture_pg:seed_player(yonder_player:new(U,{32.1,32.1})) || U<-[<<"reader">>,<<"staged">>]],
    Far = sink(far), Outside = sink(outside), Reader = sink(reader), Outer = sink(outer),
    {ok,Sup} = yonder_sup:start_link(),
    try
        check_staged(),
        {ok,Id,_,_,_,_,_,_} = yonder_world:join(self(),User),
        {ok,Fid,_,_,_,_,_,_} = yonder_world:join(Far,<<"observer">>),
        {ok,_,_,_,_,_,_,_} = yonder_world:join(Outside,<<"outside">>),
        #{entries:=18,bytes:=Bytes,budget:=Budget} = gen_server:call(yonder_world,terrain_cache_status),
        true = Bytes =< Budget,
        %% The observer is 96 tiles (192 m) away and holds all four seam chunks.
        {error,_} = fixture_pg:conflict(User,{drop,Id}),
        no_changes(far),
        #{entries:=18} = gen_server:call(yonder_world,terrain_cache_status),
        {ok,_} = yonder_world:drop_selected(Id),
        receive {far,{push,{corners_updated,[{32,32,82,dirt}]}}} -> ok
            after 1000 -> error(missing_seam_update) end,
        #{entries:=14} = gen_server:call(yonder_world,terrain_cache_status),
        {ok,_,_,_,_,_,UpdatedChunks,_} = yonder_world:join(Reader,<<"reader">>),
        [{chunk_data,#{x:=1,y:=1}}|_] = UpdatedChunks,
        check_seam(UpdatedChunks),
        {ok,OuterId,_,_,_,_,_,_} = yonder_world:join(Outer,<<"outer">>),
        check_publication(Id,OuterId,Outer),
        #{entries:=18} = gen_server:call(yonder_world,terrain_cache_status),
        no_changes(far), %% Shared chunks must not multiply the same event.
        {ok,_} = yonder_world:select_item(Id,1),
        {ok,_} = yonder_world:place_wall(Id,{h,32,32}),
        receive {far,{push,{wall_placed,{h,32,32},_,_}}} -> ok
            after 1000 -> error(missing_wall_update) end,
        {ok,_} = yonder_world:select_item(Id,1),
        {ok,_} = yonder_world:context_act(Id,13,{7,0,0,0,TreeId}),
        sys:replace_state(yonder_world,fun(State) ->
            {noreply,Next} = yonder_world:handle_info({action_complete,Id,1},State), Next
        end),
        receive {far,{push,{tree_updated,#{id:=TreeId,stage:=4}}}} -> ok
            after 1000 -> error(missing_tree_update) end,
        receive {far,{push,{item_spawned,#{type:=felled_tree}}}} -> ok
            after 1000 -> error(missing_trunk_update) end,
        ToolId = maps:get(id,Tool),
        {ok,_} = yonder_world:drop_selected(Id),
        receive {far,{push,{item_spawned,#{id:=ToolId}}}} -> ok
            after 1000 -> error(missing_drop_update) end,
        {ok,_} = yonder_world:context_act(Id,5,{4,0,0,0,ToolId}),
        receive {far,{push,{item_removed,ToolId}}} -> ok
            after 1000 -> error(missing_pickup_update) end,
        no_changes(outside),
        yonder_world:leave(Fid), _ = gen_server:call(yonder_world,motion_handle),
        {ok,_} = yonder_world:select_item(Id,0),
        {ok,_} = yonder_world:drop_selected(Id),
        no_changes(far), no_changes(outside),
        ok = supervisor:terminate_child(Sup,yonder_world),
        {ok,_} = supervisor:restart_child(Sup,yonder_world),
        #{entries:=0} = gen_server:call(yonder_world,terrain_cache_status),
        {ok,_,_,_,_,_,RecoveredChunks,_} = yonder_world:join(Reader,<<"reader">>),
        check_seam(RecoveredChunks),
        io:format("PASS chunk subscribers beyond interaction range, shared seams, rollback, walls, trees, items and leave cleanup~n")
    after
        exit(Far,kill), exit(Outside,kill), exit(Reader,kill), exit(Outer,kill), unlink(Sup), Ref = monitor(process,Sup), exit(Sup,shutdown),
        receive {'DOWN',Ref,process,Sup,_} -> ok after 5000 -> error(shutdown_timeout) end,
        fixture_pg:close()
    end.
item(T,W) -> yonder_item:new(fixture_pg:allocate(item),T,40.0,W).
sink(Tag) -> Parent = self(),Pid=spawn(fun Loop() -> receive
    {barrier,Ref}->Parent!{barrier,Ref},Loop();M -> Parent!{Tag,M},Loop() end end),
    put(sinks,[Pid|case get(sinks) of undefined->[];S->S end]),Pid.
no_changes(Tag) ->
    receive
        {Tag,{push,{corners_updated,_}}} -> error({unexpected_terrain,Tag});
        {Tag,{push,{wall_placed,_,_,_}}} -> error({unexpected_wall,Tag});
        {Tag,{push,{tree_updated,_}}} -> error({unexpected_tree,Tag});
        {Tag,{push,{item_spawned,_}}} -> error({unexpected_spawn,Tag});
        {Tag,{push,{item_removed,_}}} -> error({unexpected_remove,Tag})
    after 30 -> ok end.

check_seam(Chunks) ->
    Matches = [C || {chunk_data,#{x:=X,y:=Y}=C} <- Chunks,X=<1,Y=<1],
    4 = length(Matches),
    lists:foreach(fun(C) ->
        {ok,[{chunk_data,Decoded}],<<>>} = yonder_proto:decode_frames(yonder_proto:encode({chunk_data,C})),
        #{x:=Cx,y:=Cy,tw:=Tw,corners:=Corners} = Decoded,
        {82,dirt} = lists:nth((32-Cy*32)*(Tw+1)+(32-Cx*32)+1,Corners)
    end,Matches).

check_publication(Id,OuterId,Outer) ->
    ok = sys:suspend(yonder_world),
    try
        flush_poses(),
        lists:foreach(fun(Yaw) ->
            sys:replace_state(yonder_world,fun(State) ->
                {noreply,Moving} = yonder_world:handle_cast({move,Id,Yaw,0,0},State),
                {noreply,Next} = yonder_world:handle_info(motion_tick,Moving), Next
            end)
        end,[0.1,0.2]),
        owner_pose(Id,0.1),owner_pose(Id,0.2),
        receive {reader,{push,{player_moved,Id,_,_,_,_}}} -> error(published_during_simulation) after 30 -> ok end,
        publish(),
        receive {reader,{push,{player_moved,Id,_,_,_,0.2}}} -> ok after 1000 -> error(missing_latest_pose) end,
        publish(),
        %% A final outer-tier flush may repeat this pose once to near
        %% observers to cover observers crossing between tiers.
        flush_poses(),
        %% The outer observer is 12.51 tiles / 25.02 m away. Exactly alternate
        %% publication passes deliver its poses, regardless of timer phase.
        Deliveries = [publish_movement(Id,Yaw) || Yaw <- [0.3,0.4,0.5,0.6]],
        true = Deliveries =:= [true,false,true,false] orelse
               Deliveries =:= [false,true,false,true],
        %% Arrange a final movement on a near-only pass, then stop inputs.
        Final = case publish_movement(Id,0.7) of
            false -> 0.7;
            true -> false = publish_movement(Id,0.8), 0.8
        end,
        %% Stop the source, then move the outer observer across the 25 m
        %% boundary before its final flush. Reclassifying by current distance
        %% must not discard a pose it has not yet received.
        receive after 25 -> ok end,
        sys:replace_state(yonder_world,fun(State) ->
            {reply,Motion,_} = yonder_world:handle_call(motion_handle,undefined,State),
            yonder_motion:remove(Motion,Id),
            ok = yonder_motion:submit(Motion,OuterId,Outer,123,0.0,0,-1,
                erlang:monotonic_time(microsecond)-50000),
            {noreply,Next} = yonder_world:handle_info(motion_tick,State),
            yonder_motion:remove(Motion,OuterId), Next
        end),
        receive {outer,{push,{player_moved,OuterId,X,_,_,_}}} -> true = X < 44.6;
                {outer,{push,{input_ack,123,X,_,_,_}}}->true=X<44.6
            after 1000 -> error(observer_failed_to_cross_tier) end,
        publish(),
        receive {outer,{push,{player_moved,Id,_,_,_,Final}}} -> ok
            after 1000 -> error(lost_final_outer_pose) end,
        %% Each observer remembers its last delivery. Near observers already
        %% received Final; only the observer crossing tiers needs the flush.
        receive {reader,{push,{player_moved,Id,_,_,_,Final}}} -> error(redundant_final_flush)
            after 30 -> ok end,
        publish(), publish(),
        receive {reader,{push,{player_moved,Id,_,_,_,_}}} -> error(repeated_near_pose) after 30 -> ok end,
        receive {outer,{push,{player_moved,Id,_,_,_,_}}} -> error(repeated_outer_pose) after 30 -> ok end,
        io:format("PASS 20/10/5 Hz pose tiers and final stopped pose retention~n")
    after sys:resume(yonder_world) end.
publish_movement(Id,Yaw) ->
    sys:replace_state(yonder_world,fun(State) ->
        {noreply,Moving} = yonder_world:handle_cast({move,Id,Yaw,0,0},State),
        {noreply,Next} = yonder_world:handle_info(motion_tick,Moving), Next
    end),
    publish(),
    owner_pose(Id,Yaw),
    receive {reader,{push,{player_moved,Id,_,_,_,Yaw}}} -> ok after 1000 -> error(missing_near) end,
    receive {outer,{push,{player_moved,Id,_,_,_,Yaw}}} -> true after 30 -> false end.
publish() ->
    sys:replace_state(yonder_world,fun(State) ->
        {noreply,Next} = yonder_world:handle_info(pose_tick,State), Next
    end), ok.
owner_pose(Id,Yaw)->receive
    {push,{player_moved,Id,_,_,_,Yaw}}->ok;
    {push,{input_ack,_,_,_,_,Yaw}}->ok
    after 1000->error({missing_owner_pose,Yaw}) end.
flush_poses() ->
    %% A world callback reply does not order messages forwarded by another
    %% process. Fence the sinks before asserting that no old pose is queued.
    Refs=[begin R=make_ref(),P!{barrier,R},R end||P<-get(sinks),is_process_alive(P)],
    [receive {barrier,R}->ok after 1000->error(sink_barrier) end||R<-Refs],
    flush_forwarded_poses().
flush_forwarded_poses()->
    receive {push,{player_moved,_,_,_,_,_}} -> flush_forwarded_poses();
        {reader,{push,{player_moved,_,_,_,_,_}}} -> flush_forwarded_poses();
        {outer,{push,{player_moved,_,_,_,_,_}}} -> flush_forwarded_poses();
        {push,{input_ack,_,_,_,_,_}} -> flush_forwarded_poses()
    after 0 -> ok end.

check_staged() ->
    Staged = sink(staged),
    {ok,Id,_,_,deferred,_,[],_,_}=gen_server:call(yonder_world,{session_join,Staged,<<"staged">>}),
    ok = sys:suspend(yonder_world),
    try
        %% Exercise staged ownership directly while the world is paused, so
        %% callbacks cannot silently prepare all terrain before the assertion.
        sys:replace_state(yonder_world,fun(State) ->
            Joined=State,
            {reply,#{entries:=0},_} = yonder_world:handle_call(terrain_cache_status,undefined,Joined),
            {noreply,Wrong} = yonder_world:handle_cast({stream_ready,Id,self()},Joined),
            {reply,#{jobs:=0},_} = yonder_world:handle_call(stream_status,undefined,Wrong),
            {noreply,Ready} = yonder_world:handle_cast({stream_ready,Id,Staged},Wrong),
            {reply,#{entries:=0},_} = yonder_world:handle_call(terrain_cache_status,undefined,Ready),
            {noreply,One} = yonder_world:handle_info(stream_chunk,Ready),
            %% The bounded overview page is first; terrain and ecology reads
            %% are asynchronous and cannot complete while this owner is paused.
            {reply,#{jobs:=1},_} = yonder_world:handle_call(stream_status,undefined,One),
            {noreply,Left} = yonder_world:handle_cast({leave,Id},One),
            {reply,#{jobs:=0},_} = yonder_world:handle_call(stream_status,undefined,Left),
            {noreply,Next} = yonder_world:handle_info(stream_chunk,Left), Next
        end),
        receive {staged,{push,{distant_page,_}}} -> ok
            after 1000 -> error(missing_first_overview_page) end,
        receive {staged,{push,{chunk_begin,_,_}}} -> error(eager_staged_chunks);
                {staged,{push,{distant_page,_}}} -> error(eager_distant)
            after 30 -> ok end,
        io:format("PASS staged joins defer terrain and disconnect cancels remaining jobs~n")
    after sys:resume(yonder_world), exit(Staged,kill) end.

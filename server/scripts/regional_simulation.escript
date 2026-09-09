#!/usr/bin/env escript
%%! +S 4:4
-mode(compile).
main([Directory])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [code:add_patha(P) || P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Code}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Code),
    ok=application:load(yonder),application:set_env(yonder,port,0),
    Path=filename:join(Directory,"fixture.ymap"),
    Corners=maps:from_list([{{X,Y},{80,grass,20}} || X<-lists:seq(0,512),Y<-lists:seq(0,64)]),
    ok=yonder_map:save(Path,#{width=>512,height=>64,spawn=>{10.5,32.5,0.0},corners=>Corners}),
    ok=fixture_pg:prepare(Path),
    Stick=yonder_item:new(fixture_pg:allocate(item),stick,40.0),
    Bag=yonder_item:make_corpse(fixture_pg:allocate(item),<<"nested">>,[Stick],erlang:system_time(millisecond)),
    Soil=yonder_item:new(fixture_pg:allocate(item),dirt,40.0,45.0),
    Loose=(yonder_item:new(fixture_pg:allocate(item),rock,40.0))#{tile_x=>256,tile_y=>32,ox=>0.0,oy=>0.5},
    ok=fixture_pg:save_ground_item(Loose),
    ok=fixture_pg:seed_player((yonder_player:new(<<"traveller">>,{255.8,32.5}))#{inventory=>[Bag],selected=>0}),
    ok=fixture_pg:seed_player((yonder_player:new(<<"east">>,{256.1,32.1}))#{inventory=>[Soil],selected=>0}),
    ok=fixture_pg:seed_player(yonder_player:new(<<"west">>,{254.0,32.5})),
    ok=fixture_pg:seed_player(yonder_player:new(<<"interrupted">>,{255.8,32.5})),
    ok=fixture_pg:seed_player(yonder_player:new(<<"pressure_login">>,{10.5,32.5})),
    ok=fixture_pg:seed_player(yonder_player:new(<<"pressure_route">>,{10.5,32.5})),
    {ok,_}=application:ensure_all_started(yonder),
    try
        {A,Id}=login(<<"traveller">>),{B,Bid}=login(<<"east">>),{D,Did}=login(<<"west">>),
        {ok,West,WestToken}=yonder_router:owner({0,0}),{ok,East,_}=yonder_router:owner({1,0}),true=West=/=East,
        West=yonder_router:player(Id),East=yonder_router:player(Bid),West=yonder_router:player(Did),
        #{context:=#{world:=W,generation:=G,runtime_epoch:=Runtime}}=yonder_router:boot(),
        {ok,OldRow}=yonder_db_pool:request({get_entity,W,Id}),
        %% Exhaust shared storage admission without losing a login or router
        %% continuation. Saturation is released within the original deadline.
        Pool=whereis(yonder_db_pool),ok=sys:suspend(Pool),
        try
            saturate(),
            {ok,PressureSocket}=gen_tcp:connect({127,0,0,1},ranch:get_port(yonder_tcp),[binary,{active,false}],2000),
            ok=gen_tcp:send(PressureSocket,[yonder_proto:encode_client({handshake,yonder_proto:protocol_version()}),
                yonder_proto:encode_client({login,<<"pressure_login">>,<<"fixture">>})]),
            RouteRef=gen_server:send_request(yonder_router,{resolve,<<"pressure_route">>}),
            timer:sleep(300),ok=sys:resume(Pool),
            next_type(PressureSocket,101),next_type(PressureSocket,126),
            {reply,West}=gen_server:receive_response(RouteRef,5000),gen_tcp:close(PressureSocket)
        after catch sys:resume(Pool) end,
        %% Both owners hold this seam. A committed fill refreshes canonical
        %% terrain and the one shared distant overview across the boundary.
        {ok,_}=yonder_world:drop_selected(Bid),
        wait(fun()->height(West,{256,32})=:=82 andalso height(East,{256,32})=:=82 end),
        wait(fun()->case ets:lookup(yonder_distant_shared,82) of [{82,{82,dirt},_}]->true; _->false end end),
        %% Concurrent cross-boundary pickups have exactly one winner.
        LooseId=maps:get(id,Loose),
        R1=gen_server:send_request(West,{context_act,Id,5,{4,0,0,0,LooseId}}),
        R2=gen_server:send_request(East,{context_act,Bid,5,{4,0,0,0,LooseId}}),
        Results=[gen_server:receive_response(R,5000) || R<-[R1,R2]],
        1=length([ok || {reply,{ok,_}}<-Results]),1=length([ok || {reply,{error,_}}<-Results]),
        {ok,#{container_id:=Winner}}=yonder_db_pool:request({get_entity,W,LooseId}),true=Winner=:=Id orelse Winner=:=Bid,
        wait(fun()->not ground_has(West,LooseId) andalso not ground_has(East,LooseId) end),
        %% A paused neighbour cannot stop this region's 20 Hz simulation.
        ok=sys:suspend(West),
        ok=gen_tcp:send(B,yonder_proto:encode_client({move_intent,1,0.0,1,0})),
        wait(fun()->case yonder_router:public(Bid) of #{y:=Y}->Y>32.2; _->false end end),
        ok=sys:resume(West),
        %% A durable timed action is cancelled and journalled before transfer.
        Timed=crypto:strong_rand_bytes(16),
        ok=gen_tcp:send(A,yonder_proto:encode_client({command,Timed,0,forage})),next_type(A,119),
        %% The same TCP session crosses ownership and keeps its inventory/id.
        [begin ok=gen_tcp:send(A,yonder_proto:encode_client({move_intent,N,1.5707963,1,0})),timer:sleep(40) end || N<-lists:seq(1,20)],
        wait(fun()->yonder_router:player(Id)=:=East end),
        #{x:=X}=yonder_router:public(Id),true=X>256.0,
        <<120:16/little,_:16/little,1:8>>=next_type(A,120),
        {C0,W}=get(fixture_pg),
        {ok,_,[{3}]}=epgsql:equery(C0,"SELECT status FROM yonder_commands WHERE world_id=$1 AND actor_id=$2 AND command_id=$3",[W,Id,yonder_commands:uuid(Timed)]),
        {ok,#{inventory:=Inventory}}=fixture_pg:load_player(<<"traveller">>),
        [Saved]=[I || I<-Inventory,maps:get(id,I)=:=maps:get(id,Bag)],
        [Nested]=yonder_item:contents(Saved),true=maps:get(id,Nested)=:=maps:get(id,Stick),
        ok=gen_tcp:send(A,yonder_proto:encode_client({probe,33})),next_type(A,131),
        {ok,NewRow}=yonder_db_pool:request({get_entity,W,Id}),true=maps:get(owner_epoch,NewRow)>maps:get(owner_epoch,OldRow),
        %% Delayed source checkpoints cannot write through the old actor fence.
        CP=#{id=>Id,owner_epoch=>maps:get(owner_epoch,OldRow),entity_revision=>maps:get(revision,OldRow),sequence=>100000,
            payload=>term_to_binary(#{x=>255.8,y=>32.5})},
        {error,stale_owner}=yonder_db_pool:request({runtime,Runtime,{region_owner,{{0,0},WestToken},{checkpoint,W,G,[CP]}}}),
        %% Killing one region leaves the other owner and its session alive.
        exit(East,kill),wait(fun()->case yonder_router:owner({1,0}) of {ok,P,_}->P=/=East; _->false end end),
        West=yonder_router:player(Did),
        ok=gen_tcp:send(D,yonder_proto:encode_client({probe,77})),next_type(D,131),
        {ok,[#{runtime_epoch:=Runtime}|_]}=yonder_db_pool:request({region_page,W,G,-1,-1,128}),
        {A2,Id}=login(<<"traveller">>),
        #{residency:=#{terrain:=Pages,objects:=Bytes},limits:=#{terrain:=PageLimit,objects:=ByteLimit}}=yonder_router:status(),
        true=Pages=<PageLimit,true=Bytes=<ByteLimit,
        %% Lose the source while the handoff save waits on its actor row.
        %% Replacement claims the region before the delayed write can proceed.
        {F,Fid}=login(<<"interrupted">>),{C,W}=get(fixture_pg),
        {ok,_,_}=epgsql:squery(C,"BEGIN"),
        {ok,_,[_]}=epgsql:equery(C,"SELECT id FROM yonder_entities WHERE world_id=$1 AND id=$2 FOR UPDATE",[W,Fid]),
        [begin gen_tcp:send(F,yonder_proto:encode_client({move_intent,N,1.5707963,1,0})),timer:sleep(40) end || N<-lists:seq(1,8)],
        wait(fun()->case maps:get(Fid,element(19,sys:get_state(West)),#{}) of #{handoff:={_,committing}}->true; _->false end end),
        EastAfter=yonder_router:player(Id),exit(West,kill),
        wait(fun()->case yonder_router:owner({0,0}) of {ok,P,_} when P=/=West->
            case catch gen_server:call(P,{probe,1},100) of {ok,_}->true; _->false end; _->false end end),
        {ok,_,_}=epgsql:squery(C,"ROLLBACK"),
        EastAfter=yonder_router:player(Id),
        ok=gen_tcp:send(A2,yonder_proto:encode_client({probe,44})),next_type(A2,131),
        {F2,Fid}=login(<<"interrupted">>),
        #{x:=RecoveredX}=yonder_router:public(Fid),true=RecoveredX<256.0,
        %% Death in a remote region loads the cold spawn before publishing,
        %% then hands the respawned player to the spawn owner.
        _=yonder_world:kill(<<"traveller">>),
        wait(fun()->case yonder_router:public(Id) of #{x:=RespawnX,owner:=RespawnOwner}->RespawnX<11.0 andalso RespawnOwner=:=whereis(yonder_world); _->false end end),
        {ok,#{inventory:=[]}}=fixture_pg:load_player(<<"traveller">>),
        [gen_tcp:close(S) || S<-[A,A2,B,D,F,F2]],
        io:format("PASS regional simulation: independent motion, TCP handoff, stable inventory, stale source checkpoint, nested inventory, seam terrain/overview, contested pickup, isolated owner recovery and shared budgets~n")
    after application:stop(yonder),fixture_pg:close() end.
login(User)->
    {ok,S}=gen_tcp:connect({127,0,0,1},ranch:get_port(yonder_tcp),[binary,{active,false}],2000),
    ok=gen_tcp:send(S,[yonder_proto:encode_client({handshake,yonder_proto:protocol_version()}),yonder_proto:encode_client({login,User,<<"fixture">>})]),
    <<101:16/little,Id:64/little,_/binary>>=next_type(S,101),next_type(S,126),{S,Id}.
next_type(S,Type)->
    {ok,<<N:32/little>>}=gen_tcp:recv(S,4,5000),{ok,B}=gen_tcp:recv(S,N,5000),
    case B of
        <<130:16/little,Seq:32/little,_/binary>>->
            Previous=case get({ack,S}) of undefined->none; Old->Old end,
            true=yonder_motion:newer(Seq,Previous),put({ack,S},Seq);
        _->ok end,
    case B of <<Type:16/little,_/binary>>->B; _->next_type(S,Type) end.
wait(F)->wait(F,300).
wait(_,0)->error(wait_timeout);
wait(F,N)->case F() of true->ok; _->timer:sleep(10),wait(F,N-1) end.

%% Inspect the retained simulation values, never reload from PostgreSQL here.
height(Pid,XY)->try yonder_map:corner_height(yonder_terrain:get(XY,element(6,sys:get_state(Pid)))) catch throw:{terrain_missing,_}->missing end.
ground_has(Pid,Id)->maps:is_key(Id,element(16,sys:get_state(Pid))).

saturate()->case yonder_db_pool:submit(health) of
    {ok,_,_}->saturate(); {error,busy}->ok
end.

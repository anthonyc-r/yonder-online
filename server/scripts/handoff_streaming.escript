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
    Trees=maps:from_list([begin Id=Y*512+X+1,
        {Id,#{id=>Id,type=>0,stage=>2,tile_x=>X,tile_y=>Y,ox=>0.5,oy=>0.5,
            yaw=>0,scale=>128,planted_ms=>0,quality=>40.0,damage=>0}}
        end || X<-lists:seq(224,254,2),Y<-lists:seq(0,30,2)]),
    ok=yonder_map:save(Path,#{width=>512,height=>64,spawn=>{10.5,32.5,0.0},corners=>Corners,trees=>Trees}),
    ok=fixture_pg:prepare(Path),
    ok=fixture_pg:seed_player(yonder_player:new(<<"traveller">>,{255.8,32.5})),
    {ok,_}=application:ensure_all_started(yonder),
    try
        {ok,S}=gen_tcp:connect({127,0,0,1},ranch:get_port(yonder_tcp),[binary,{active,false}],2000),
        ok=gen_tcp:send(S,[yonder_proto:encode_client({handshake,yonder_proto:protocol_version()}),
            yonder_proto:encode_client({login,<<"traveller">>,<<"fixture">>})]),
        <<101:16/little,Id:64/little,_/binary>>=next_type(S,101),
        %% Overview and object pages have independent scheduling. Wait for
        %% initial streaming, then drain its reliable frames through a probe.
        next_type(S,136),
        InitialOwner=yonder_router:player(Id),
        wait(fun()->maps:get(jobs,gen_server:call(InitialOwner,stream_status))=:=0 end),
        ok=gen_tcp:send(S,yonder_proto:encode_client({probe,0})),next_type(S,131),
        #{trees:=TreeCount}=get(stream_counts),true=TreeCount>=256,
        {ok,West,_}=yonder_router:owner({0,0}),West=yonder_router:player(Id),
        Have=yonder_map:interest_chunks(255.8,32.5,512,64),
        Wanted=yonder_map:interest_chunks(256.5,32.5,512,64),
        put(retained,[K || K<-Have,lists:member(K,Wanted)]),
        %% Keep an unrelated future stream page unavailable in the source.
        %% Crossing must still save/transfer using the local terrain footprint.
        Held=make_ref(),Key={9,1},
        sys:replace_state(West,fun(State)->
            yonder_store_pg:forget_chunks([Key]),C=get(yonder_store_pg),
            false=lists:member(Key,maps:values(maps:get(terrain_reads,C))),
            ok=yonder_router:reserve(terrain,1),
            put(yonder_store_pg,C#{terrain_reads=>(maps:get(terrain_reads,C))#{Held=>Key}}),State
        end),
        cross(S,Id,1.5707963,1,{1,0}),
        sys:replace_state(West,fun(State)->C=get(yonder_store_pg),
            Key=maps:get(Held,maps:get(terrain_reads,C)),
            put(yonder_store_pg,C#{terrain_reads=>maps:remove(Held,maps:get(terrain_reads,C))}),
            ok=yonder_router:reserve(terrain,-1),State end),
        %% Reproduce destination admission under continuous loose-object
        %% refresh: one page outside the collision footprint and one inside.
        %% Both retain authoritative collision data. Neither refresh may gate
        %% the return handoff or force retained client chunks to restart.
        HeldObjects=[{make_ref(),{6,0}},{make_ref(),{7,1}}],
        sys:replace_state(West,fun(State)->C=get(yonder_store_pg),
            [begin true=maps:is_key(K,maps:get(object_chunks,C)),
                false=lists:member(K,maps:values(maps:get(object_reads,C))) end||{_,K}<-HeldObjects],
            ok=yonder_router:reserve(objects,2*41943040),
            put(yonder_store_pg,C#{object_reads=>maps:merge(maps:get(object_reads,C),maps:from_list(HeldObjects)),
                stale_objects=>maps:merge(maps:get(stale_objects,C,#{}),maps:from_list([{K,true}||{_,K}<-HeldObjects]))}),State end),
        cross(S,Id,-1.5707963,21,{0,0}),
        sys:replace_state(West,fun(State)->C=get(yonder_store_pg),
            [K=maps:get(R,maps:get(object_reads,C))||{R,K}<-HeldObjects],
            put(yonder_store_pg,C#{object_reads=>maps:without([R||{R,_}<-HeldObjects],maps:get(object_reads,C))}),
            ok=yonder_router:reserve(objects,-2*41943040),State end),
        gen_tcp:close(S),
        io:format("PASS handoff streaming: 256 trees retained across both region crossings; no retained chunk unload/restart or overview reload~n")
    after application:stop(yonder),fixture_pg:close() end.

cross(S,Id,Yaw,First,Region)->
    [begin ok=gen_tcp:send(S,yonder_proto:encode_client({move_intent,N,Yaw,1,0})),timer:sleep(40) end
        || N<-lists:seq(First,First+19)],
    ok=gen_tcp:send(S,yonder_proto:encode_client({move_intent,First+20,Yaw,0,0})),
    wait(fun()->case yonder_router:public(Id) of #{region:=R}->R=:=Region; _->false end end),
    Owner=yonder_router:player(Id),
    wait(fun()->maps:get(jobs,gen_server:call(Owner,stream_status))=:=0 end),
    %% Probe response drains the reliable stream frames queued before it.
    ok=gen_tcp:send(S,yonder_proto:encode_client({probe,First})),next_type(S,131).

next_type(S,Type)->
    {ok,<<N:32/little>>}=gen_tcp:recv(S,4,5000),{ok,B}=gen_tcp:recv(S,N,5000),
    inspect(B),
    case B of <<Type:16/little,_/binary>>->B; _->next_type(S,Type) end.
inspect(B)->
    case get(retained) of
        undefined->case yonder_proto:decode_frames(<<(byte_size(B)):32/little,B/binary>>) of
            {ok,[{object_page,_,_,_,#{trees:=Trees}}],<<>>}->
                Count=case get(stream_counts) of undefined->0; #{trees:=V}->V end,
                put(stream_counts,#{trees=>Count+length(Trees)});
            _->ok end;
        Retained->case B of
            <<118:16/little,X:16/little,Y:16/little>>->
                case lists:member({X,Y},Retained) of true->error({retained_chunk_unloaded,X,Y}); false->ok end;
            <<137:16/little,_:64,X:16/little,Y:16/little,_/binary>>->
                case lists:member({X,Y},Retained) of true->error({retained_chunk_restarted,X,Y}); false->ok end;
            <<103:16/little,_/binary>>->error(handoff_reset_world);
            <<136:16/little,_/binary>>->error(handoff_reloaded_overview);
            _->ok end
    end.
wait(F)->wait(F,300).
wait(_,0)->error(wait_timeout);
wait(F,N)->case F() of true->ok; _->timer:sleep(10),wait(F,N-1) end.

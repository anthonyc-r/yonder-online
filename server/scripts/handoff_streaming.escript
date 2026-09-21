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
        wait(fun()->yonder_streams:checkpoint(element(40,sys:get_state(InitialOwner)),Id)=:={[],false} end),
        ok=gen_tcp:send(S,yonder_proto:encode_client({probe,0})),next_type(S,131),
        #{trees:=TreeCount}=get(stream_counts),true=TreeCount>=256,
        {ok,West,_}=yonder_router:owner({0,0}),West=yonder_router:player(Id),
        Have=yonder_map:interest_chunks(255.8,32.5,512,64),
        Wanted=yonder_map:interest_chunks(256.5,32.5,512,64),
        put(retained,[K || K<-Have,lists:member(K,Wanted)]),
        cross(S,Id,1.5707963,1,{1,0}),
        cross(S,Id,-1.5707963,21,{0,0}),
        gen_tcp:close(S),
        io:format("PASS handoff streaming: 256 trees retained across both region crossings; no retained chunk unload/restart or overview reload~n")
    after application:stop(yonder),fixture_pg:close() end.

cross(S,Id,Yaw,First,Region)->
    [begin ok=gen_tcp:send(S,yonder_proto:encode_client({move_intent,N,Yaw,1,0})),timer:sleep(40) end
        || N<-lists:seq(First,First+19)],
    ok=gen_tcp:send(S,yonder_proto:encode_client({move_intent,First+20,Yaw,0,0})),
    wait(fun()->case yonder_router:public(Id) of #{region:=R}->R=:=Region; _->false end end),
    Owner=yonder_router:player(Id),
    wait(fun()->yonder_streams:checkpoint(element(40,sys:get_state(Owner)),Id)=:={[],false} end),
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

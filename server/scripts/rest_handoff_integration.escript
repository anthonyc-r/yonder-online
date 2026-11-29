#!/usr/bin/env escript
%%! +S 4:4
-mode(compile).
main([Directory])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
    ok=application:load(yonder),application:set_env(yonder,port,0),
    application:set_env(yonder,animals,#{spawn_budget=>0,retire_ms=>0}),
    Corners=maps:from_list([{{X,Y},{40,grass,20}}||X<-lists:seq(0,512),Y<-lists:seq(0,32)]),
    File=filename:join(Directory,"rest-handoff.ymap"),
    ok=yonder_map:save(File,#{width=>512,height=>32,spawn=>{255.8,16.5,0.0},corners=>Corners}),
    ok=fixture_pg:prepare(File),WestSeat=fixture_pg:allocate(item),EastSeat=fixture_pg:allocate(item),
    ok=fixture_pg:seed_player((yonder_player:new(<<"traveller">>,{255.8,16.5}))#{selected=>0,
        inventory=>[yonder_item:new(WestSeat,chair,80.0),yonder_item:new(EastSeat,chair,80.0)]}),
    ok=fixture_pg:seed_player(yonder_player:new(<<"neighbour">>,{256.1,16.5})),
    {ok,_}=application:ensure_all_started(yonder),
    try
        {Sock,Id}=login(<<"traveller">>),{OtherSock,Other}=login(<<"neighbour">>),
        West=yonder_router:player(Id),East=yonder_router:player(Other),true=West=/=East,
        {ok,_}=yonder_world:context_act(Id,2,{6,0,0,0,WestSeat}),
        %% Wait for the ordinary cross-region object invalidation to arrive.
        wait(fun()->case yonder_world:context_query(Other,7,{4,0,0,0,WestSeat}) of
            {ok,[{context_menu,7,As}]}->lists:keymember(1930,1,As);_->false end end),
        %% Both owners can start concurrently, but only one owns the chair.
        One=gen_server:send_request(West,{context_act,Id,1930,{4,0,0,0,WestSeat}}),
        Two=gen_server:send_request(East,{context_act,Other,1930,{4,0,0,0,WestSeat}}),
        Results=[gen_server:receive_response(R,5000)||R<-[One,Two]],
        true=length([ok||{reply,{ok,_}}<-Results])>=1,
        %% A competing eager age settlement may reject before either timer;
        %% regardless of admission order, exactly one posture can win.
        wait(fun()->maps:get(busy,player(Id),none)=:=none andalso maps:get(busy,player(Other),none)=:=none andalso
            length([P||P<-[Id,Other],yonder_rest:mode(player(P))=:=sitting])=:=1 end),
        1=length(yonder_rest:occupants(WestSeat)),
        [Winner]=[P||P<-[Id,Other],yonder_rest:mode(player(P))=:=sitting],
        {ok,_}=yonder_world:context_act(Winner,1932,{4,0,0,0,WestSeat}),
        {ok,_}=yonder_world:context_act(Id,1930,{4,0,0,0,WestSeat}),wait(fun()->yonder_rest:mode(player(Id))=:=sitting end),
        #{combat_life:=Life,rest_revision:=Before}=player(Id),
        %% Real TCP handoff preserves combat life, stands on movement and
        %% must still accept a later posture with a strictly newer revision.
        [begin gen_tcp:send(Sock,yonder_proto:encode_client({move_intent,N,1.5707963,1,0})),timer:sleep(40) end||N<-lists:seq(1,20)],
        ok=gen_tcp:send(Sock,yonder_proto:encode_client({move_intent,21,1.5707963,0,0})),
        wait(fun()->yonder_router:player(Id)=:=East end),
        #{combat_life:=Life,rest_revision:=After}=player(Id),true=After>Before,
        standing=yonder_rest:mode(player(Id)),[]=yonder_rest:occupants(WestSeat),
        {ok,_}=yonder_world:context_act(Id,2,{6,0,0,0,EastSeat}),
        {ok,_}=yonder_world:context_act(Id,1930,{4,0,0,0,EastSeat}),wait(fun()->yonder_rest:mode(player(Id))=:=sitting end),
        #{combat_life:=Life,rest_revision:=Final}=player(Id),true=Final>After,
        receive_posture(Sock,Id,Life,Final,EastSeat),
        gen_tcp:close(Sock),gen_tcp:close(OtherSock),
        io:format("PASS rest cross-region exclusive claim and TCP same-life handoff with monotonically newer posture~n")
    after application:stop(yonder),fixture_pg:close() end.
login(User)->
    {ok,S}=gen_tcp:connect({127,0,0,1},ranch:get_port(yonder_tcp),[binary,{active,false}],2000),
    ok=gen_tcp:send(S,[yonder_proto:encode_client({handshake,yonder_proto:protocol_version()}),yonder_proto:encode_client({login,User,<<"fixture">>})]),
    <<101:16/little,Id:64/little,_/binary>>=next_type(S,101),next_type(S,126),{S,Id}.
next_type(S,Type)->B=frame(S),case B of <<Type:16/little,_/binary>>->B;_->next_type(S,Type) end.
frame(S)->{ok,<<N:32/little>>}=gen_tcp:recv(S,4,5000),{ok,B}=gen_tcp:recv(S,N,5000),B.
receive_posture(S,Id,Life,Revision,Seat)->case frame(S) of
    <<163:16/little,Id:64/little,Life:64/little,Revision:64/little,1:8,Seat:64/little,_/binary>>->ok;
    _->receive_posture(S,Id,Life,Revision,Seat) end.
player(Id)->S=sys:get_state(yonder_router:player(Id),1000),
    [P]=[P||M<-tuple_to_list(S),is_map(M),{ok,P}<-[maps:find(Id,M)],is_map(P),maps:is_key(inventory,P)],P.
wait(F)->wait(F,600).
wait(_,0)->error(wait_timeout);
wait(F,N)->case F() of true->ok;_->timer:sleep(10),wait(F,N-1) end.

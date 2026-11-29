#!/usr/bin/env escript
%%! +S 4:4
-mode(compile).
main([Directory])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [code:add_patha(P) || P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Code}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Code),
    ok=application:load(yonder),application:set_env(yonder,port,0),
    application:set_env(yonder,animals,#{spawn_budget=>0,retire_ms=>0}),
    Path=filename:join(Directory,"fixture.ymap"),
    Corners=maps:from_list([{{X,Y},{-60,sand,-70}} || X<-lists:seq(0,32),Y<-lists:seq(0,32)]),
    [{Tx,Ty,Node}|_]=[{X,Y,yonder_underwater:node(X,Y,6.0)} || X<-lists:seq(4,24),Y<-lists:seq(4,24),yonder_underwater:node(X,Y,6.0)>0],
    ok=yonder_map:save(Path,#{width=>32,height=>32,spawn=>{Tx+0.5,Ty+0.5,0.0},corners=>Corners}),
    ok=fixture_pg:prepare(Path),
    Diver=yonder_player:new(<<"diver">>,{Tx+0.5,Ty+0.5}),
    ok=fixture_pg:seed_player(Diver#{swim_seconds=>9.95}),
    {ok,_}=application:ensure_all_started(yonder),
    try
        {S,Id}=login(<<"diver">>),
        Target={1,Tx,Ty,0,0},
        {error,_}=yonder_world:context_act(Id,2100,Target),
        drive(S,1,48,-127),
        wait(fun()->yonder_locomotion:mode(player(Id))=:=diving andalso depth(Id)< -4.0 end),
        wait(fun()->maps:get(swimming,maps:get(skills,player(Id)))>1.0 end),
        Z=depth(Id),timer:sleep(350),true=abs(depth(Id)-Z)<0.02,
        C0=maps:get(stamina,maps:get(condition,player(Id))),timer:sleep(300),
        true=maps:get(stamina,maps:get(condition,player(Id)))<C0,
        io:format("PASS TCP vertical input, automatic dive, expiry holds depth, stationary stamina and timed training~n"),
        {ok,_}=yonder_world:context_act(Id,2100,Target),
        Kind=yonder_underwater:resource(Node),
        wait(fun()->lists:any(fun(I)->maps:get(type,I)=:=Kind end,maps:get(inventory,player(Id))) end),
        {error,_}=yonder_world:context_act(Id,2100,Target),
        {ok,Saved}=fixture_pg:load_player(<<"diver">>),
        true=lists:any(fun(I)->maps:get(type,I)=:=Kind end,maps:get(inventory,Saved)),
        {ok,Until}=fixture_pg:cooldown({Tx,Ty}),true=Until>erlang:system_time(millisecond),
        true=maps:get(swimming,maps:get(skills,Saved))>1.0,
        io:format("PASS normal timed seabed gathering, durable inventory, skill and cooldown~n"),
        SavedZ=depth(Id),gen_tcp:close(S),wait(fun()->yonder_router:public(Id)=:=none end),
        {Again,Id}=login(<<"diver">>),
        wait(fun()->yonder_locomotion:mode(player(Id))=:=diving end),
        true=abs(depth(Id)-SavedZ)<0.02,
        true=lists:any(fun(I)->maps:get(type,I)=:=Kind end,maps:get(inventory,player(Id))),
        {error,_}=yonder_world:context_act(Id,2100,Target),
        drive(Again,100,55,127),wait(fun()->yonder_locomotion:mode(player(Id))=:=walking end),
        true=abs(depth(Id)-0.05)<0.001,
        Surface=maps:get(stamina,maps:get(condition,player(Id))),timer:sleep(1000),
        true=maps:get(stamina,maps:get(condition,player(Id)))>Surface,
        gen_tcp:close(Again),io:format("PASS reconnect preserves depth and finds; upward swim surfaces and recovers stamina~n"),
        io:format("PASS diving integration~n")
    after application:stop(yonder),fixture_pg:close() end.
depth(Id)->maps:get(z,maps:get(locomotion,player(Id))).
drive(S,Seq,N,V)->
    [begin ok=gen_tcp:send(S,yonder_proto:encode_client({move_intent,I,0.0,0,0,V})),timer:sleep(50) end||I<-lists:seq(Seq,Seq+N-1)],
    ok=gen_tcp:send(S,yonder_proto:encode_client({move_intent,Seq+N,0.0,0,0,0})).
player(Id)->
    Owner=yonder_router:player(Id),
    State=sys:get_state(Owner),
    %% Locate the player map by identity, rather than coupling to record offsets.
    [Players]=[M || M<-tl(tuple_to_list(State)),is_map(M),is_map(maps:get(Id,M,none)),maps:is_key(condition,maps:get(Id,M))],
    maps:get(Id,Players).
login(User)->
    {ok,S}=gen_tcp:connect({127,0,0,1},ranch:get_port(yonder_tcp),[binary,{active,false}],5000),
    ok=gen_tcp:send(S,[yonder_proto:encode_client({handshake,yonder_proto:protocol_version()}),yonder_proto:encode_client({login,User,<<"fixture">>})]),
    <<101:16/little,Id:64/little,_/binary>>=next_type(S,101),next_type(S,126),{S,Id}.
next_type(S,T)->next_type(S,T,erlang:monotonic_time(millisecond)+7000).
next_type(S,T,Deadline)->
    Ms=max(1,Deadline-erlang:monotonic_time(millisecond)),
    {ok,<<N:32/little>>}=gen_tcp:recv(S,4,Ms),{ok,B}=gen_tcp:recv(S,N,Ms),
    case B of <<T:16/little,_/binary>>->B;_->next_type(S,T,Deadline) end.
wait(F)->wait(F,500).
wait(_,0)->error(wait_timeout);
wait(F,N)->case try F() catch _:_ -> false end of true->ok;_->timer:sleep(10),wait(F,N-1) end.

#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).

main([Directory]) ->
    Root = filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true = code:add_patha(P) || P <- filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,FixtureCode}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",FixtureCode),
    {ok,[]} = file:list_dir(Directory),
    ok = file:set_cwd(Directory),
    ok = application:load(yonder),
    Path = filename:join(Directory,"fixture.ymap"),
    Corners = maps:from_list([{{X,Y},{40,grass,20}} || Y<-lists:seq(0,32),X<-lists:seq(0,32)]),
    ok = yonder_map:save(Path,#{width=>32,height=>32,spawn=>{10.5,10.5,0.0},corners=>Corners}),
    application:set_env(yonder,map_file,Path),
    application:set_env(yonder,port,0),
    ok = fixture_pg:prepare(Path),
    WideId = yonder_identity:entity(item,(1 bsl 32)+7),
    WideItem = yonder_item:new(WideId,hatchet,40.0),
    ok = fixture_pg:seed_player((yonder_player:new(<<"session">>,{10.5,10.5}))#{inventory=>[WideItem],selected=>0}),
    fixture_pg:close(),
    {ok,_} = application:ensure_all_started(yonder),
    check_registration(),
    World = whereis(yonder_world),
    try
        {ok,OldClient} = gen_tcp:connect({127,0,0,1},ranch:get_port(yonder_tcp),[binary,{active,false}],2000),
        ok = gen_tcp:send(OldClient,yonder_proto:encode_client({handshake,18})),
        <<114:16/little,_/binary>> = next_type(OldClient,114),
        {error,closed} = gen_tcp:recv(OldClient,0,1000),
        ok = sys:suspend(World),
        S = begin_login(<<"session">>),
        Joining = await_join(World,100),
        yonder_session:push(Joining,{log,<<"after initial state">>}),
        {error,timeout} = gen_tcp:recv(S,4,50),
        ok = sys:resume(World),
        <<111:16/little,0:8,1:16/little,WideId:64/little,_/binary>> = finish_login(S),
        <<113:16/little,_/binary>> = next_type(S,113),
        <<136:16/little,_/binary>> = next_type(S,136),
        <<137:16/little,_/binary>> = next_type(S,137),
        Motion = gen_server:call(World,motion_handle),
        ok = sys:suspend(World),
        %% Seventeen admitted calls (one dispatched, sixteen queued), three
        %% rejections. The following movement must reach ETS before world resume.
        ok = gen_tcp:send(S,[yonder_proto:encode_client({probe,N}) || N<-lists:seq(1,20)]),
        ok = gen_tcp:send(S,yonder_proto:encode_client({move_intent,123,0.0,1,0})),
        Session = await_motion(Motion,100),
        [<<_:16/little,_/binary>> = next_type(S,114) || _<-lists:seq(1,3)],
        {messages,Messages} = process_info(World,messages),
        1 = length([ok || {'$gen_call',_,{timed_action,_,{probe,_}}} <- Messages]),
        yonder_session:push(Session,{log,<<"responsive while waiting">>}),
        <<113:16/little,_/binary>> = next_type(S,113),
        ok = sys:resume(World),
        [begin <<131:16/little,N:64/little>> = next_type(S,131) end || N<-lists:seq(1,17)],
        ok = gen_tcp:send(S,yonder_proto:encode_client(drop_selected)),
        <<108:16/little,WideId:64/little,_/binary>> = next_type(S,108),
        %% Wait for a query round trip so pickup is submitted after drop state.
        ok = gen_tcp:send(S,yonder_proto:encode_client({probe,900})),
        <<131:16/little,900:64/little>> = next_type(S,131),
        ok = gen_tcp:send(S,yonder_proto:encode_client({context_act,5,{4,0,0,0,WideId}})),
        <<109:16/little,WideId:64/little>> = next_type(S,109),
        fragmented_input(S,Session),
        %% A hung request has a deadline even while TCP/movement remain live.
        ok = sys:suspend(World),
        ok = gen_tcp:send(S,yonder_proto:encode_client({probe,999})),
        closed = await_closed(S,erlang:monotonic_time(millisecond)+6500),
        ok = sys:resume(World),
        %% Process all previously sent calls/leaves before attempting a rejoin.
        _ = gen_server:call(World,motion_handle),
        S2 = login(), gen_tcp:close(S2),
        ok = sys:suspend(World),
        S3 = begin_login(<<"abandoned">>),
        Abandoned = await_join(World,100),
        Monitor = monitor(process,Abandoned),
        gen_tcp:close(S3),
        receive {'DOWN',Monitor,process,Abandoned,_} -> ok after 1000 -> error(blocked_join_disconnect) end,
        ok = sys:resume(World),
        _ = gen_server:call(World,motion_handle),
        S4 = begin_login(<<"abandoned">>), finish_login(S4), gen_tcp:close(S4),
        slow_output(),
        io:format("PASS asynchronous session FIFO, bounded admission, live movement/output, deadline and rejoin~n")
    after
        try sys:resume(World) catch _:_ -> ok end,
        application:stop(yonder)
    end;
main(_) -> error({usage,"EMPTY_TEMPORARY_DIRECTORY"}).

%% Force each byte through a separate driver message. This crosses several
%% active-N/passive boundaries with a partially decoded frame still retained.
fragmented_input(S,Session)->
    ok=inet:setopts(S,[{nodelay,true}]),
    1=erlang:trace(Session,true,['receive']),
    Frame=yonder_proto:encode_client({move_intent,1000,0.0,0,0}),
    try
        [begin ok=gen_tcp:send(S,<<Byte>>),
            receive {trace,Session,'receive',{tcp,_,<<Byte>>}}->ok
            after 1000->error(fragmented_input_stalled) end end || <<Byte>><=Frame],
        <<130:16/little,1000:32/little,_/binary>>=next_type(S,130)
    after erlang:trace(Session,false,['receive']) end,
    io:format("PASS fragmented input across bounded receive batches~n").

login() -> S = begin_login(<<"session">>), finish_login(S), S.
begin_login(User) ->
    {ok,S} = gen_tcp:connect({127,0,0,1},ranch:get_port(yonder_tcp),[binary,{active,false},{packet,0}],2000),
    ok = gen_tcp:send(S,[yonder_proto:encode_client({handshake,yonder_proto:protocol_version()}),
        yonder_proto:encode_client({login,User,<<"fixture">>})]),
    <<100:16/little,_/binary>> = next_type(S,100), S.
finish_login(S) ->
    <<101:16/little,LoginId:64/little,_Pose:16/binary>> = next_type(S,101),put(login_id,LoginId),
    <<103:16/little,_/binary>> = next_frame(S),
    <<122:16/little,_/binary>> = next_frame(S),
    <<111:16/little,_/binary>> = Inventory = next_frame(S),
    %% Newly created characters receive their guide between inventory and skills.
    Skills = case next_frame(S) of <<152:16/little,_/binary>> -> next_frame(S); Frame -> Frame end,
    <<112:16/little,_/binary>> = Skills,
    <<144:16/little,_/binary>> = next_frame(S),
    <<140:16/little,_/binary>> = next_frame(S),
    <<135:16/little,_/binary>> = next_frame(S),
    <<133:16/little,_/binary>> = next_frame(S),
    <<126:16/little,_/binary>> = next_frame(S),
    <<142:16/little,_/binary>> = next_frame(S), Inventory.
await_join(_,0) -> error(no_join_request);
await_join(World,N) ->
    {messages,Messages} = process_info(World,messages),
    case [Session || {'$gen_call',_,{regional_request,{session_join,Session,_}}} <- Messages] of
        [Session] -> Session;
        _ -> receive after 10 -> await_join(World,N-1) end
    end.
next_type(S,Type) ->
    case next_frame(S) of <<Type:16/little,_/binary>> = Payload -> Payload; _ -> next_type(S,Type) end.
next_frame(S) ->
    {ok,<<Length:32/little>>} = gen_tcp:recv(S,4,2000),
    {ok,Payload} = gen_tcp:recv(S,Length,2000), Payload.
await_motion(_,0) -> error(session_blocked_on_world);
await_motion(T,N) ->
    case ets:tab2list(T) of
        [{_,Session,123,_,1,0,0,_}] -> Session;
        _ -> receive after 10 -> await_motion(T,N-1) end
    end.
await_closed(S,Deadline) ->
    Remaining = Deadline-erlang:monotonic_time(millisecond),
    true = Remaining > 0,
    case gen_tcp:recv(S,0,Remaining) of
        {error,closed} -> closed;
        {ok,_} -> await_closed(S,Deadline);
        Other -> error({session_deadline,Other})
    end.

check_registration() ->
    Parent = self(), User = <<"registration">>,
    Workers = [spawn(fun() ->
        receive go -> ok end,
        Salt = <<N:128>>, Password = integer_to_binary(N),
        Hash = crypto:hash(sha256,<<Salt/binary,Password/binary>>),
        Parent!{registration,self(),yonder_store:register_account(User,Salt,Hash)}
    end) || N <- lists:seq(1,32)],
    [Pid!go || Pid <- Workers],
    Accounts = [receive {registration,Pid,Account} -> Account
        after 5000 -> error(registration_timeout) end || Pid <- Workers],
    [{ok,<<Winner:128>>,_}=Stored] = lists:usort(Accounts),
    Stored = yonder_store:get_account(User),
    [case N =:= Winner of
        true -> ok = yonder_auth:login(User,integer_to_binary(N));
        false -> {error,<<"Bad password">>} = yonder_auth:login(User,integer_to_binary(N))
    end || N <- lists:seq(1,32)],
    %% Concurrent same-password first logins all authenticate the winning row.
    Logins = [spawn(fun() -> receive go -> ok end,
        Parent!{registered,self(),yonder_auth:login(<<"samepassword">>,<<"fixture">>)}
    end) || _ <- lists:seq(1,16)],
    [Pid!go || Pid <- Logins],
    [receive {registered,Pid,ok} -> ok after 5000 -> error(login_race) end || Pid <- Logins],
    io:format("PASS concurrent registration preserves winning credentials~n").

%% Explicitly saturate a receiver's small negotiated window. A short idle
%% slow-reader load can fit entirely in kernel buffers and prove nothing.
slow_output()->
    {ok,S}=gen_tcp:connect({127,0,0,1},ranch:get_port(yonder_tcp),[binary,{active,false},{recbuf,1024}],2000),
    ok=gen_tcp:send(S,[yonder_proto:encode_client({handshake,yonder_proto:protocol_version()}),
        yonder_proto:encode_client({login,<<"slowoutput">>,<<"fixture">>})]),
    finish_login(S),#{session:=Pid}=yonder_router:public(get(login_id)),M=monitor(process,Pid),
    Flood=spawn(fun()->flood_output(Pid,binary:copy(<<"x">>,16000),400) end),
    try receive {'DOWN',M,process,Pid,_}->ok after 6000->error(slow_output_not_bounded) end
    after Flood!stop,gen_tcp:close(S),demonitor(M,[flush]) end,
    Healthy=begin_login(<<"healthyoutput">>),finish_login(Healthy),
    ok=gen_tcp:send(Healthy,yonder_proto:encode_client({probe,12345})),
    <<131:16/little,12345:64/little>>=next_type(Healthy,131),gen_tcp:close(Healthy),
    io:format("PASS bounded slow output and healthy successor session~n").
flood_output(_,_,0)->ok;
flood_output(Pid,Text,N)->
    case is_process_alive(Pid) of false->ok;true->
        yonder_session:push(Pid,{log,Text}),
        receive stop->ok after 5->flood_output(Pid,Text,N-1) end end.

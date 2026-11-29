#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory]) ->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true=code:add_patha(P) || P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Code}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Code),
    {ok,[]}=file:list_dir(Directory),ok=file:set_cwd(Directory),
    ok=application:load(yonder),application:set_env(yonder,port,0),
    Path=filename:join(Directory,"fixture.ymap"),
    Corners=maps:from_list([{{X,Y},{80,grass,20}} || Y<-lists:seq(0,32),X<-lists:seq(0,32)]),
    ok=yonder_map:save(Path,#{width=>32,height=>32,spawn=>{10.5,10.5,0.0},corners=>Corners}),
    ok=fixture_pg:prepare(Path),
    Inv=[yonder_item:new(fixture_pg:allocate(item),stick,40.0) || _<-lists:seq(1,2)],
    ok=fixture_pg:seed_player((yonder_player:new(<<"commands">>,{10.5,10.5}))#{inventory=>Inv,selected=>0}),
    CppInv=[yonder_item:new(fixture_pg:allocate(item),stick,40.0) || _<-lists:seq(1,2)],
    ok=fixture_pg:seed_player((yonder_player:new(<<"cpp_recovery">>,{10.5,10.5}))#{inventory=>CppInv,selected=>0}),
    {ok,_}=application:ensure_all_started(yonder),
    try
        real_client(),
        {S,Id,Revision}=login(),
        %% Aging saves must not invalidate a command whose item references
        %% have not changed, even when its revision update is still in transit.
        timer:sleep(20),
        %% Background aging is intentionally coalesced; an explicit read runs
        %% the eager inventory-settlement path without changing item references.
        {ok,_}=yonder_world:context_act(Id,1,{6,0,0,0,maps:get(id,hd(Inv))}),
        await_revision(Id,Revision,200),
        #{session:=OldSession}=yonder_router:public(Id),
        Drop=crypto:strong_rand_bytes(16),
        Wire=yonder_proto:encode_client({command,Drop,Revision,drop_selected}),
        ok=gen_tcp:send(S,Wire),
        %% Observe the economic result but deliberately discard its acknowledgement.
        first_drop(S,Drop),
        %% The successful mutation already finished the journal: no second
        %% completion write is required before its original caller is answered.
        [{command_completion_in_commit,CommittedReplies}]=ets:lookup(yonder_metrics,command_completion_in_commit),
        true=CommittedReplies>=1,
        gen_tcp:close(S),
        {S2,Id,_}=login(),
        %% An old connection's queued logout must not touch the rejoined actor.
        Owner=yonder_router:player(Id),Owner!{retry_logout,Id,OldSession},
        #{pending:=0}=gen_server:call(Owner,commit_status),
        #{session:=NewSession}=yonder_router:public(Id),true=NewSession=/=OldSession,
        ok=gen_tcp:send(S2,Wire),
        {1,_}=ack(S2,Drop),one_item(),
        %% A duplicate with changed content cannot mutate anything.
        ok=gen_tcp:send(S2,yonder_proto:encode_client({command,Drop,Revision,dig})),
        {2,_}=ack(S2,Drop),one_item(),
        Stale=crypto:strong_rand_bytes(16),
        ok=gen_tcp:send(S2,yonder_proto:encode_client({command,Stale,1,drop_selected})),
        {2,_}=ack(S2,Stale),one_item(),
        %% Successful commands without an economic write still finish durably.
        Select=crypto:strong_rand_bytes(16),SelectWire=yonder_proto:encode_client({command,Select,0,{select_item,0}}),
        ok=gen_tcp:send(S2,SelectWire),{1,_}=ack(S2,Select),
        ok=gen_tcp:send(S2,SelectWire),{1,_}=ack(S2,Select),
        %% Forage reservation retains the identity through its async continuation.
        Forage=crypto:strong_rand_bytes(16),ForageWire=yonder_proto:encode_client({command,Forage,0,forage}),
        ok=gen_tcp:send(S2,ForageWire),{0,_}=ack(S2,Forage),
        ok=gen_tcp:send(S2,ForageWire),{0,_}=ack(S2,Forage),
        ok=gen_tcp:send(S2,yonder_proto:encode_client({context_act,0,{1,0,0,0,0}})),
        {3,_}=ack(S2,Forage),
        ok=gen_tcp:send(S2,ForageWire),{3,_}=ack(S2,Forage),
        %% A pending timed command is interrupted by a world restart, never rerun.
        Timed=crypto:strong_rand_bytes(16),TimedWire=yonder_proto:encode_client({command,Timed,0,{context_act,4,{1,11,10,0,0}}}),
        ok=gen_tcp:send(S2,TimedWire),{0,_}=ack(S2,Timed),
        ok=supervisor:terminate_child(yonder_sup,yonder_world),
        {ok,_}=supervisor:restart_child(yonder_sup,yonder_world),gen_tcp:close(S2),
        {S3,Id,_}=login(),ok=gen_tcp:send(S3,TimedWire),{3,_}=ack(S3,Timed),
        ok=gen_tcp:send(S3,Wire),{1,_}=ack(S3,Drop),one_item(),
        %% The command result and reward commit in one transaction.
        Final=crypto:strong_rand_bytes(16),FinalWire=yonder_proto:encode_client({command,Final,0,{context_act,4,{1,10,11,0,0}}}),
        ok=gen_tcp:send(S3,FinalWire),{0,_}=ack(S3,Final),
        Seq=maps:get(action_seq,player(Id)),
        whereis(yonder_world)!{action_complete,Id,Seq},
        {1,_}=ack(S3,Final),
        {ok,Saved}=fixture_pg:load_player(<<"commands">>),
        ok=gen_tcp:send(S3,FinalWire),{1,_}=ack(S3,Final),
        {ok,Again}=fixture_pg:load_player(<<"commands">>),
        true=maps:get(inventory,Saved)=:=maps:get(inventory,Again),
        gen_tcp:close(S3),
        io:format("PASS durable TCP command replay, changed content, stale revision, cancellation, restart and timed completion~n")
    after application:stop(yonder),fixture_pg:close() end.
login()->
    {ok,S}=gen_tcp:connect({127,0,0,1},ranch:get_port(yonder_tcp),[binary,{active,false}],2000),
    ok=gen_tcp:send(S,[yonder_proto:encode_client({handshake,yonder_proto:protocol_version()}),
        yonder_proto:encode_client({login,<<"commands">>,<<"fixture">>})]),
    <<101:16/little,Id:64/little,_/binary>>=next_type(S,101),
    <<135:16/little,_/binary>>=next_type(S,135),
    <<133:16/little,Revision:64/little>>=next_type(S,133),
    next_type(S,126),{S,Id,Revision}.
next_type(S,Type)->
    {ok,<<N:32/little>>}=gen_tcp:recv(S,4,5000),{ok,B}=gen_tcp:recv(S,N,5000),
    case B of <<Type:16/little,_/binary>>->B; _->next_type(S,Type) end.
ack(S,Id)->
    case next_type(S,134) of <<134:16/little,Id:16/binary,Status:8,Revision:64/little>>->{Status,Revision}; _->ack(S,Id) end.
one_item()->{ok,#{inventory:=[_]}}=fixture_pg:load_player(<<"commands">>),ok.
player(Id)->
    [P]=[V || M<-tuple_to_list(sys:get_state(yonder_world)),is_map(M),
        {ok,V}<-[maps:find(Id,M)],is_map(V),maps:is_key(inventory,V)],P.

real_client()->
    case os:getenv("YONDER_CLIENT_RECOVERY_BIN") of
        false->ok;
        Path->
            Port=open_port({spawn_executable,Path},[binary,{line,1024},exit_status,use_stdio,stderr_to_stdout,{args,[integer_to_list(ranch:get_port(yonder_tcp))]}]),
            receive {Port,{data,{eol,<<"DROPPED">>}}}->ok after 6000->error(client_send_timeout) end,
            await_cpp_commit(200),true=port_command(Port,<<"reconnect\n">>),
            receive {Port,{data,{eol,<<"PASS real C++ client PostgreSQL recovery with lost acknowledgement">>}}}->ok;
                {Port,{data,{eol,Failure}}}->error({client_recovery_failed,Failure});
                {Port,{exit_status,Status}}->error({client_recovery_exit,Status})
                after 6000->error(client_recovery_timeout) end,
            receive {Port,{exit_status,0}}->ok after 1000->error(client_exit_timeout) end,
            {ok,#{inventory:=[_]}}=fixture_pg:load_player(<<"cpp_recovery">>),
            io:format("PASS real C++ client PostgreSQL recovery with lost acknowledgement~n")
    end.
await_cpp_commit(0)->error(client_commit_timeout);
await_cpp_commit(N)->case fixture_pg:load_player(<<"cpp_recovery">>) of
    {ok,#{inventory:=[_]}}->ok; _->timer:sleep(10),await_cpp_commit(N-1) end.

await_revision(_,_,0)->error(aging_revision_timeout);
await_revision(Id,Old,N)->
    Parent=self(),Ref=make_ref(),
    sys:replace_state(yonder_world,fun(S)->Parent!{Ref,yonder_store_pg:player_revision(Id)},S end),
    receive {Ref,Current} when Current>Old->ok;
        {Ref,_}->timer:sleep(5),await_revision(Id,Old,N-1) end.

first_drop(S,Id)->
    {ok,<<N:32/little>>}=gen_tcp:recv(S,4,5000),{ok,B}=gen_tcp:recv(S,N,5000),
    case B of
        <<111:16/little,_Slot:8,1:16/little,_/binary>>->ok;
        <<134:16/little,Id:16/binary,2:8,_/binary>>->error(aging_rejected_valid_command);
        _->first_drop(S,Id)
    end.

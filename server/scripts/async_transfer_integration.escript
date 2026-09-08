#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).

main([Directory]) ->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true=code:add_patha(P) || P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Code}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Code),
    {ok,[]}=file:list_dir(Directory),ok=file:set_cwd(Directory),
    ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
    Path=filename:join(Directory,"fixture.ymap"),
    Corners=maps:from_list([{{X,Y},{40,grass,20}} || Y<-lists:seq(0,32),X<-lists:seq(0,32)]),
    ok=yonder_map:save(Path,#{width=>32,height=>32,spawn=>{10.5,10.5,0.0},corners=>Corners}),
    ok=fixture_pg:prepare(Path),
    IA=fixture_pg:allocate(item),IB=fixture_pg:allocate(item),IC=fixture_pg:allocate(item),
    [ok=fixture_pg:seed_player((yonder_player:new(User,{10.5,10.5}))#{
        inventory=>[yonder_item:new(Item,stick,40.0)],selected=>0}) || {User,Item}<-[{<<"a">>,IA},{<<"b">>,IB},{<<"c">>,IC}]],
    {ok,Sup}=yonder_sup:start_link(),
    SA=spawn(fun sink/0),SB=spawn(fun sink/0),
    try
        {ok,A,_,_,_,_,_,_}=yonder_world:join(SA,<<"a">>),
        {ok,B,_,_,_,_,_,_}=yonder_world:join(SB,<<"b">>),
        Pool=whereis(yonder_db_pool),ok=sys:suspend(Pool),
        {RA,RB,Advanced}=try
            RefA=async(fun()->yonder_world:drop_selected(A) end),
            RefB=async(fun()->yonder_world:drop_selected(B) end),
            await_pending(2,100),
            no_reply(RefA),no_reply(RefB),
            [#{id:=IA}]=maps:get(inventory,player(A)),
            [#{id:=IB}]=maps:get(inventory,player(B)),
            {error,<<"Waiting for transfer storage">>}=yonder_world:select_item(A,0),
            %% A transitional synchronous writer must honor the same footprint.
            sys:replace_state(yonder_world,fun(State)->
                P=player_from_state(A,State),
                {error,conflict_in_flight}=yonder_store:commit_economy(yonder_economy:plan(P,P,[])),State
            end),
            yonder_world:move(A,0.0,1,0),yonder_world:move(B,0.0,1,0),
            receive after 100 -> ok end,
            PA=player(A),PB=player(B),
            true=maps:get(y,PA)>10.5,true=maps:get(y,PB)>10.5,
            %% Real session death keeps the old identity fenced until completion.
            exit(SB,kill),await_leaving(B,100),
            {error,<<"Already online">>}=yonder_world:join(self(),<<"b">>),
            {RefA,RefB,PA}
        after ok=sys:resume(Pool) end,
        {ok,Msgs}=reply(RA),{ok,_}=reply(RB),
        {inventory,Published}=lists:keyfind(inventory,1,Msgs),
        []=maps:get(inventory,Published),
        true=maps:get(y,Published)>=maps:get(y,Advanced),
        true=maps:get(last_condition_us,maps:get(condition,Published))>=
            maps:get(last_condition_us,maps:get(condition,Advanced)),
        {ok,B,Recovered,_,_,_,_,_}=yonder_world:join(self(),<<"b">>),
        []=maps:get(inventory,Recovered),
        %% Competing pickups cannot publish two owners of the same item.
        %% Pickup decay is still a synchronous preflight. Lock only the actor
        %% row so that preflight can finish and the transfer itself must wait.
        {ok,Lock}=epgsql:connect(yonder_db_config:connection()),
        {_,W}=get(fixture_pg),
        {ok,_,_}=epgsql:squery(Lock,"BEGIN"),
        {ok,_,_}=epgsql:equery(Lock,
            "SELECT id FROM yonder_entities WHERE world_id=$1 AND id=$2 FOR UPDATE",[W,A]),
        Take=try
            Ref=async(fun()->take(A,IB) end),await_pending(1,100),
            {error,<<"Transfer could not be saved; please try again">>}=take(B,IB),
            no_reply(Ref),Ref
        after {ok,_,_}=epgsql:squery(Lock,"COMMIT"),epgsql:close(Lock) end,
        {ok,_}=reply(Take),
        {ok,#{inventory:=[#{id:=IB}]}}=fixture_pg:load_player(<<"a">>),
        {ok,#{inventory:=[]}}=fixture_pg:load_player(<<"b">>),
        #{pending:=0,bytes:=0,resources:=0}=gen_server:call(yonder_world,commit_status),
        lost_completion(A,IA,IB),
        death_during_transfer(IC),
        io:format("PASS asynchronous transfers: concurrent admission, movement, writer fences, disconnect recovery, contested pickup and uncertain replay recovery~n")
    after
        exit(SA,kill),exit(SB,kill),unlink(Sup),M=monitor(process,Sup),exit(Sup,shutdown),
        receive {'DOWN',M,process,Sup,_}->ok after 5000->error(shutdown_timeout) end,
        fixture_pg:close()
    end.

sink() -> receive _ -> sink() end.
async(Fun) -> Parent=self(),Ref=make_ref(),spawn(fun()->Parent!{Ref,catch Fun()} end),Ref.
reply(Ref) -> receive {Ref,Reply}->Reply after 5000->error(reply_timeout) end.
no_reply(Ref) -> receive {Ref,Reply}->error({premature_reply,Reply}) after 0->ok end.
take(Id,Item) -> yonder_world:context_act(Id,5,{4,0,0,0,Item}).
await_pending(_,0) -> error(pending_timeout);
await_pending(N,Left) ->
    case gen_server:call(yonder_world,commit_status,500) of
        #{pending:=N}->ok;
        _->receive after 5->await_pending(N,Left-1) end
    end.
await_leaving(_,0) -> error(leave_timeout);
await_leaving(Id,Left) ->
    case player(Id) of #{leaving:=true}->ok; _->receive after 5->await_leaving(Id,Left-1) end end.
player(Id) -> player_from_state(Id,sys:get_state(yonder_world,500)).
player_from_state(Id,State) ->
    [Player]=[P || M<-tuple_to_list(State),is_map(M),{ok,P}<-[maps:find(Id,M)],
        is_map(P),maps:is_key(inventory,P)],Player.

%% Lose a committed response while preserving the live owner and its gate.
%% Retry must reuse the saved request; replay must reload, never apply the plan.
lost_completion(A,IA,IB) ->
    Pool=whereis(yonder_db_pool),World=whereis(yonder_world),M=monitor(process,World),
    ok=sys:suspend(Pool),
    Call=try
        R=async(fun()->yonder_world:context_act(A,2,{6,0,0,0,IB}) end),
        await_pending(1,100),ok=sys:suspend(World),R
    after ok=sys:resume(Pool) end,
    try
        sys:replace_state(World,fun(State)->
            receive
                {yonder_db,Ref,{ok,_,committed}} ->
                    {noreply,Next}=yonder_world:handle_info({yonder_db,Ref,{error,outcome_unknown}},State),
                    #{pending:=1,in_flight:=0}=yonder_store_pg:commit_status(),
                    true=yonder_store_pg:pending_player(A),Next
            after 3000->error(missing_committed_response)
            end
        end)
    after ok=sys:resume(World) end,
    receive {'DOWN',M,process,World,storage_replay_requires_reload}->ok
        after 4000->error(missing_replay_reload) end,
    {'EXIT',_}=reply(Call),
    await_world(World,200),
    {ok,A,Recovered,_,_,_,_,_}=yonder_world:join(self(),<<"a">>),
    []=maps:get(inventory,Recovered),
    {_,_,Ground}=fixture_pg:load_world(),
    [IA,IB]=lists:sort(maps:keys(Ground)),
    #{pending:=0}=gen_server:call(yonder_world,commit_status).
await_world(Old,0) -> error({world_restart_timeout,Old});
await_world(Old,Left) ->
    case whereis(yonder_world) of
        P when is_pid(P),P=/=Old -> _=gen_server:call(P,commit_status),ok;
        _ -> receive after 10->await_world(Old,Left-1) end
    end.

death_during_transfer(Item) ->
    Session=spawn(fun sink/0),
    try
        {ok,Id,_,_,_,_,_,_}=yonder_world:join(Session,<<"c">>),
        Pool=whereis(yonder_db_pool),ok=sys:suspend(Pool),
        Call=try
            R=async(fun()->yonder_world:drop_selected(Id) end),await_pending(1,100),
            {error,<<"Death could not be saved; recovery will retry">>}=yonder_world:kill(<<"c">>),
            true=maps:get(pending_death,player(Id)),no_reply(R),R
        after ok=sys:resume(Pool) end,
        {ok,_}=reply(Call),
        await_respawn(Id,200),
        {ok,#{inventory:=[]}}=fixture_pg:load_player(<<"c">>),
        {_,_,Ground}=fixture_pg:load_world(),
        true=maps:is_key(Item,Ground),
        [Corpse]=[I || I<-maps:values(Ground),maps:get(type,I)=:=corpse],
        []=yonder_item:contents(Corpse)
    after exit(Session,kill) end.
await_respawn(_,0) -> error(respawn_timeout);
await_respawn(Id,Left) ->
    case maps:get(pending_death,player(Id),false) of
        false -> ok;
        true -> receive after 10->await_respawn(Id,Left-1) end
    end.

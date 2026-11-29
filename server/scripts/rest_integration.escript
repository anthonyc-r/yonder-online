#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
    ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
    Corners=maps:from_list([{{X,Y},{40,grass,20}}||X<-lists:seq(0,32),Y<-lists:seq(0,32)]),
    Path=filename:join(Directory,"rest.ymap"),ok=yonder_map:save(Path,#{width=>32,height=>32,spawn=>{10.5,10.5,0.0},corners=>Corners}),
    ok=fixture_pg:prepare(Path),Chair=fixture_pg:allocate(item),Bed=fixture_pg:allocate(item),
    P0=yonder_player:new(<<"a">>,{10.5,10.5}),
    ok=fixture_pg:seed_player(P0#{inventory=>[yonder_item:new(Chair,chair,80.0),yonder_item:new(Bed,bed,80.0)],selected=>0}),
    [ok=fixture_pg:seed_player(yonder_player:new(U,{10.5,10.5}))||U<-[<<"b">>,<<"c">>]],
    {ok,Sup}=yonder_sup:start_link(),Parent=self(),SB=spawn(fun()->sink(Parent,b) end),SC=spawn(fun()->sink(Parent,c) end),
    try
        {ok,A,_,_,_,_,_,_}=yonder_world:join(self(),<<"a">>),
        {ok,B,_,_,_,_,_,_}=yonder_world:join(SB,<<"b">>),
        {ok,_}=act(A,2,6,Chair),
        {ok,[{context_menu,7,Actions}]}=yonder_world:context_query(A,7,{4,0,0,0,Chair}),true=lists:keymember(1930,1,Actions),
        Skills=maps:get(skills,player(A)),
        {ok,Start}=act(A,1930,4,Chair),{action_started,1930,Ms,<<"Sit">>}=lists:keyfind(action_started,1,Start),true=Ms>=1000,
        await(fun()->yonder_rest:mode(player(A))=:=sitting end),
        Sat=player(A),none=maps:get(busy,Sat),Skills=maps:get(skills,Sat),
        0.455=maps:get(height,maps:get(rest,Sat)),4.05=maps:get(z,maps:get(locomotion,Sat)),
        Revision=maps:get(rest_revision,Sat),Seq=maps:get(action_seq,Sat),
        %% Duplicate completion cannot create a second claim or new pose revision.
        yonder_router:player(A)!{action_complete,A,Seq},timer:sleep(30),Revision=maps:get(rest_revision,player(A)),
        1=length(yonder_rest:occupants(Chair)),
        {error,<<"That furniture is occupied">>}=act(B,1930,4,Chair),
        yonder_world:move(A,1.2,0,0),timer:sleep(100),sitting=yonder_rest:mode(player(A)),
        %% New observers must receive the rest state even though XY stays still.
        {ok,C,_,_,_,_,_,_}=yonder_world:join(SC,<<"c">>),
        receive {c,{push,{player_posture,A,_,Revision,1,Chair,0,_,_}}}->ok after 3000->error(missing_observer_posture) end,
        %% Ordinary stationary recovery uses the existing condition clock.
        _=yonder_world:set_condition(<<"a">>,stamina,20.0),Before=maps:get(stamina,maps:get(condition,player(A))),
        timer:sleep(500),After=maps:get(stamina,maps:get(condition,player(A))),true=After>Before,
        yonder_world:move(A,0.0,1,0),await(fun()->yonder_rest:mode(player(A))=:=standing end),yonder_world:move(A,0.0,0,0),
        []=yonder_rest:occupants(Chair),
        %% Input during entry cancels the real timer, including late delivery.
        {ok,_}=act(A,1930,4,Chair),yonder_world:move(A,0.0,1,0),
        await(fun()->maps:get(busy,player(A),none)=:=none end),yonder_world:move(A,0.0,0,0),timer:sleep(1300),
        standing=yonder_rest:mode(player(A)),[]=yonder_rest:occupants(Chair),
        %% A movement cancellation during a pending read-checked commit must not
        %% resurrect rest when PostgreSQL replies later.
        {ok,_}=act(A,1930,4,Chair),Pool=whereis(yonder_db_pool),ok=sys:suspend(Pool),
        try await(fun()->maps:is_key(rest_pending,player(A)) end),
            yonder_world:move(A,0.0,1,0),await(fun()->not maps:is_key(rest_pending,player(A)) end),
            yonder_world:move(A,0.0,0,0)
        after ok=sys:resume(Pool) end,
        await(fun()->maps:get(pending,gen_server:call(yonder_router:player(A),commit_status))=:=0 end),
        standing=yonder_rest:mode(player(A)),[]=yonder_rest:occupants(Chair),
        %% Taking the actual support wakes its occupant and releases its slot.
        {ok,_}=act(A,1930,4,Chair),await(fun()->yonder_rest:mode(player(A))=:=sitting end),
        {ok,_}=act(B,5,4,Chair),await(fun()->yonder_rest:mode(player(A))=:=standing end),[]=yonder_rest:occupants(Chair),
        {ok,_}=act(B,2,6,Chair),{ok,_}=act(B,1930,4,Chair),await(fun()->yonder_rest:mode(player(B))=:=sitting end),
        exit(SB,kill),await(fun()->yonder_router:public(B)=:=none end),[]=yonder_rest:occupants(Chair),
        SB2=spawn(fun()->sink(Parent,b2) end),
        {ok,B,Rejoined,_,_,_,_,_}=yonder_world:join(SB2,<<"b">>),standing=yonder_rest:mode(Rejoined),
        %% Incoming combat wakes a sitting target before defence resolution.
        {ok,_}=act(C,1930,4,Chair),await(fun()->yonder_rest:mode(player(C))=:=sitting end),
        {ok,_}=yonder_world:context_act(B,743,{5,0,0,0,C}),
        await(fun()->yonder_rest:mode(player(C))=:=standing end),
        {error,_}=act(C,1930,4,Chair),
        {ok,_}=act(B,0,4,Chair),
        %% Sleeping is a real timed pose. Death clears it before respawn.
        {ok,_}=act(A,2,6,Bed),{ok,_}=act(A,1931,4,Bed),await(fun()->yonder_rest:mode(player(A))=:=sleeping end),
        dead=yonder_world:kill(<<"a">>),await(fun()->maps:get(pending_death,player(A),false) end),
        standing=yonder_rest:mode(player(A)),[]=yonder_rest:occupants(Bed),
        exit(SB2,kill),
        io:format("PASS rest live timers, exclusive occupancy, observer join, recovery, duplicate delivery, movement/pending-commit cancellation, support take, disconnect/rejoin, incoming combat and death~n")
    after exit(SB,kill),exit(SC,kill),unlink(Sup),Ref=monitor(process,Sup),exit(Sup,shutdown),
        receive {'DOWN',Ref,process,Sup,_}->ok after 5000->error(shutdown_timeout) end,fixture_pg:close() end.
act(P,A,Kind,I)->yonder_world:context_act(P,A,{Kind,0,0,0,I}).
sink(Parent,Label)->receive M->Parent!{Label,M},sink(Parent,Label) end.
player(Id)->S=sys:get_state(yonder_router:player(Id),1000),
    [P]=[P||M<-tuple_to_list(S),is_map(M),{ok,P}<-[maps:find(Id,M)],is_map(P),maps:is_key(inventory,P)],P.
await(F)->await(F,600).
await(_,0)->error(await_timeout);
await(F,N)->case F() of true->ok;_->timer:sleep(10),await(F,N-1) end.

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
    C = maps:from_list([{{X,Y},{case X>=24 of true->-40;false->80 end,grass,-40}} || Y<-lists:seq(0,32),X<-lists:seq(0,32)]),
    ok = yonder_map:save(Path,#{width=>32,height=>32,spawn=>{10.1,10.1,0.0},corners=>C}),
    application:set_env(yonder,map_file,Path), ok = fixture_pg:prepare(Path),
    Child = yonder_item:new(fixture_pg:next_item_id(),rock,40.0),
    Bag = yonder_item:make_corpse(fixture_pg:next_item_id(),<<"bag">>,[Child],erlang:system_time(millisecond)),
    User = <<"mortal">>, P = (yonder_player:new(User,{20.1,10.1}))#{inventory=>[Bag],selected=>0,playtime_ms=>86400000},
    ok = fixture_pg:save_player(P), {ok,Sup} = yonder_sup:start_link(),
    try
        {ok,Id,_,_,_,_,_,_} = yonder_world:join(self(),User),
        {ok,_} = yonder_world:context_act(Id,6,{6,0,0,0,maps:get(id,Bag)}),
        {ok,Saved} = fixture_pg:load_player(User), flush(),
        dead = yonder_world:kill(User),
        receive {push,{player_died,0,false,_,_,_}} -> ok after 1000 -> error(missing_death_prompt) end,
        {ok,Denied}=gen_server:call(yonder_world,{respawn,Id,body}),true=lists:keymember(error,1,Denied),
        #{x:=20.1,y:=10.1}=gen_server:call(yonder_world,{combat_status,Id}),
        {error,<<"You died. Confirm respawn to continue.">>} = yonder_world:drop_selected(Id),
        %% Condition ticks and repeated death signals must not bypass OK.
        dead = yonder_world:kill(User),
        sys:replace_state(yonder_world,fun(State) ->
            {noreply,New} = yonder_world:handle_info({condition_tick,Id},State), New
        end),
        0 = map_size(ground()),
        receive {push,{player_respawned,_,_,_,_}} -> error(automatic_respawn) after 100 -> ok end,
        fixture_pg:fault_player(User),
        {ok,[]} = gen_server:call(yonder_world,{respawn,Id}),
        0 = map_size(ground()),
        receive
            {push,{item_spawned,_}} -> error(premature_corpse);
            {push,{player_respawned,_,_,_,_}} -> error(premature_respawn);
            {push,{container_closed,_}} -> error(premature_close)
        after 0 -> ok end,
        {error,<<"Waiting for recovery storage">>} = yonder_world:drop_selected(Id),
        Next = fixture_pg:peek_item_id(),
        {error,<<"Waiting for recovery storage">>} = yonder_world:kill(User),
        Next = fixture_pg:peek_item_id(),
        ok = fixture_pg:save_player(Saved#{username=>User}),
        receive {push,{player_respawned,SpawnX,SpawnY,_,_}} ->
            true = abs(SpawnX-10.1)<0.001 andalso abs(SpawnY-10.1)<0.001
        after 3000 -> error(retry_timeout) end,
        %% Late/double confirmations cannot create another corpse.
        {ok,[]} = gen_server:call(yonder_world,{respawn,Id}),
        receive {push,{container_closed,_}} -> ok after 1000 -> error(container_still_open) end,
        {ok,#{inventory:=[],selected:=none}} = fixture_pg:load_player(User),
        [Corpse] = maps:values(ground()),
        [BagAfter] = yonder_item:contents(Corpse), [ChildAfter] = yonder_item:contents(BagAfter),
        true = maps:get(id,Bag) =:= maps:get(id,BagAfter),
        true = maps:get(id,Child) =:= maps:get(id,ChildAfter),
        sys:replace_state(yonder_world,fun(State) ->
            {noreply,New} = yonder_world:handle_info({condition_tick,Id},State), New
        end),
        1 = map_size(ground()),
        Offline = (yonder_player:new(<<"offline">>,{11.1,10.1}))#{inventory=>[yonder_item:new(fixture_pg:next_item_id(),stick,40.0)],selected=>0,playtime_ms=>86400000},
        ok = fixture_pg:save_player(Offline), dead = yonder_world:kill(<<"offline">>),
        {ok,#{inventory:=[]}} = fixture_pg:load_player(<<"offline">>),
        2 = map_size(ground()),
        rollback(),
        %% Logout/rejoin must keep the confirmation pending.
        dead = yonder_world:kill(User),
        yonder_world:leave(Id), await_leave(User,200),
        {ok,Id,Waiting,_,_,_,_,_} = yonder_world:join(self(),User),
        true = maps:get(awaiting_respawn,Waiting),
        true = maps:get(pending_death,Waiting),
        ok = supervisor:terminate_child(Sup,yonder_world), {ok,_} = supervisor:restart_child(Sup,yonder_world),
        {ok,Id,Recovered,_,_,_,_,_} = yonder_world:join(self(),User),
        true = maps:get(awaiting_respawn,Recovered),
        {ok,[]} = gen_server:call(yonder_world,{respawn,Id}),
        await_commits(200),
        3 = map_size(ground()),
        beginner_respawn(),
        water_body_respawn(),
        delayed_body_respawn(),
        io:format("PASS atomic online/offline death, paced recovery, nested identities and restart persistence~n")
    after
        unlink(Sup), Ref = monitor(process,Sup), exit(Sup,shutdown),
        receive {'DOWN',Ref,process,Sup,_} -> ok after 5000 -> error(shutdown_timeout) end,
        fixture_pg:close()
    end.
ground()->ground(3).
ground(Retries)->case fixture_pg:load_world() of
    {rollback,{badmatch,{error,revision_conflict}}} when Retries>0->timer:sleep(5),ground(Retries-1);
    {_,_,G}->G
end.
beginner_respawn()->
    User= <<"newcomer">>,
    Rope=yonder_item:new(fixture_pg:next_item_id(),rope,40.0,1.0),
    Axe=(yonder_item:new(fixture_pg:next_item_id(),metal_axe,30.0))#{damage=>37.0},
    Candle=(yonder_item:new(fixture_pg:next_item_id(),candle,10.0))#{fuel_ms=>123456,lit=>false,damage=>19.0},
    Bag=yonder_item:make_corpse(fixture_pg:next_item_id(),<<"bag">>,[Candle],erlang:system_time(millisecond)),
    Equipment=(yonder_equipment:empty())#{main_hand=>maps:get(id,Axe)},
    ok=fixture_pg:save_player((yonder_player:new(User,{12.5,10.5}))#{
        inventory=>[Rope,Axe,Bag],selected=>1,equipment=>Equipment}),
    {ok,Id,_,_,_,_,_,_}=yonder_world:join(self(),User),
    flush(),dead=yonder_world:kill(User),
    receive {push,{player_died,Remaining,true,Explanation,_,<<>>}}->
        true=Remaining>0,true=byte_size(Explanation)>0
    after 1000->error(missing_protection_details) end,
    %% The pending choice and its frozen eligibility survive reconnect.
    yonder_world:leave(Id),await_leave(User,200),
    {ok,Id,Waiting,_,_,_,_,_}=yonder_world:join(self(),User),
    true=maps:get(awaiting_respawn,Waiting),
    true=maps:get(remaining_ms,maps:get(death_info,Waiting))>0,
    {ok,Before}=fixture_pg:load_player(User),Items=maps:get(inventory,Before),
    OldGround=ground(),
    {ok,[]}=gen_server:call(yonder_world,{respawn,Id,body}),await_commits(200),
    {ok,After}=fixture_pg:load_player(User),
    []=maps:get(inventory,After),none=maps:get(selected,After),
    true=yonder_equipment:empty()=:=maps:get(equipment,After),
    true=abs(maps:get(x,After)-12.5)<0.001,
    false=maps:get(awaiting_respawn,After,false),
    true=yonder_condition:total_damage(maps:get(condition,After))<0.001,
    true=maps:get(playtime_ms,After)>0,
    true=maps:get(playtime_ms,After)>=maps:get(playtime_ms,Before),
    [Corpse]=maps:values(maps:without(maps:keys(OldGround),ground())),
    true=Items=:=yonder_item:contents(Corpse),4=map_size(ground()),
    {ok,[]}=gen_server:call(yonder_world,{respawn,Id,body}),await_commits(200),
    {ok,#{inventory:=[]}}=fixture_pg:load_player(User),4=map_size(ground()),
    yonder_world:leave(Id),await_leave(User,200),
    {ok,Id,Rejoined,_,_,_,_,_}=yonder_world:join(self(),User),
    false=maps:get(awaiting_respawn,Rejoined,false),[]=maps:get(inventory,Rejoined),
    %% The body is nearby and its original gear can be collected normally.
    Cid=maps:get(id,Corpse),
    {ok,_}=yonder_world:context_act(Id,6,{4,0,0,0,Cid}),
    {ok,_}=gen_server:call(yonder_world,{container_command,Id,2,Cid,maps:get(id,Axe)}),
    await_commits(200),{ok,Collected}=fixture_pg:load_player(User),
    [TakenAxe]=maps:get(inventory,Collected),
    true=maps:get(id,Axe)=:=maps:get(id,TakenAxe),
    %% Ordinary spawn uses the same corpse flow and grants no new starter kit.
    dead=yonder_world:kill(User),
    {ok,[]}=gen_server:call(yonder_world,{respawn,Id}),await_commits(200),
    {ok,#{inventory:=[]}}=fixture_pg:load_player(User),5=map_size(ground()),
    io:format("PASS protected body respawn creates one normal corpse with original nested gear; reconnect, duplicate and collection safe~n").
water_body_respawn()->
    User= <<"waterbody">>,Item=yonder_item:new(fixture_pg:next_item_id(),rope,40.0),
    ok=fixture_pg:save_player((yonder_player:new(User,{30.5,10.5}))#{inventory=>[Item],selected=>0}),
    {ok,Id,_,_,_,_,_,_}=yonder_world:join(self(),User),flush(),
    BeforeGround=ground(),dead=yonder_world:kill(User),
    receive {push,{player_died,Remaining,true,_,_,<<>>}}->true=Remaining>0
    after 1000->error(missing_water_body_details) end,
    {ok,[]}=gen_server:call(yonder_world,{respawn,Id,body}),await_commits(200),
    {ok,After}=fixture_pg:load_player(User),[]=maps:get(inventory,After),
    true=abs(maps:get(x,After)-30.5)<0.001,
    [Corpse]=maps:values(maps:without(maps:keys(BeforeGround),ground())),
    [Stored]=yonder_item:contents(Corpse),true=maps:get(id,Item)=:=maps:get(id,Stored),
    false=maps:is_key(locomotion,After),
    io:format("PASS protected water respawn uses body location with belongings in its corpse~n").
delayed_body_respawn()->
    User= <<"delayedbody">>,
    Dropped=yonder_item:new(fixture_pg:next_item_id(),stick,40.0),
    Kept=yonder_item:new(fixture_pg:next_item_id(),rock,40.0),
    ok=fixture_pg:save_player((yonder_player:new(User,{15.5,10.5}))#{inventory=>[Dropped,Kept],selected=>0}),
    {ok,Id,_,_,_,_,_,_}=yonder_world:join(self(),User),await_commits(200),flush(),
    BeforeGround=ground(),Pool=whereis(yonder_db_pool),ok=sys:suspend(Pool),
    Ref=make_ref(),RespawnRef=make_ref(),Parent=self(),
    try
        spawn(fun()->Parent!{Ref,yonder_world:drop_selected(Id)} end),
        await_pending(1,200),
        dead=yonder_world:kill(User),
        spawn(fun()->Parent!{RespawnRef,gen_server:call(yonder_world,{respawn,Id,body})} end)
    after ok=sys:resume(Pool) end,
    receive {Ref,{ok,_}}->ok after 3000->error(delayed_transfer_timeout) end,
    receive {RespawnRef,{ok,[]}}->ok after 3000->error(delayed_respawn_request_timeout) end,
    receive {push,{player_respawned,X,Y,_,_}}->
        true=abs(X-15.5)<0.001,true=abs(Y-10.5)<0.001
    after 4000->error(body_retry_after_transfer_timeout) end,
    await_commits(200),{ok,#{inventory:=[]}}=fixture_pg:load_player(User),
    Added=maps:values(maps:without(maps:keys(BeforeGround),ground())),
    [Corpse]=[I||I<-Added,maps:get(type,I)=:=corpse],
    [Stored]=yonder_item:contents(Corpse),true=maps:get(id,Kept)=:=maps:get(id,Stored),
    true=lists:any(fun(I)->maps:get(id,I)=:=maps:get(id,Dropped) end,Added),
    io:format("PASS body respawn waits for an in-flight inventory transfer~n").
await_pending(_,0)->error(pending_timeout);
await_pending(N,Left)->case gen_server:call(yonder_world,commit_status) of
    #{pending:=N}->ok;_->timer:sleep(5),await_pending(N,Left-1) end.
flush() -> receive {push,_} -> flush() after 0 -> ok end.
rollback() ->
    Item = yonder_item:new(fixture_pg:next_item_id(),stick,40.0),
    P = (yonder_player:new(<<"death_rollback">>,{10.1,10.1}))#{inventory=>[Item],selected=>0},
    ok = fixture_pg:save_player(P),
    C = (yonder_item:make_corpse(fixture_pg:next_item_id(),<<"rollback">>,[Item],erlang:system_time(millisecond)))#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5},
    Cid = maps:get(id,C),
    Plan = (yonder_economy:plan(P,maps:remove(skills,P#{inventory=>[],selected=>none}),[]))#{
        expected_ground=>[{Cid,absent}],ground=>[{put,C}]},
    {error,_} = fixture_pg:commit_economy(Plan),
    false = maps:is_key(Cid,ground()), {ok,#{inventory:=[_]}} = fixture_pg:load_player(<<"death_rollback">>).

await_commits(0)->error(pending_decay);
await_commits(N)->case gen_server:call(yonder_world,commit_status) of #{pending:=0}->ok; _->timer:sleep(5),await_commits(N-1) end.

await_leave(_,0)->error(logout_timeout);
await_leave(User,N)->case ets:lookup(yonder_player_names,User) of
    []->ok; _->timer:sleep(10),await_leave(User,N-1) end.

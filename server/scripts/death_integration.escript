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
    C = maps:from_list([{{X,Y},{80,grass,20}} || Y<-lists:seq(0,32),X<-lists:seq(0,32)]),
    ok = yonder_map:save(Path,#{width=>32,height=>32,spawn=>{10.1,10.1,0.0},corners=>C}),
    application:set_env(yonder,map_file,Path), ok = fixture_pg:prepare(Path),
    Child = yonder_item:new(fixture_pg:next_item_id(),rock,40.0),
    Bag = yonder_item:make_corpse(fixture_pg:next_item_id(),<<"bag">>,[Child],erlang:system_time(millisecond)),
    User = <<"mortal">>, P = (yonder_player:new(User,{10.1,10.1}))#{inventory=>[Bag],selected=>0},
    ok = fixture_pg:save_player(P), {ok,Sup} = yonder_sup:start_link(),
    try
        {ok,Id,_,_,_,_,_,_} = yonder_world:join(self(),User),
        {ok,_} = yonder_world:context_act(Id,6,{6,0,0,0,maps:get(id,Bag)}),
        {ok,Saved} = fixture_pg:load_player(User), flush(),
        fixture_pg:fault_player(User),
        {error,<<"Death could not be saved; recovery will retry">>} = yonder_world:kill(User),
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
        receive {push,{player_respawned,_,_,_,_}} -> ok after 3000 -> error(retry_timeout) end,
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
        Offline = (yonder_player:new(<<"offline">>,{11.1,10.1}))#{inventory=>[yonder_item:new(fixture_pg:next_item_id(),stick,40.0)],selected=>0},
        ok = fixture_pg:save_player(Offline), dead = yonder_world:kill(<<"offline">>),
        {ok,#{inventory:=[]}} = fixture_pg:load_player(<<"offline">>),
        2 = map_size(ground()),
        rollback(),
        ok = supervisor:terminate_child(Sup,yonder_world), {ok,_} = supervisor:restart_child(Sup,yonder_world),
        {ok,_,_,_,_,_,_,_} = yonder_world:join(self(),User),
        await_commits(200),
        2 = map_size(ground()),
        io:format("PASS atomic online/offline death, paced recovery, nested identities and restart persistence~n")
    after
        unlink(Sup), Ref = monitor(process,Sup), exit(Sup,shutdown),
        receive {'DOWN',Ref,process,Sup,_} -> ok after 5000 -> error(shutdown_timeout) end,
        fixture_pg:close()
    end.
ground() -> {_,_,G} = fixture_pg:load_world(), G.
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

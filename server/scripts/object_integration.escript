#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory]) ->
    Root = filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true = code:add_patha(P) || P <- filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,FixtureCode}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",FixtureCode),
    {ok,[]} = file:list_dir(Directory), ok = file:set_cwd(Directory),
    ok = application:load(yonder), {ok,_} = application:ensure_all_started(crypto),
    Path = filename:join(Directory,"fixture.ymap"),
    Corners = maps:from_list([{{X,Y},{80,grass,20}} || Y<-lists:seq(0,32),X<-lists:seq(0,32)]),
    ok = yonder_map:save(Path,#{width=>32,height=>32,spawn=>{10.1,10.1,0.0},corners=>Corners}),
    application:set_env(yonder,map_file,Path), ok = fixture_pg:prepare(Path),
    Wall = item(wooden_wall), Shovel = item(shovel), Child = item(rock),
    User = <<"builder">>, Edge = {h,10,10},
    Player = (yonder_player:new(User,{10.1,10.1}))#{inventory=>[Wall,Shovel],selected=>0},
    ok = fixture_pg:save_player(Player),
    Corpse = (yonder_item:make_corpse(fixture_pg:next_item_id(),User,[Child],erlang:system_time(millisecond)))#{
        tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}, Cid = maps:get(id,Corpse),
    ok = fixture_pg:save_ground_item(Corpse),
    ok=fixture_pg:seed_player(yonder_player:new(<<"viewer">>,{10.1,10.1})),
    Parent = self(), Viewer = spawn(fun Loop() -> receive M -> Parent!{viewer,M}, Loop() end end),
    {ok,Sup} = yonder_sup:start_link(),
    try
        {ok,Id,_,_,_,_,_,_} = yonder_world:join(self(),User),
        {ok,Vid,_,_,_,_,_,_} = yonder_world:join(Viewer,<<"viewer">>),
        {ok,Saved} = fixture_pg:load_player(User), flush(),
        fixture_pg:fault_player(User),
        {error,<<"Action could not be saved; please try again">>} = yonder_world:place_wall(Id,Edge),
        {_,Walls0,_} = fixture_pg:load_world(), false = maps:is_key(Edge,Walls0),
        receive {push,{wall_placed,_,_,_}} -> error(premature_wall) after 0 -> ok end,
        ok = fixture_pg:save_player(Saved#{username=>User}),
        {ok,_} = yonder_world:place_wall(Id,Edge),
        {_,#{Edge:={wooden_wall,_}},_} = fixture_pg:load_world(),
        {ok,#{inventory:=[#{type:=shovel}]}} = fixture_pg:load_player(User),
        {error,<<"A wall already occupies that edge">>} = yonder_world:place_wall(Id,Edge),
        {ok,_} = action(Id,6,4,Cid), {ok,_} = action(Vid,6,4,Cid),
        {ok,BeforeBury} = fixture_pg:load_player(User),
        {ok,_} = action(Id,12,4,Cid), flush(),
        complete(Id,1,fun() -> fixture_pg:fault_player(User) end),
        receive {push,{action_done,12,1}} -> ok after 1000 -> error(bury_failure_timeout) end,
        no_removal(), [] = fixture_pg:buried(Cid),
        {_,_,Ground0} = fixture_pg:load_world(), true = maps:is_key(Cid,Ground0),
        ok = fixture_pg:save_player(BeforeBury#{username=>User}),
        {ok,_} = action(Id,12,4,Cid), flush(),
        complete(Id,2,fun() -> ok end),
        receive {push,{action_done,12,0}} -> ok after 1000 -> error(bury_success_timeout) end,
        receive {push,{container_closed,Cid}} -> ok after 1000 -> error(owner_view_open) end,
        receive {viewer,{push,{container_closed,Cid}}} -> ok after 1000 -> error(observer_view_open) end,
        {_,_,Ground1} = fixture_pg:load_world(), false = maps:is_key(Cid,Ground1),
        [{buried,Cid,10,10,Buried}] = fixture_pg:buried(Cid),
        [#{id:=ChildId}] = yonder_item:contents(Buried), ChildId = maps:get(id,Child),
        {ok,#{inventory:=[AfterTool]}} = fixture_pg:load_player(User),
        [BeforeTool] = maps:get(inventory,BeforeBury),
        true = yonder_item:damage(AfterTool) > yonder_item:damage(BeforeTool),
        %% A later condition timer must not restore the actor's closed view.
        complete_condition(Id),
        {error,_} = action(Id,5,9,ChildId),
        rollback(),
        io:format("PASS wall placement and burial: rollback, identity, tool wear and all container viewers~n")
    after
        exit(Viewer,kill), unlink(Sup), Ref = monitor(process,Sup), exit(Sup,shutdown),
        receive {'DOWN',Ref,process,Sup,_} -> ok after 5000 -> error(shutdown_timeout) end,
        fixture_pg:close()
    end.
item(T) -> yonder_item:new(fixture_pg:next_item_id(),T,40.0).
action(P,A,K,I) -> yonder_world:context_act(P,A,{K,0,0,0,I}).
flush() -> receive {push,_} -> flush(); {viewer,_} -> flush() after 0 -> ok end.
no_removal() -> receive
    {push,{item_removed,_}} -> error(premature_removal);
    {push,{container_closed,_}} -> error(premature_close)
    after 0 -> ok end.
complete(Id,Seq,Fault) ->
    sys:replace_state(yonder_world,fun(State) ->
        Fault(), {noreply,Next} = yonder_world:handle_info({action_complete,Id,Seq},State), Next
    end), ok.
complete_condition(Id) ->
    sys:replace_state(yonder_world,fun(State) ->
        {noreply,Next} = yonder_world:handle_info({condition_tick,Id},State), Next
    end), ok.
rollback() ->
    P = (yonder_player:new(<<"object_rollback">>,{10.1,10.1}))#{inventory=>[item(wooden_wall)],selected=>0},
    ok = fixture_pg:save_player(P),
    {ok,_,After} = yonder_player:take_selected(P),
    Plan = yonder_economy:place_wall(P,After,{{h,12,12},wooden_wall,40.0}),
    {error,_} = fixture_pg:commit_economy(Plan#{player=>maps:remove(skills,After)}),
    {_,Walls,_} = fixture_pg:load_world(), false = maps:is_key({h,12,12},Walls),
    ok = fixture_pg:save_wall({h,12,12},wooden_wall,20.0),
    {error,edge_occupied} = fixture_pg:commit_economy(Plan),
    {ok,#{inventory:=[_]}} = fixture_pg:load_player(<<"object_rollback">>),
    Old = (yonder_item:make_corpse(fixture_pg:next_item_id(),<<"old">>,[],erlang:system_time(millisecond)))#{
        tile_x=>12,tile_y=>12,ox=>0.5,oy=>0.5}, OldId = maps:get(id,Old),
    ok = fixture_pg:save_ground_item(Old),
    Bury = yonder_economy:bury(P,P,Old,Old),
    {error,_} = fixture_pg:commit_economy(Bury#{player=>maps:remove(skills,P)}),
    [] = fixture_pg:buried(OldId),
    {_,_,Ground} = fixture_pg:load_world(), true = maps:is_key(OldId,Ground),
    ok = fixture_pg:save_buried(Old),
    {error,_} = fixture_pg:commit_economy(Bury).

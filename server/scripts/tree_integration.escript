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
    Tree = #{id=>1,type=>0,stage=>2,tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5,yaw=>0,scale=>128,planted_ms=>0,quality=>40.0,damage=>95},
    Path = filename:join(Directory,"fixture.ymap"),
    Corners = maps:from_list([{{X,Y},{80,grass,20}} || Y<-lists:seq(0,32),X<-lists:seq(0,32)]),
    ok = yonder_map:save(Path,#{width=>32,height=>32,spawn=>{10.1,10.1,0.0},corners=>Corners,trees=>#{1=>Tree}}),
    application:set_env(yonder,map_file,Path), ok = fixture_pg:prepare(Path), TreeId = fixture_pg:seed_tree(Tree),
    User = <<"woodcutter">>, Tool = yonder_item:new(fixture_pg:next_item_id(),hatchet,40.0),
    P = (yonder_player:new(User,{10.1,10.1}))#{inventory=>[Tool],selected=>0},
    ok = fixture_pg:save_player(P), {ok,Sup} = yonder_sup:start_link(),
    try
        {ok,Id,_,_,_,_,_,_} = yonder_world:join(self(),User),
        fail_chop(Id,User,7,TreeId,1),
        #{TreeId:=#{stage:=2,damage:=95}} = fixture_pg:load_tree_overlays(), 0 = map_size(ground()),
        chop(Id,7,TreeId,2),
        #{TreeId:=#{stage:=4,damage:=0}} = fixture_pg:load_tree_overlays(),
        [Felled] = maps:values(ground()), 40.0 = yonder_item:weight(Felled), FId = maps:get(id,Felled),
        fail_chop(Id,User,4,FId,3),
        [Unchanged] = maps:values(ground()), 40.0 = yonder_item:weight(Unchanged),
        chop(Id,4,FId,4),
        G1 = ground(), 2 = map_size(G1), 20.0 = yonder_item:weight(maps:get(FId,G1)),
        chop(Id,4,FId,5),
        G2 = ground(), false = maps:is_key(FId,G2),
        2 = map_size(G2), 40.0 = lists:sum([yonder_item:weight(I) || #{type:=log}=I<-maps:values(G2)]),
        fail_chop(Id,User,7,TreeId,6),
        #{TreeId:=#{damage:=0}} = fixture_pg:load_tree_overlays(),
        destroy_stump(Id,7,10),
        #{TreeId:=gone} = fixture_pg:load_tree_overlays(),
        rollback(Tree),
        ok = supervisor:terminate_child(Sup,yonder_world),
        {ok,_} = supervisor:restart_child(Sup,yonder_world),
        {ok,NewId,_,_,_,_,_,_} = yonder_world:join(self(),User),
        {error,_} = yonder_world:context_act(NewId,13,{7,0,0,0,TreeId}),
        2 = map_size(ground()),
        io:format("PASS tree damage, felling, log mass, stump tombstones, rejected publication and restart recovery~n")
    after
        unlink(Sup), Ref = monitor(process,Sup), exit(Sup,shutdown),
        receive {'DOWN',Ref,process,Sup,_} -> ok after 5000 -> error(shutdown_timeout) end,
        fixture_pg:close()
    end.
ground() -> {_,_,G} = fixture_pg:load_world(), G.
chop(Id,K,Target,Seq) ->
    {ok,_} = yonder_world:context_act(Id,13,{K,0,0,0,Target}),
    complete(Id,Seq,fun() -> ok end),
    receive {push,{action_done,13,0}} -> ok after 1000 -> error(chop_timeout) end.
fail_chop(Id,User,K,Target,Seq) ->
    {ok,Saved} = fixture_pg:load_player(User),
    {ok,_} = yonder_world:context_act(Id,13,{K,0,0,0,Target}), flush(),
    complete(Id,Seq,fun() -> fixture_pg:fault_player(User) end),
    receive {push,{action_done,13,1}} -> ok after 1000 -> error(failure_timeout) end,
    receive
        {push,{tree_updated,_}} -> error(failed_tree_published);
        {push,{tree_removed,_}} -> error(failed_tree_removed);
        {push,{item_spawned,_}} -> error(failed_item_published);
        {push,{item_removed,_}} -> error(failed_item_removed)
    after 0 -> ok end,
    ok = fixture_pg:save_player(Saved#{username=>User}).
destroy_stump(_,_,0) -> error(stump_budget);
destroy_stump(Id,Seq,Limit) ->
    TreeId=yonder_identity:entity(tree,1),
    case maps:get(TreeId,fixture_pg:load_tree_overlays()) of
        gone -> ok;
        _ -> chop(Id,7,TreeId,Seq),destroy_stump(Id,Seq+1,Limit-1)
    end.
flush() -> receive {push,_} -> flush() after 0 -> ok end.
complete(Id,Seq,Fault) ->
    sys:replace_state(yonder_world,fun(State) ->
        Fault(), {noreply,Next} = yonder_world:handle_info({action_complete,Id,Seq},State), Next
    end), ok.
rollback(Tree) ->
    P = (yonder_player:new(<<"tree_rollback">>,{10.1,10.1}))#{inventory=>[],selected=>0},
    ok = fixture_pg:save_player(P),
    T99=yonder_identity:entity(tree,99), Base = Tree#{id=>T99,damage=>0},
    Log = (yonder_item:new(fixture_pg:next_item_id(),log,40.0,20.0))#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5},
    LId = maps:get(id,Log),
    Plan = (yonder_economy:plan(P,P,[]))#{trees=>[{Base,Base#{damage=>10}}],
        expected_ground=>[{LId,absent}],ground=>[{put,Log}]},
    {error,_} = fixture_pg:commit_economy(Plan#{player=>maps:remove(skills,P)}),
    false = maps:is_key(T99,fixture_pg:load_tree_overlays()), false = maps:is_key(LId,ground()),
    ok = fixture_pg:save_tree(Base#{damage=>50}),
    {error,_} = fixture_pg:commit_economy(Plan),
    false = maps:is_key(LId,ground()),
    ok = fixture_pg:delete_tree(T99,tombstone),
    {error,_} = fixture_pg:commit_economy(Plan).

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
    {ok,_} = application:ensure_all_started(crypto),
    Path = filename:join(Directory,"fixture.ymap"),
    Corners = maps:from_list([{{X,Y},{40,grass,20}} || Y<-lists:seq(0,32),X<-lists:seq(0,32)]),
    ok = yonder_map:save(Path,#{width=>32,height=>32,spawn=>{10.5,10.5,0.0},corners=>Corners}),
    application:set_env(yonder,map_file,Path),
    ok = fixture_pg:prepare(Path),
    [fixture_pg:allocate(item) || _<-lists:seq(1,4)],
    I1=iid(1),I2=iid(2),I3=iid(3),I4=iid(4),
    User = <<"transfer">>,
    Stick = yonder_item:new(I1,stick,40.0), Child = yonder_item:new(I3,rock,30.0),
    OtherChild = yonder_item:new(I4,stick,50.0),
    Corpse = yonder_item:make_corpse(I2,User,[Child,OtherChild],erlang:system_time(millisecond)),
    P0 = (yonder_player:new(User,{10.5,10.5}))#{inventory=>[Stick,Corpse],selected=>0},
    ok = fixture_pg:save_player(P0),
    {ok,Sup} = yonder_sup:start_link(),
    try
        {ok,Id,_,_,_,_,_,_} = yonder_world:join(self(),User),
        {ok,_} = yonder_world:drop_selected(Id),
        assert_locations(User,[2],[1]),
        {ok,_} = action(Id,5,4,I1),
        assert_locations(User,[1,2],[]),
        %% Extract from a carried container, then from the same container on ground.
        {ok,_} = action(Id,6,6,I2),
        {ok,_} = action(Id,5,9,I3),
        assert_locations(User,[1,2,3],[]),
        {ok,_} = action(Id,2,6,I2),
        {ok,_} = action(Id,6,4,I2),
        {ok,_} = action(Id,5,9,I4),
        assert_locations(User,[1,3,4],[2]),
        %% Explicit drag commands commit storage and refresh the already open
        %% window. No selected-item context action is involved.
        flush(),
        {ok,_}=container_command(Id,1,I2,I1),
        receive {push,{container,I2,_,[#{id:=I1}]}}->ok after 1000->error(storage_not_refreshed) end,
        assert_locations(User,[3,4],[2]),
        flush(),
        {ok,_}=container_command(Id,2,I2,I1),
        receive {push,{container,I2,_,[]}}->ok after 1000->error(withdrawal_not_refreshed) end,
        assert_locations(User,[1,3,4],[2]),
        {ok,_}=container_command(Id,0,I2,0),
        {error,_}=container_command(Id,1,I2,I1),
        {ok,_}=action(Id,6,4,I2),
        %% Taking an open ground container closes its viewer after commit.
        flush(),
        {ok,_} = action(Id,5,4,I2),
        receive {push,{container_closed,I2}} -> ok after 1000 -> error(container_not_closed) end,
        assert_locations(User,[1,2,3,4],[]),
        %% Force a failed live commit. Neither authoritative cache nor output
        %% may claim the item moved when its player row cannot be saved.
        {ok,_}=action(Id,6,6,I2),
        {ok,Saved} = fixture_pg:load_player(User),
        flush(),
        fixture_pg:fault_player(User),
        {error,_}=container_command(Id,1,I2,I1),
        receive {push,{container,I2,_,[#{id:=I1}]}}->error(published_failed_storage) after 0->ok end,
        %% Failure may occur while settling aging or while saving the move.
        {error,_} = action(Id,2,6,I1),
        receive {push,{item_spawned,_}} -> error(published_failed_transfer) after 0 -> ok end,
        {_,_,Ground} = fixture_pg:load_world(),
        false = maps:is_key(I1,Ground),
        ok = fixture_pg:save_player(Saved#{username=>User}),
        {ok,_} = action(Id,2,6,I1),
        assert_locations(User,[2,3,4],[1]),
        reject_invalid_plan(),
        io:format("PASS live drop, pickup, carried/ground containers, failed publication and atomic rollback~n")
    after
        unlink(Sup), Ref = monitor(process,Sup), exit(Sup,shutdown),
        receive {'DOWN',Ref,process,Sup,_} -> ok after 5000 -> error(shutdown_timeout) end,
        fixture_pg:close()
    end;
main(_) -> error({usage,"EMPTY_TEMPORARY_DIRECTORY"}).

container_command(Player,Op,Cid,Item)->
    gen_server:call(yonder_router:player(Player),{container_command,Player,Op,Cid,Item}).
action(Player,Action,TargetKind,Id) -> yonder_world:context_act(Player,Action,{TargetKind,0,0,0,Id}).
assert_locations(User,InventoryIds,GroundIds) ->
    {ok,#{inventory:=Inventory}} = fixture_pg:load_player(User),
    TypedInv = [iid(I) || I<-InventoryIds], TypedInv = lists:sort([maps:get(id,I) || I<-Inventory]),
    {_,_,Ground} = fixture_pg:load_world(),
    TypedGround = [iid(I) || I<-GroundIds], TypedGround = lists:sort(maps:keys(Ground)).
flush() -> receive {push,_} -> flush() after 0 -> ok end.
reject_invalid_plan() ->
    I99=iid(99),
    P = (yonder_player:new(<<"rollback">>,{10.5,10.5}))#{inventory=>[yonder_item:new(I99,stick,10.0)],selected=>0},
    ok = fixture_pg:save_player(P),
    {ok,Plan} = yonder_transfer:drop(P,I99,{10,10,0.5,0.5}),
    %% Invalid state is rejected during projection before any row is written.
    %% The PostgreSQL transaction suite separately interrupts in-flight writes.
    Invalid = Plan#{player=>maps:remove(skills,maps:get(player,Plan))},
    {error,_} = fixture_pg:commit_transfer(Invalid),
    {ok,#{inventory:=[#{id:=I99}]}} = fixture_pg:load_player(<<"rollback">>),
    {_,_,Ground} = fixture_pg:load_world(),
    false = maps:is_key(I99,Ground).

iid(N) -> yonder_identity:entity(item,N).

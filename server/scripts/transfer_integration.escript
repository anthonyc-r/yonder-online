#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).

main([Directory]) ->
    Root = filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true = code:add_patha(P) || P <- filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,[]} = file:list_dir(Directory),
    ok = file:set_cwd(Directory),
    ok = application:load(yonder),
    {ok,_} = application:ensure_all_started(crypto),
    Path = filename:join(Directory,"fixture.ymap"),
    Corners = maps:from_list([{{X,Y},{40,grass,20}} || Y<-lists:seq(0,32),X<-lists:seq(0,32)]),
    ok = yonder_map:save(Path,#{width=>32,height=>32,spawn=>{10.5,10.5,0.0},corners=>Corners}),
    application:set_env(yonder,map_file,Path),
    ok = yonder_store:init(),
    User = <<"transfer">>,
    Stick = yonder_item:new(1,stick,40.0), Child = yonder_item:new(3,rock,30.0),
    OtherChild = yonder_item:new(4,stick,50.0),
    Corpse = yonder_item:make_corpse(2,User,[Child,OtherChild],erlang:system_time(millisecond)),
    P0 = (yonder_player:new(User,{10.5,10.5}))#{inventory=>[Stick,Corpse],selected=>0},
    ok = yonder_player:save(P0),
    {ok,Sup} = yonder_sup:start_link(),
    try
        {ok,Id,_,_,_,_,_,_} = yonder_world:join(self(),User),
        {ok,_} = yonder_world:drop_selected(Id),
        assert_locations(User,[2],[1]),
        {ok,_} = action(Id,5,4,1),
        assert_locations(User,[1,2],[]),
        %% Extract from a carried container, then from the same container on ground.
        {ok,_} = action(Id,6,6,2),
        {ok,_} = action(Id,5,9,3),
        assert_locations(User,[1,2,3],[]),
        {ok,_} = action(Id,2,6,2),
        {ok,_} = action(Id,6,4,2),
        {ok,_} = action(Id,5,9,4),
        assert_locations(User,[1,3,4],[2]),
        %% Taking an open ground container closes its viewer after commit.
        flush(),
        {ok,_} = action(Id,5,4,2),
        receive {push,{container_closed,2}} -> ok after 1000 -> error(container_not_closed) end,
        assert_locations(User,[1,2,3,4],[]),
        %% Force a failed live commit. Neither authoritative cache nor output
        %% may claim the item moved when its player row cannot be saved.
        {ok,Saved} = yonder_store:load_player(User),
        flush(),
        mnesia:dirty_delete(player_data,User),
        {error,<<"Transfer could not be saved; please try again">>} = action(Id,2,6,1),
        receive {push,{item_spawned,_}} -> error(published_failed_transfer) after 0 -> ok end,
        {_,_,Ground} = yonder_store:load_world(),
        false = maps:is_key(1,Ground),
        ok = yonder_player:save(Saved#{username=>User}),
        {ok,_} = action(Id,2,6,1),
        assert_locations(User,[2,3,4],[1]),
        rollback_after_first_write(),
        io:format("PASS live drop, pickup, carried/ground containers, failed publication and atomic rollback~n")
    after
        unlink(Sup), Ref = monitor(process,Sup), exit(Sup,shutdown),
        receive {'DOWN',Ref,process,Sup,_} -> ok after 5000 -> error(shutdown_timeout) end,
        mnesia:stop()
    end;
main(_) -> error({usage,"EMPTY_TEMPORARY_DIRECTORY"}).

action(Player,Action,TargetKind,Id) -> yonder_world:context_act(Player,Action,{TargetKind,0,0,0,Id}).
assert_locations(User,InventoryIds,GroundIds) ->
    {ok,#{inventory:=Inventory}} = yonder_store:load_player(User),
    InventoryIds = lists:sort([maps:get(id,I) || I<-Inventory]),
    {_,_,Ground} = yonder_store:load_world(),
    GroundIds = lists:sort(maps:keys(Ground)).
flush() -> receive {push,_} -> flush() after 0 -> ok end.
rollback_after_first_write() ->
    P = (yonder_player:new(<<"rollback">>,{10.5,10.5}))#{inventory=>[yonder_item:new(99,stick,10.0)],selected=>0},
    ok = yonder_player:save(P),
    {ok,Plan} = yonder_transfer:drop(P,99,{10,10,0.5,0.5}),
    %% The ground write precedes player serialization. Invalid player state
    %% forces an abort after that first write, which must also be rolled back.
    Invalid = Plan#{player=>maps:remove(skills,maps:get(player,Plan))},
    {error,_} = yonder_store:commit_transfer(Invalid),
    {ok,#{inventory:=[#{id:=99}]}} = yonder_store:load_player(<<"rollback">>),
    {_,_,Ground} = yonder_store:load_world(),
    false = maps:is_key(99,Ground).

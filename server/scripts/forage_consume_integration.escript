#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory]) ->
    Root = filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true = code:add_patha(P) || P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,[]} = file:list_dir(Directory), ok = file:set_cwd(Directory),
    ok = application:load(yonder), {ok,_} = application:ensure_all_started(crypto),
    Path = filename:join(Directory,"fixture.ymap"),
    C = maps:from_list([{{X,Y},{80,grass,20}} || Y<-lists:seq(0,32),X<-lists:seq(0,32)]),
    ok = yonder_map:save(Path,#{width=>32,height=>32,spawn=>{10.1,10.1,0.0},corners=>C}),
    application:set_env(yonder,map_file,Path), ok = yonder_store:init(),
    Food = yonder_item:new(yonder_store:next_item_id(),blackberry,40.0,0.1), FId = maps:get(id,Food),
    User = <<"forager">>,
    P = (yonder_player:new(User,{10.1,10.1}))#{inventory=>[Food],selected=>0},
    ok = yonder_player:save(P), {ok,Sup} = yonder_sup:start_link(),
    try
        {ok,Id,_,_,_,_,_,_} = yonder_world:join(self(),User),
        {ok,Saved} = yonder_store:load_player(User),
        mnesia:dirty_delete(player_data,User), flush(),
        {error,_} = yonder_world:select_item(Id,0),
        {error,_} = yonder_world:give(User,rock,40.0,1.0),
        [] = mnesia:dirty_read(player_data,User),
        receive {push,{inventory,_}} -> error(failed_grant_published) after 0 -> ok end,
        mnesia:dirty_delete(player_data,User),
        {error,<<"Action could not be saved; please try again">>} = yonder_world:forage(Id),
        [] = mnesia:dirty_read(forage_exhaust,{10,10}),
        ok = yonder_player:save(Saved#{username=>User}),
        {ok,_} = yonder_world:forage(Id),
        [_] = mnesia:dirty_read(forage_exhaust,{10,10}),
        {ok,BeforeReward} = yonder_store:load_player(User), flush(),
        complete(Id,1,fun() -> mnesia:dirty_delete(player_data,User) end),
        receive {push,{action_done,4,1}} -> ok after 1000 -> error(forage_failure_timeout) end,
        receive {push,{skills,_}} -> error(failed_skill_gain); {push,{inventory,_}} -> error(failed_reward) after 0 -> ok end,
        ok = yonder_player:save(BeforeReward#{username=>User}),
        {error,<<"This area is exhausted">>} = yonder_world:forage(Id),
        {ok,_} = yonder_world:context_act(Id,4,{1,11,10,0,0}),
        complete(Id,2,fun() -> ok end),
        receive {push,{action_done,4,0}} -> ok after 1000 -> error(forage_timeout) end,
        {ok,Reward} = yonder_store:load_player(User),
        true = maps:get(foraging,maps:get(skills,Reward)) > maps:get(foraging,maps:get(skills,BeforeReward)),
        complete(Id,2,fun() -> ok end), {ok,Reward} = yonder_store:load_player(User),
        ok = yonder_world:set_condition(User,hunger,80.0),
        {ok,_} = yonder_world:context_act(Id,10,{6,0,0,0,FId}),
        {ok,BeforeEat} = yonder_store:load_player(User), flush(),
        complete(Id,3,fun() -> mnesia:dirty_delete(player_data,User) end),
        receive {push,{action_done,10,1}} -> ok after 1000 -> error(eat_failure_timeout) end,
        receive {push,{inventory,Failed}} ->
            {ok,SameFood} = yonder_player:item_by_id(Failed,FId), 0.1 = yonder_item:weight(SameFood),
            true = maps:get(hunger,maps:get(condition,Failed)) >= 79.99
        after 1000 -> error(no_failed_inventory) end,
        ok = yonder_player:save(BeforeEat#{username=>User}),
        {ok,_} = yonder_world:context_act(Id,10,{6,0,0,0,FId}),
        complete(Id,4,fun() -> ok end),
        receive {push,{action_done,10,0}} -> ok after 1000 -> error(eat_timeout) end,
        {ok,Eaten} = yonder_store:load_player(User),
        none = yonder_player:item_by_id(Eaten,FId),
        true = maps:get(hunger,maps:get(condition,Eaten)) < 80.0,
        complete(Id,4,fun() -> ok end), {ok,Eaten} = yonder_store:load_player(User),
        decay_rollback(),
        io:format("PASS forage reservations/rewards and atomic consumption: failed saves grant no reward or nutrition~n")
    after
        unlink(Sup), Ref = monitor(process,Sup), exit(Sup,shutdown),
        receive {'DOWN',Ref,process,Sup,_} -> ok after 5000 -> error(shutdown_timeout) end,
        mnesia:stop()
    end.
flush() -> receive {push,_} -> flush() after 0 -> ok end.
complete(Id,Seq,Fault) ->
    sys:replace_state(yonder_world,fun(State) ->
        Fault(), {noreply,Next} = yonder_world:handle_info({action_complete,Id,Seq},State), Next
    end), ok.

decay_rollback() ->
    Item = (yonder_item:new(yonder_store:next_item_id(),blackberry,40.0,0.1))#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5},
    Id = maps:get(id,Item), ok = yonder_store:save_ground_item(Item),
    %% A failed replacement cannot remove the stored source even after a write
    %% is attempted. A stale source cannot delete a replacement identity state.
    {error,_} = yonder_store:commit_ground_decay(Item,maps:remove(type,Item)),
    {_,_,G} = yonder_store:load_world(), #{Id:=_} = G,
    Updated = Item#{damage=>20.0}, ok = yonder_store:commit_ground_decay(Item,Updated),
    {error,revision_conflict} = yonder_store:commit_ground_decay(Item,gone),
    {_,_,G2} = yonder_store:load_world(), true = 20.0 == yonder_item:damage(maps:get(Id,G2)),
    ok = yonder_store:commit_ground_decay(Updated,gone),
    {_,_,G3} = yonder_store:load_world(), false = maps:is_key(Id,G3).

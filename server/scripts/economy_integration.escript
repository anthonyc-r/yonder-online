#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).

main([Directory]) ->
    Root = filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true = code:add_patha(P) || P <- filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,[]} = file:list_dir(Directory), ok = file:set_cwd(Directory),
    ok = application:load(yonder), {ok,_} = application:ensure_all_started(crypto),
    Path = filename:join(Directory,"fixture.ymap"),
    Corners = maps:from_list([{{X,Y},{80,grass,20}} || Y<-lists:seq(0,32),X<-lists:seq(0,32)]),
    ok = yonder_map:save(Path,#{width=>32,height=>32,spawn=>{10.1,10.1,0.0},corners=>Corners}),
    application:set_env(yonder,map_file,Path), ok = yonder_store:init(),
    %% Allocate every fixture identity through the same counter as gameplay.
    Soil = item(dirt,45.0), Shovel = item(shovel,1.2),
    Sticks = [item(stick,0.3) || _<-lists:seq(1,5)],
    User = <<"economy">>,
    P0 = (yonder_player:new(User,{10.1,10.1}))#{inventory=>[Soil,Shovel|Sticks],selected=>0},
    ok = yonder_player:save(P0),
    Child = item(rock,0.2),
    Corpse = (yonder_item:make_corpse(yonder_store:next_item_id(),User,[Child],erlang:system_time(millisecond)))#{
        tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5,damage=>60.0},
    ok = yonder_store:save_buried(Corpse),
    {ok,Sup} = yonder_sup:start_link(),
    try
        {ok,Id,_,_,_,_,_,_} = yonder_world:join(self(),User),
        %% Failed fill preserves mass and terrain, and emits no terrain update.
        {ok,Saved} = yonder_store:load_player(User), flush(),
        mnesia:dirty_delete(player_data,User),
        {error,<<"Action could not be saved; please try again">>} = yonder_world:drop_selected(Id),
        no_terrain_push(), none = corners(),
        ok = yonder_player:save(Saved#{username=>User}),
        {ok,_} = yonder_world:drop_selected(Id),
        #{ {10,10}:={82,dirt,20}} = corners(),
        {ok,#{inventory:=[Left|_]}} = yonder_store:load_player(User),
        5.0 = yonder_item:weight(Left),
        %% Craft failure preserves ingredients; success consumes five once.
        {ok,BeforeCraft} = yonder_store:load_player(User), flush(),
        mnesia:dirty_delete(player_data,User),
        {error,<<"Action could not be saved; please try again">>} = yonder_world:craft_wall(Id),
        ok = yonder_player:save(BeforeCraft#{username=>User}),
        {ok,_} = yonder_world:craft_wall(Id),
        {ok,#{inventory:=Inv}} = yonder_store:load_player(User),
        1 = length([I || #{type:=wooden_wall}=I<-Inv]),
        [] = [I || #{type:=stick}=I<-Inv],
        %% Timed completion reports failure when storage rejects the whole dig.
        {ok,_} = yonder_world:select_item(Id,1),
        {ok,BeforeDig} = yonder_store:load_player(User),
        {ok,_} = yonder_world:dig(Id),
        flush(),
        complete(Id,1,fun() -> mnesia:dirty_delete(player_data,User) end),
        receive {push,{action_done,9,1}} -> ok after 10000 -> error(dig_failure_timeout) end,
        no_terrain_push(), #{ {10,10}:={82,dirt,20}} = corners(),
        [_] = mnesia:dirty_read(buried_item,maps:get(id,Corpse)),
        {_,_,EmptyGround} = yonder_store:load_world(), 0 = map_size(EmptyGround),
        ok = yonder_player:save(BeforeDig#{username=>User}),
        {ok,_} = yonder_world:dig(Id),
        complete(Id,2,fun() -> ok end),
        receive {push,{action_done,9,0}} -> ok after 10000 -> error(dig_success_timeout) end,
        #{ {10,10}:={81,dirt,20}} = corners(),
        [] = mnesia:dirty_read(buried_item,maps:get(id,Corpse)),
        {_,_,Ground} = yonder_store:load_world(),
        2 = map_size(Ground),
        true = maps:is_key(maps:get(id,Child),Ground),
        1 = length([I || #{type:=skeleton}=I<-maps:values(Ground)]),
        {ok,#{inventory:=AfterDig}} = yonder_store:load_player(User),
        1 = length([I || #{type:=dirt}=I<-AfterDig,yonder_item:weight(I) =:= 20.0]),
        rollback(),
        io:format("PASS live fill, crafting, timed digging, buried spill and transaction rollback~n")
    after
        unlink(Sup), Ref = monitor(process,Sup), exit(Sup,shutdown),
        receive {'DOWN',Ref,process,Sup,_} -> ok after 5000 -> error(shutdown_timeout) end,
        mnesia:stop()
    end.
item(Type,W) -> yonder_item:new(yonder_store:next_item_id(),Type,40.0,W).
corners() -> {C,_,_} = yonder_store:load_world(), C.
flush() -> receive {push,_} -> flush() after 0 -> ok end.
no_terrain_push() -> receive {push,{corners_updated,_}} -> error(published_failed_terrain) after 0 -> ok end.
rollback() ->
    P = (yonder_player:new(<<"rollback-economy">>,{10.1,10.1}))#{inventory=>[],selected=>0},
    ok = yonder_player:save(P),
    Old = (yonder_item:make_corpse(yonder_store:next_item_id(),<<"old">>,[],erlang:system_time(millisecond)))#{
        tile_x=>12,tile_y=>12,ox=>0.5,oy=>0.5},
    ok = yonder_store:save_buried(Old),
    Plan0 = yonder_economy:terrain(yonder_economy:plan(P,P,[]),{12,12},{80,grass,20},{60,dirt,20}),
    {ok,Plan} = yonder_economy:unearth(Plan0,Old,erlang:system_time(millisecond),0),
    %% Invalid final serialization aborts after terrain, buried and ground writes.
    {error,_} = yonder_store:commit_economy(Plan#{player=>maps:remove(skills,P)}),
    false = maps:is_key({12,12},corners()),
    [_] = mnesia:dirty_read(buried_item,maps:get(id,Old)),
    {_,_,Ground} = yonder_store:load_world(), false = maps:is_key(maps:get(id,Old),Ground),
    ok = yonder_store:save_corner({12,12},{40,rock,20}),
    {error,revision_conflict} = yonder_store:commit_economy(Plan),
    [_] = mnesia:dirty_read(buried_item,maps:get(id,Old)).

%% Run the actual timer callback in its owner, making fault injection atomic
%% with completion so an unrelated condition checkpoint cannot repair the row.
complete(Id,Seq,Fault) ->
    sys:replace_state(yonder_world,fun(State) ->
        Fault(), {noreply,Next} = yonder_world:handle_info({action_complete,Id,Seq},State), Next
    end), ok.

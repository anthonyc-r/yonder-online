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
    Soil=[item(dirt,20.0)||_<-lists:seq(1,10)],Rock=item(rock,2.0),
    Food=(item(bread,0.2))#{last_decay_ms=>1000},
    Box=(item(chest,1.0))#{last_decay_ms=>1000,contents=>[Food]},
    User= <<"batch_drop">>,
    P0=(yonder_player:new(User,{10.1,10.1}))#{inventory=>Soil++[Rock,Box],selected=>0},
    ok=fixture_pg:save_player(P0),
    {ok,Sup}=yonder_sup:start_link(),
    try
        {ok,Id,_,_,_,_,_,_}=yonder_world:join(self(),User),
        {ok,Saved}=fixture_pg:load_player(User),
        Ids=[maps:get(id,I)||I<-Soil++[Rock]],
        %% A failed batch publishes nothing and changes neither mass nor terrain.
        flush(),fixture_pg:fault_player(User),
        {error,_}=drop(Id,Ids),
        {none,_,Ground0}=fixture_pg:load_world(),0=map_size(Ground0),
        {ok,Failed}=fixture_pg:load_player(User),
        true=maps:get(inventory,Saved)=:=maps:get(inventory,Failed),
        receive {push,{corners_updated,_}}->error(published_failed_terrain) after 0->ok end,
        ok=fixture_pg:save_player(Saved),
        Before=revision(maps:get(entity_id,Saved)),
        {ok,_}=drop(Id,Ids),
        After=revision(maps:get(entity_id,Saved)),true=After=:=Before+1,
        {#{ {10,10}:={90,dirt,20}},_,Ground}=fixture_pg:load_world(),
        1=map_size(Ground),true=maps:is_key(maps:get(id,Rock),Ground),
        {ok,#{inventory:=[RemainingBox]}}=fixture_pg:load_player(User),
        [FreshFood]=yonder_item:contents(RemainingBox),0=yonder_item:damage(FreshFood),
        %% Retrying a now-invalid selection cannot drop the remaining container.
        {error,_}=drop(Id,[maps:get(id,Box)|Ids]),
        true=After=:=revision(maps:get(entity_id,Saved)),
        {ok,_}=drop(Id,[maps:get(id,Box)]),
        {_,_,WithBox}=fixture_pg:load_world(),Dropped=maps:get(maps:get(id,Box),WithBox),
        Now=erlang:system_time(millisecond),{ok,Settled}=yonder_item:settle(Dropped,Now),
        [StillFresh]=yonder_item:contents(Settled),0=yonder_item:damage(StillFresh),
        {ok,Later}=yonder_item:settle(Dropped,Now+yonder_item:decay_ms(bread)),
        []=yonder_item:contents(Later),
        io:format("PASS atomic batch drop, ten soil stacks, rollback and carried decay~n")
    after
        unlink(Sup),Ref=monitor(process,Sup),exit(Sup,shutdown),
        receive {'DOWN',Ref,process,Sup,_}->ok after 5000->error(shutdown_timeout) end,
        fixture_pg:close()
    end.
item(T,W)->yonder_item:new(fixture_pg:next_item_id(),T,40.0,W).
drop(Id,Ids)->gen_server:call(yonder_router:player(Id),{drop_items,Id,Ids},10000).
flush()->receive {push,_}->flush() after 0->ok end.
revision(Id)->
    {C,W}=get(fixture_pg),
    {ok,_,[{Rev}]}=epgsql:equery(C,"SELECT revision FROM yonder_entities WHERE world_id=$1 AND id=$2",[W,Id]),Rev.

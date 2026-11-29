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
    Food = yonder_item:new(fixture_pg:next_item_id(),blackberry,40.0,0.1), FId = maps:get(id,Food),
    User = <<"forager">>,
    P0 = yonder_player:new(User,{10.1,10.1}),
    P = P0#{inventory=>[Food],selected=>0,skills=>(maps:get(skills,P0))#{foraging=>20.0}},
    ok = fixture_pg:save_player(P),
    [ok=fixture_pg:seed_player(yonder_player:new(U,{12.1,10.1}))||U<-[<<"racing_a">>,<<"racing_b">>]],
    {ok,Sup} = yonder_sup:start_link(),
    try
        {ok,Id,_,_,_,_,_,_} = yonder_world:join(self(),User),
        {ok,Saved} = fixture_pg:load_player(User),
        fixture_pg:fault_player(User), flush(),
        {error,_} = yonder_world:select_item(Id,0),
        {error,_} = yonder_world:give(User,rock,40.0,1.0),
        true = fixture_pg:faulted(User),
        receive {push,{inventory,_}} -> error(failed_grant_published) after 0 -> ok end,
        fixture_pg:fault_player(User),
        {error,<<"Action could not be saved; please try again">>} = yonder_world:forage(Id),
        not_found = fixture_pg:cooldown({10,10}),
        ok = fixture_pg:save_player(Saved#{username=>User}),
        %% A different reader must refresh authoritative cooldowns, without
        %% invalidating the scene revision or restarting completed streams.
        yonder_router:watch({0,0}),SceneRevision=yonder_router:content_revision(),
        {ok,_} = yonder_world:forage(Id),
        {ok,_} = fixture_pg:cooldown({10,10}),
        SceneRevision=yonder_router:content_revision(),
        wait_dirty({self(),{cooldowns,0,0}},100),
        []=ets:lookup(yonder_replica_dirty,{self(),{objects,0,0}}),
        yonder_router:unwatch({0,0}),
        {ok,BeforeReward} = fixture_pg:load_player(User), flush(),
        complete(Id,1,fun() -> fixture_pg:fault_player(User) end),
        receive {push,{action_done,4,1}} -> ok after 1000 -> error(forage_failure_timeout) end,
        receive {push,{skills,_}} -> error(failed_skill_gain); {push,{inventory,_}} -> error(failed_reward) after 0 -> ok end,
        {ok,FailedReward} = fixture_pg:load_player(User),
        true = maps:get(skills,FailedReward) =:= maps:get(skills,BeforeReward),
        true = [maps:get(id,I)||I<-maps:get(inventory,FailedReward)] =:=
            [maps:get(id,I)||I<-maps:get(inventory,BeforeReward)],
        ok = fixture_pg:save_player(BeforeReward#{username=>User}),
        {error,<<"This area is exhausted">>} = yonder_world:forage(Id),
        {ok,_} = yonder_world:context_act(Id,4,{1,11,10,0,0}),
        complete(Id,2,fun() -> ok end),
        receive {push,{action_done,4,0}} -> ok after 1000 -> error(forage_timeout) end,
        {ok,Reward} = fixture_pg:load_player(User),
        OldSkill = maps:get(foraging,maps:get(skills,BeforeReward)),
        NewSkill = yonder_craft:tick_skill(OldSkill),
        NewSkill = maps:get(foraging,maps:get(skills,Reward)),
        OldIds = [maps:get(id,I)||I<-maps:get(inventory,BeforeReward)],
        NewIds = [maps:get(id,I)||I<-maps:get(inventory,Reward)]--OldIds,
        3 = length(NewIds), 3 = length(lists:usort(NewIds)),
        complete(Id,2,fun() -> ok end), {ok,Reward} = fixture_pg:load_player(User),
        ok = yonder_world:set_condition(User,hunger,80.0),
        {ok,_} = yonder_world:context_act(Id,10,{6,0,0,0,FId}),
        {ok,BeforeEat} = fixture_pg:load_player(User), flush(),
        complete(Id,3,fun() -> fixture_pg:fault_player(User) end),
        receive {push,{action_done,10,1}} -> ok after 1000 -> error(eat_failure_timeout) end,
        receive {push,{inventory,Failed}} ->
            {ok,SameFood} = yonder_player:item_by_id(Failed,FId), FoodWeight = yonder_item:weight(SameFood), true = FoodWeight > 0.099 andalso FoodWeight =< 0.1,
            case maps:get(hunger,maps:get(condition,Failed)) of H when H>=79.99 -> ok; H->error({nutrition_on_failed_commit,H}) end
        after 1000 -> error(no_failed_inventory) end,
        ok = fixture_pg:save_player(BeforeEat#{username=>User}),
        {ok,_} = yonder_world:context_act(Id,10,{6,0,0,0,FId}),
        complete(Id,4,fun() -> ok end),
        receive {push,{action_done,10,0}} -> ok after 1000 -> error(eat_timeout) end,
        {ok,Eaten} = fixture_pg:load_player(User),
        none = yonder_player:item_by_id(Eaten,FId),
        true = maps:get(hunger,maps:get(condition,Eaten)) < 80.0,
        complete(Id,4,fun() -> ok end), {ok,Eaten} = fixture_pg:load_player(User),
        concurrent_forage(),decay_rollback(),
        io:format("PASS forage reservations/rewards and atomic consumption: failed saves grant no reward or nutrition~n")
    after
        unlink(Sup), Ref = monitor(process,Sup), exit(Sup,shutdown),
        receive {'DOWN',Ref,process,Sup,_} -> ok after 5000 -> error(shutdown_timeout) end,
        fixture_pg:close()
    end.
concurrent_forage()->
    A=spawn_link(fun sink/0),B=spawn_link(fun sink/0),
    try
        {ok,IdA,_,_,_,_,_,_}=yonder_world:join(A,<<"racing_a">>),
        {ok,IdB,_,_,_,_,_,_}=yonder_world:join(B,<<"racing_b">>),
        Owner=yonder_router:player(IdA),Owner=yonder_router:player(IdB),
        not_found=fixture_pg:cooldown({12,10}),
        %% Hold the database dispatcher after both players have loaded. The
        %% first reservation then owns the tile while its result is in flight.
        ok=sys:suspend(yonder_db_pool),
        try
            First=gen_server:send_request(Owner,{forage,IdA}),
            wait_reservation(Owner,100),
            Second=gen_server:send_request(Owner,{forage,IdB}),
            timeout=gen_server:wait_response(Second,100),
            ok=sys:resume(yonder_db_pool),
            {reply,{ok,_}}=gen_server:wait_response(First,2000),
            {reply,{error,<<"This area is exhausted">>}}=gen_server:wait_response(Second,2000),
            {ok,#{revision:=Revision}}=fixture_pg:cooldown({12,10}),true=Revision>0
        after try sys:resume(yonder_db_pool) catch _:_ -> ok end end
    after A!stop,B!stop end.
sink()->receive stop->ok;_->sink() end.
wait_reservation(_,0)->error(forage_reservation_not_started);
wait_reservation(Owner,N)->
    Parent=self(),Ref=make_ref(),
    sys:replace_state(Owner,fun(State)->
        C=get(yonder_store_pg),Parent!{Ref,yonder_commits:holds(maps:get(commits,C),
            {cooldown,maps:get(world,C),forage,12,10})},State end),
    receive {Ref,true}->ok;{Ref,false}->timer:sleep(10),wait_reservation(Owner,N-1) end.
flush() -> receive {push,_} -> flush() after 0 -> ok end.
%% The shared read-cache barrier publishes asynchronously to other readers.
wait_dirty(Key,0)->error({replica_notice_timeout,Key});
wait_dirty(Key,N)->case ets:lookup(yonder_replica_dirty,Key) of
    [_]->ok;[]->timer:sleep(10),wait_dirty(Key,N-1) end.
complete(Id,Seq,Fault) ->
    sys:replace_state(yonder_world,fun(State) ->
        Fault(), {noreply,Next} = yonder_world:handle_info({action_complete,Id,Seq},State), Next
    end), ok.

decay_rollback() ->
    Item = (yonder_item:new(fixture_pg:next_item_id(),blackberry,40.0,0.1))#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5},
    Id = maps:get(id,Item), ok = fixture_pg:save_ground_item(Item),
    %% A failed replacement cannot remove the stored source even after a write
    %% is attempted. A stale source cannot delete a replacement identity state.
    {error,_} = fixture_pg:commit_ground_decay(Item,maps:remove(type,Item)),
    {_,_,G} = fixture_pg:load_world(), #{Id:=_} = G,
    Updated = Item#{damage=>20.0}, ok = fixture_pg:commit_ground_decay(Item,Updated),
    {error,_} = fixture_pg:commit_ground_decay(Item,gone),
    {_,_,G2} = fixture_pg:load_world(), true = 20.0 == yonder_item:damage(maps:get(Id,G2)),
    ok = fixture_pg:commit_ground_decay(Updated,gone),
    {_,_,G3} = fixture_pg:load_world(), false = maps:is_key(Id,G3).

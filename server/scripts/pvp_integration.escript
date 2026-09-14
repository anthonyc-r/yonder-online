#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory,Layout])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Code}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Code),
    ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
    application:set_env(yonder,port,0),application:set_env(yonder,animals,#{spawn_budget=>0}),
    application:set_env(yonder,combat,#{cycle_ms=>500,windup_ms=>100}),
    Border=lists:member(Layout,["border","slope_border"]),
    Slope=lists:member(Layout,["slope","slope_border"]),
    X=case Border of false->10.5;true->255.75 end,
    Path=filename:join(Directory,"fixture.ymap"),
    Corners=maps:from_list([{{Tx,Ty},{80+case Slope of true->30*min(4,max(0,Ty-8));false->0 end,grass,20}}||Tx<-lists:seq(0,512),Ty<-lists:seq(0,32)]),
    ok=yonder_map:save(Path,#{width=>512,height=>32,spawn=>{X,10.5,0.0},corners=>Corners}),
    ok=fixture_pg:prepare(Path),
    Spear=yonder_item:new(fixture_pg:next_item_id(),wooden_spear,50.0,0.2),
    Shield=yonder_item:new(fixture_pg:next_item_id(),wooden_shield,50.0,2.1),
    Skills=maps:from_list([{Skill,1.0}||Skill<-yonder_catalogue:skills()]),
    P=(yonder_player:new(<<"attacker">>,{X,10.5}))#{skills=>Skills#{weaponry=>80.0},inventory=>[Spear],selected=>0},
    V=(yonder_player:new(<<"defender">>,{X+0.25,10.5}))#{skills=>Skills,inventory=>[Shield],selected=>0},
    ok=fixture_pg:save_player(P),ok=fixture_pg:save_player(V),
    ok=fixture_pg:save_player(yonder_player:new(<<"distant">>,{X+4.0,10.5})),
    {ok,Sup}=yonder_sup:start_link(),S1=spawn(fun wait/0),S2=spawn(fun wait/0),
    try
        {ok,A,_,_,_,_,_,_}=yonder_world:join(S1,<<"attacker">>),
        {ok,B,_,_,_,_,_,_}=yonder_world:join(S2,<<"defender">>),
        OA=yonder_router:player(A),OB=yonder_router:player(B),
        put(test_players,{OA,A,OB,B}),
        case Border of false->true=OA=:=OB;true->true=OA=/=OB end,
        case Border of true->check_owner_fences(A,B);false->ok end,
        {ok,_}=gen_server:call(OA,{combat,A,7,1,maps:get(id,Spear)}),
        {ok,_}=gen_server:call(OB,{combat,B,8,1,maps:get(id,Shield)}),
        {error,_}=yonder_world:context_act(A,743,{5,0,0,0,A}),
        {error,_}=yonder_world:context_act(A,743,{5,0,0,0,0}),
        {ok,[{context_menu,123,Acts}]}=yonder_world:context_query(A,123,{5,0,0,0,B}),
        true=lists:keymember(743,1,Acts),
        {ok,Distant,_,_,_,_,_,_}=yonder_world:join(spawn(fun wait/0),<<"distant">>),
        {ok,_}=yonder_world:context_act(A,743,{5,0,0,0,Distant}),
        timer:sleep(650),
        #{combat:=#{target:=Distant,phase:=ready,waiting:=_},condition:=#{stamina:=100.0}}=status(OA,A),
        {ok,Untrained}=fixture_pg:load_player(<<"attacker">>),
        80.0=maps:get(weaponry,maps:get(skills,Untrained)),
        {ok,_}=yonder_world:context_act(A,743,{5,0,0,0,B}),
        ok=await(fun()->{ok,Stored}=fixture_pg:load_player(<<"defender">>),
            maps:get(defence,maps:get(skills,Stored))>1.0 andalso
            yonder_condition:total_damage(maps:get(condition,Stored))>0 end,5000),
        {ok,PA}=fixture_pg:load_player(<<"attacker">>),
        true=maps:get(weaponry,maps:get(skills,PA))>80.0,
        [WornSpear]=maps:get(inventory,PA),true=yonder_item:damage(WornSpear)>yonder_item:damage(Spear),
        {ok,PB}=fixture_pg:load_player(<<"defender">>),
        [WornShield]=maps:get(inventory,PB),true=yonder_item:damage(WornShield)>yonder_item:damage(Shield),
        %% An attacked player who has never selected a target remains exposed.
        gen_server:cast(OB,{leave,B}),
        ok=await(fun()->maps:is_key(disconnected_until,status(OB,B)) end,1000),
        Session=spawn(fun wait/0),
        ok=await(fun()->case yonder_world:join(Session,<<"defender">>) of {ok,B,_,_,_,_,_,_}->true;_->false end end,3000),
        %% Reciprocal attacks must make progress even when their owners collide.
        {ok,_}=yonder_world:context_act(B,743,{5,0,0,0,A}),
        ok=await(fun()->{ok,Stored}=fixture_pg:load_player(<<"defender">>),
            maps:get(weaponry,maps:get(skills,Stored))>1.0 end,5000),
        %% Stop remains responsive and cannot be undone by a pending hit.
        gen_server:cast(OA,{combat_input,A,S1,0,100,0}),
        gen_server:cast(OB,{combat_input,B,Session,0,100,0}),
        ok=await(fun()->maps:get(target,maps:get(combat,status(OA,A)))=:=0 end,1000),
        timer:sleep(700),
        0=maps:get(target,maps:get(combat,status(OA,A))),
        true=is_process_alive(OA),true=is_process_alive(OB),
        %% Exposure survives stopping, and a lethal hit creates one corpse and
        %% invalidates the retained target even though the character ID is reused.
        gen_server:cast(OB,{leave,B}),
        ok=await(fun()->maps:is_key(disconnected_until,status(OB,B)) end,1000),
        Session3=spawn(fun wait/0),
        ok=await(fun()->case yonder_world:join(Session3,<<"defender">>) of {ok,B,_,_,_,_,_,_}->true;_->false end end,3000),
        OldLife=maps:get(combat_life,yonder_router:public(B)),
        ExistingDamage=yonder_condition:total_damage(maps:get(condition,status(OB,B))),
        ok=yonder_world:hurt(<<"defender">>,torso,99.0-ExistingDamage),
        {ok,_}=yonder_world:context_act(A,743,{5,0,0,0,B}),
        ok=await(fun()->case yonder_router:public(B) of
            #{combat_life:=Life}->Life=/=OldLife;_->false end end,5000),
        ok=await(fun()->maps:get(target,maps:get(combat,status(OA,A)))=:=0 end,1500),
        timer:sleep(650),
        0.0=yonder_condition:total_damage(maps:get(condition,status(yonder_router:player(B),B))),
        {_,_,Ground}=fixture_pg:load_world(),
        [_]=[Corpse||#{type:=corpse}=Corpse<-maps:values(Ground)],
        io:format("PASS PvP ~s: menu, durable wounds, both skills, weapon/shield wear, disconnect, reciprocal attacks, stop, range, death and new-life fence~n",[Layout])
    catch Class:Reason:Stack->
        {OwnerA,IdA,OwnerB,IdB}=get(test_players),
        io:format("STATES ~p ~p~n",[status(OwnerA,IdA),status(OwnerB,IdB)]),
        erlang:raise(Class,Reason,Stack)
    after unlink(Sup),exit(Sup,shutdown) end.
status(Owner,Id)->gen_server:call(Owner,{combat_status,Id}).
wait()->receive _->wait() end.
await(F,Ms)->await(F,Ms,erlang:monotonic_time(millisecond)).
await(F,Ms,Start)->case F() of true->ok;false->case erlang:monotonic_time(millisecond)-Start>=Ms of
    true->error(pvp_timeout);false->timer:sleep(20),await(F,Ms,Start) end end.

check_owner_fences(A,B)->
    {Db,W}=get(fixture_pg),
    {ok,#{entity:=RA}}=yonder_pg:execute(Db,{get_entity_state,W,1,A}),
    {ok,#{entity:=RB}}=yonder_pg:execute(Db,{get_entity_state,W,1,B}),
    PA=yonder_router:public(A),PB=yonder_router:public(B),
    {ok,[#{runtime_epoch:=Runtime}|_]}=yonder_pg:execute(Db,{region_page,W,1,-1,-1,128}),
    Locks=[{I,maps:get(revision,R),maps:get(owner_epoch,R)}||{I,R}<-[{A,RA},{B,RB}]],
    Q={mutate,W,B,yonder_commands:uuid(crypto:strong_rand_bytes(16)),1,crypto:hash(sha256,<<"fence test">>),
        Locks,[{put,RA},{put,RB}],<<>>},
    Owner={maps:get(region,PB),maps:get(token,PB)},
    {error,stale_owner}=yonder_pg:execute(Db,{runtime,Runtime,{region_owner,Owner,{live_mutate,Q}}}),
    Bad={combat_owner,A,{maps:get(region,PA),yonder_regions:new_owner()},{live_mutate,Q}},
    {error,stale_owner}=yonder_pg:execute(Db,{runtime,Runtime,{region_owner,Owner,Bad}}),
    {ok,#{entity:=RA}}=yonder_pg:execute(Db,{get_entity_state,W,1,A}),
    {ok,#{entity:=RB}}=yonder_pg:execute(Db,{get_entity_state,W,1,B}),ok.

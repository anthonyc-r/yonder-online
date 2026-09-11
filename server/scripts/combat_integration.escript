#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Code}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Code),
    ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
    application:set_env(yonder,port,0),application:set_env(yonder,animals,#{spawn_budget=>0}),
    Path=filename:join(Directory,"fixture.ymap"),
    Corners=maps:from_list([{{X,Y},{80,grass,20}}||X<-lists:seq(0,64),Y<-lists:seq(0,64)]),
    ok=yonder_map:save(Path,#{width=>64,height=>64,spawn=>{10.5,10.5,0.0},corners=>Corners}),
    ok=fixture_pg:prepare(Path),
    Spear=yonder_item:new(fixture_pg:next_item_id(),wooden_spear,50.0,0.2),
    Shield=yonder_item:new(fixture_pg:next_item_id(),wooden_shield,50.0,2.1),
    Stick=yonder_item:new(fixture_pg:next_item_id(),stick,50.0,0.2),
    P=(yonder_player:new(<<"fighter">>,{10.5,10.5}))#{skills=>maps:merge(maps:from_list([{Skill,1.0}||Skill<-yonder_catalogue:skills()]),#{weaponry=>80.0,defence=>80.0}),condition=>(yonder_condition:new())#{stamina=>0.0},inventory=>[Spear,Shield,Stick],selected=>0},
    ok=fixture_pg:save_player(P),
    {ok,Saved}=fixture_pg:load_player(<<"fighter">>),
    AId=fixture_pg:allocate(animal),Wild=yonder_animal:new(AId,dog,{10.5,11.0},erlang:system_time(millisecond),5),
    %% A pet stays in reach while the initially exhausted fighter recovers.
    I=Wild#{animal=>(maps:get(animal,Wild))#{owner=>maps:get(entity_id,Saved)}},
    {C,W}=get(fixture_pg),
    {ok,_,committed}=yonder_pg:execute(C,{mutate,W,AId,yonder_commands:uuid(crypto:strong_rand_bytes(16)),1,
        crypto:hash(sha256,term_to_binary(I)),[{AId,0,0}],[{put,yonder_animal_pg:row(I)}],<<>>}),
    {ok,Sup}=yonder_sup:start_link(),
    try
        {ok,Id,_,_,_,_,_,_}=yonder_world:join(self(),<<"fighter">>),
        Owner=yonder_router:player(Id),
        StickId=maps:get(id,Stick),
        {ok,_}=gen_server:call(Owner,{combat,Id,7,0,StickId}),
        #{equipment:=#{main_hand:=StickId,off_hand:=0}}=gen_server:call(Owner,{combat_status,Id}),
        {ok,_}=gen_server:call(Owner,{combat,Id,8,0,StickId}),
        #{equipment:=#{main_hand:=0,off_hand:=StickId}}=gen_server:call(Owner,{combat_status,Id}),
        %% Check the committed payload, not just the regional in-memory state.
        {ok,#{entity:=HeldRow}}=yonder_pg:execute(C,{get_entity_state,W,1,Id}),
        #{equipment:=#{main_hand:=0,off_hand:=StickId}}=binary_to_term(maps:get(payload,HeldRow),[safe]),
        {ok,_}=gen_server:call(Owner,{combat,Id,8,0,0}),
        #{equipment:=#{main_hand:=0,off_hand:=0}}=gen_server:call(Owner,{combat_status,Id}),
        {ok,_}=gen_server:call(Owner,{combat,Id,7,1,maps:get(id,Spear)}),
        {ok,_}=gen_server:call(Owner,{combat,Id,8,2,maps:get(id,Shield)}),
        {ok,_}=yonder_world:context_act(Id,743,{11,0,0,0,AId}),
        try await(fun()->case gen_server:call(Owner,{combat_status,Id}) of
            #{combat:=#{phase:=windup}}->true;_->false end end,3000)
        catch error:combat_timeout->error({combat_timeout,gen_server:call(Owner,{combat_status,Id})}) end,
        ok=await(fun()->case gen_server:call(Owner,{combat_animal,AId}) of
            #{animal:=#{health:=Hp}}->Hp<maps:get(health,maps:get(animal,I));_->false end end,4000),
        Parent=self(),spawn(fun()->Parent!{equipment_done,gen_server:call(Owner,{combat,Id,8,3,maps:get(id,Shield)},5000)} end),
        receive {equipment_done,_}->error(equipment_skipped_recovery) after 50->ok end,
        gen_server:cast(Owner,{combat_input,Id,self(),6,10,0}),
        ok=await(fun()->case gen_server:call(Owner,{combat_status,Id}) of #{combat:=#{stance:=attack}}->true;_->false end end,1000),
        receive {equipment_done,{ok,_}}->ok after 4000->error(equipment_recovery_timeout) end,
        gen_server:cast(Owner,{combat_input,Id,self(),0,9,0}),
        #{combat:=#{stance:=attack,target:=AId},equipment:=#{main_hand:=Main,off_hand:=Off}}=gen_server:call(Owner,{combat_status,Id}),
        Main=maps:get(id,Spear),Off=maps:get(id,Shield),
        {error,_}=yonder_world:forage(Id),
        %% Explicit logout exercises exposure without killing this test process.
        gen_server:cast(Owner,{leave,Id}),
        ok=await(fun()->maps:is_key(disconnected_until,gen_server:call(Owner,{combat_status,Id})) end,1000),
        #{disconnected_until:=Until}=gen_server:call(Owner,{combat_status,Id}),
        true=Until-erlang:monotonic_time(millisecond)>29000,
        Session=spawn(fun wait/0),
        ok=await(fun()->case yonder_world:join(Session,<<"fighter">>) of {ok,Id,_,_,_,_,_,_}->true;_->false end end,3000),
        #{equipment:=#{main_hand:=Main,off_hand:=Off}}=gen_server:call(Owner,{combat_status,Id}),
        Owner!{combat_logout,Id,Until},
        #{equipment:=_}=gen_server:call(Owner,{combat_status,Id}),
        gen_server:cast(Owner,{combat_input,Id,Session,0,1,0}),
        io:format("PASS combat durable attack, equipment, auto-attack sequence fencing, work exclusion and exposed reconnect~n")
    after unlink(Sup),exit(Sup,shutdown) end.
wait()->receive _->wait() end.
await(F,Ms)->await(F,Ms,erlang:monotonic_time(millisecond)).
await(F,Ms,Start)->case F() of true->ok;false->case erlang:monotonic_time(millisecond)-Start>=Ms of
    true->error(combat_timeout);false->timer:sleep(20),await(F,Ms,Start) end end.

#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Dir,Layout,Players0])->main([Dir,Layout,Players0,"1.0"]);
main([Dir,Layout,Players0,Share0])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Code}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Code),
    ok=application:load(yonder),application:set_env(yonder,port,0),
    application:set_env(yonder,animals,#{spawn_budget=>0}),
    application:set_env(yonder,metrics_file,filename:join(Dir,"metrics.jsonl")),
    ok=fixture_pg:prepare(filename:join(Dir,"fixture.ymap")),
    NPlayers=list_to_integer(Players0),Share=list_to_float(Share0),Now=erlang:system_time(millisecond),{C,W}=get(fixture_pg),
    Hotspot=case Layout of "hotspot"->min(50,NPlayers);_->0 end,
    Targets=[begin
        Dense=Layout=:= "dense" orelse N=<Hotspot,
        Pos=case {Layout,Dense} of {"boundary",_}->{255.8,20.5+N*2};{_,true}->{40.5+(N rem 10),20.5+(N div 10)};_->{20.5+((N-1) rem 8)*64,12.5+(N div 8)*4} end,
        {X,Y}=Pos,
        Spear=yonder_item:new(fixture_pg:next_item_id(),wooden_spear,50.0,0.2),
        Shield=yonder_item:new(fixture_pg:next_item_id(),wooden_shield,50.0,2.1),
        Sticks=[yonder_item:new(fixture_pg:next_item_id(),stick,50.0,0.1)||_<-lists:seq(1,5)],
        P=(yonder_player:new(list_to_binary("load_"++integer_to_list(N)),Pos))#{yaw=>math:pi()/2,
            skills=>maps:merge(maps:from_list([{Skill,1.0}||Skill<-yonder_catalogue:skills()]),#{weaponry=>80.0,defence=>80.0}),inventory=>[Spear,Shield|Sticks],selected=>0,equipment=>#{main_hand=>maps:get(id,Spear),off_hand=>maps:get(id,Shield)}},
        ok=fixture_pg:seed_player(P,<<"load-test-only">>),
        Fighter=N=<Hotspot orelse floor((N-Hotspot)*Share)>floor((N-Hotspot-1)*Share),
        case Fighter of false->#{account=>N,target=>0};true->
        I=yonder_animal:new(fixture_pg:allocate(animal),bear,{X+0.5,Y},Now,N),Id=maps:get(id,I),
        {ok,_,committed}=yonder_pg:execute(C,{mutate,W,Id,yonder_commands:uuid(crypto:strong_rand_bytes(16)),1,
            crypto:hash(sha256,term_to_binary(I)),[{Id,0,0}],[{put,yonder_animal_pg:row(I)}],<<>>}),
        #{account=>N,target=>Id,x=>X+0.5,y=>Y} end
    end||N<-lists:seq(1,NPlayers)],
    fixture_pg:close(),{ok,_}=application:ensure_all_started(yonder),
    io:format("READY ~s~n",[json:encode(#{port=>ranch:get_port(yonder_tcp),targets=>Targets,schedulers=>erlang:system_info(schedulers_online),qualification=>false})]),
    commands().
commands()->case io:get_line("") of
    "sample\n"->io:format("SAMPLE ~s~n",[json:encode(yonder_router:status())]),commands();
    _->application:stop(yonder),halt(0) end.

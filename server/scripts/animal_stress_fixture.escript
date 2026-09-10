#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).

%% Disposable full-stack stress fixture. Production AI/DB budgets are unchanged;
%% only the retirement idle delay is shortened to make repeated exploration testable.
main([Dir,Layout,Players0,Animals0])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Code}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Code),
    ok=application:load(yonder),application:set_env(yonder,port,0),
    application:set_env(yonder,animals,#{spawn_budget=>0,retire_ms=>1000}),
    application:set_env(yonder,metrics_file,filename:join(Dir,"metrics.jsonl")),
    ok=fixture_pg:prepare(filename:join(Dir,"fixture.ymap")),
    Players=list_to_integer(Players0),Animals=list_to_integer(Animals0),
    [ok=fixture_pg:seed_player(yonder_player:new(list_to_binary("load_"++integer_to_list(N)),
        player_position(Layout,N)),<<"load-test-only">>)||N<-lists:seq(1,Players)],
    Now=erlang:system_time(millisecond),{C,W}=get(fixture_pg),
    [begin I=yonder_animal:new(fixture_pg:allocate(animal),dog,animal_position(Layout,N),Now,N),
        Id=maps:get(id,I),
        {ok,_,committed}=yonder_pg:execute(C,{mutate,W,Id,yonder_commands:uuid(crypto:strong_rand_bytes(16)),1,
            crypto:hash(sha256,term_to_binary(I)),[{Id,0,0}],[{put,yonder_animal_pg:row(I)}],<<>>})
    end||N<-lists:seq(1,Animals)],
    fixture_pg:close(),{ok,_}=application:ensure_all_started(yonder),
    io:format("READY ~s~n",[json:encode(#{port=>ranch:get_port(yonder_tcp),width=>4096,height=>64,
        animals=>Animals,players=>Players,layout=>list_to_binary(Layout),schedulers=>2,retire_ms=>1000})]),
    commands(W).

player_position("dispersed",N)->{42.5+((N-1) rem 8)*512,30.5+(N div 8)*0.2};
player_position("boundary",N)->{255.5+(N rem 2),30.5+(N div 2)*0.2};
player_position("herd",N)->{42.5+(N rem 4)*0.2,30.5+(N div 4)*0.2}.
animal_position("dispersed",N)->{40.5+((N-1) rem 8)*512+((N div 8) rem 8)*0.4,28.5+(N div 64)*0.4};
animal_position("boundary",N)->{252.5+(N rem 16)*0.4,28.5+(N div 16)*0.4};
animal_position("herd",N)->{37.5+(N rem 32)*0.3,27.5+(N div 32)*0.3}.
commands(W)->
    case io:get_line("") of
        "sample\n"->
            {ok,C}=epgsql:connect(yonder_db_config:connection()),
            {ok,_,[{Changed,Updates}]}=epgsql:equery(C,"SELECT count(*),coalesce(sum(revision-1),0)::bigint FROM yonder_entities WHERE world_id=$1 AND kind=5 AND NOT deleted AND revision>1",[W]),
            epgsql:close(C),
            io:format("SAMPLE ~s~n",[json:encode(#{animals_with_committed_updates=>Changed,
                animal_committed_revisions=>Updates,active_regions=>maps:get(regions,yonder_router:status())})]),commands(W);
        "retire\n"->
            Regions=retire(erlang:monotonic_time(millisecond)+20000),
            io:format("RETIRED ~s~n",[json:encode(#{active_regions=>Regions})]),commands(W);
        _->application:stop(yonder),halt(0)
    end.
retire(Deadline)->
    Regions=maps:get(regions,yonder_router:status()),
    case Regions=:=1 orelse erlang:monotonic_time(millisecond)>=Deadline of
        true->Regions;
        false->timer:sleep(100),retire(Deadline)
    end.

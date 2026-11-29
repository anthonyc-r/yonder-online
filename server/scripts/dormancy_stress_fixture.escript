#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).

%% Disposable full-stack fixture for the companion Python dormancy workload.
%% Only natural succession and the region idle delay differ from defaults.
main([Dir,Animals0])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Code}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Code),
    ok=application:load(yonder),application:set_env(yonder,port,0),
    application:set_env(yonder,animals,#{spawn_budget=>0,retire_ms=>1000}),
    application:set_env(yonder,natural_succession,true),
    application:set_env(yonder,metrics_file,filename:join(Dir,"metrics.jsonl")),
    ok=fixture_pg:prepare(filename:join(Dir,"fixture.ymap")),
    [ok=fixture_pg:seed_player(yonder_player:new(user(N),player_position(N)),<<"load-test-only">>)
        ||N<-lists:seq(1,16)],
    Animals=list_to_integer(Animals0),Now=erlang:system_time(millisecond),{C,W}=get(fixture_pg),
    Sites=[begin
        Ids=[begin
            Id=fixture_pg:allocate(animal),
            Base=yonder_animal:new(Id,dog,{site_x(S)+38.5+(N rem 8)*0.4,28.5+(N div 8)*0.4},Now-120000,S*10000+N),
            A=maps:get(animal,Base),I=Base#{animal=>A#{fed_until=>Now-60000}},
            {ok,_,committed}=yonder_pg:execute(C,{mutate,W,Id,yonder_commands:uuid(crypto:strong_rand_bytes(16)),1,
                crypto:hash(sha256,term_to_binary(I)),[{Id,0,0}],[{put,yonder_animal_pg:row(I)}],<<>>}),Id
        end||N<-lists:seq(1,Animals)],{S,Ids}
    end||S<-lists:seq(1,16)],
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_worlds VALUES($1,1,$2)",[W,crypto:hash(sha256,<<"dormancy stress">>)]),
    Minute=Now div 60000,Old=Minute-525600,
    State=lists:foldl(fun(I,S)->yonder_ecology:edit(S,I,#{harvest_due=>Old}) end,
        yonder_ecology:new(0,Old),lists:seq(0,1023)),
    Baseline=binary:copy(<<0,0,128,128,0,0,0,0>>,1024),
    [begin
        X=site_x(S) div 32+1,
        {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_pages(world_id,x,y,baseline,state,protected,borders,tree_capacity,surface)"
            " VALUES($1,$2,0,$3,$4,$5,$6,64,$7)",[W,X,Baseline,State,yonder_ecology:candidates(),binary:copy(<<255>>,128),yonder_ecology:surface(State)]),
        {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_due(world_id,x,y,due_minute,oldest_minute,candidates) VALUES($1,$2,0,$3,$3,$4)",
            [W,X,Old,yonder_ecology:candidates(lists:seq(0,1023))])
    end||S<-lists:seq(1,16)],
    fixture_pg:close(),{ok,_}=application:ensure_all_started(yonder),
    io:format("READY ~s~n",[json:encode(#{port=>ranch:get_port(yonder_tcp),width=>32768,height=>64,
        tile_metres=>4,animals_per_site=>Animals,sites=>16,observed_sites=>8,players=>16,
        natural_succession=>true,schedulers=>2,retire_ms=>1000,ecology_overdue_minutes=>525600})]),
    commands(W,Sites).

site_x(S)->1024+(S-1)*2048.
user(N)->list_to_binary("load_"++integer_to_list(N)).
player_position(N)->{site_x((N-1) rem 8+1)+42.5,30.5+(N div 8)*0.2}.
commands(W,Sites)->
    case io:get_line("") of
        "sample\n"->
            {ok,C}=epgsql:connect(yonder_db_config:connection()),
            put(fixture_pg,{C,W}),
            Records=[site(C,W,S,Ids)||{S,Ids}<-Sites],
            Players=[begin {ok,P}=fixture_pg:load_player(user(N)),
                #{id=>N,x=>maps:get(x,P),y=>maps:get(y,P)} end||N<-lists:seq(1,16)],
            epgsql:close(C),erase(fixture_pg),
            Metrics=yonder_metrics:snapshot(),
            Resource=#{vm_memory_bytes=>erlang:memory(total),rss_bytes=>maps:get(rss_bytes,Metrics,0),
                regions=>maps:get(regions,yonder_router:status()),sessions=>length(ranch:procs(yonder_tcp,connections)),
                region_queue_max=>maps:get(region_queue_max,Metrics,0),run_queue=>erlang:statistics(run_queue)},
            io:format("SAMPLE ~s~n",[json:encode(#{sites=>Records,players=>Players,resources=>Resource,
                timestamp_ms=>erlang:system_time(millisecond)})]),commands(W,Sites);
        "retire\n"->
            Regions=retire(erlang:monotonic_time(millisecond)+20000),
            io:format("RETIRED ~s~n",[json:encode(#{regions=>Regions})]),commands(W,Sites);
        _->application:stop(yonder),halt(0)
    end.
site(C,W,S,Ids)->
    {ok,_,Animals}=epgsql:equery(C,"SELECT e.id,e.revision,e.payload,a.due_ms,a.settled_ms,a.wake_ms"
        " FROM yonder_entities e JOIN yonder_animals a ON a.world_id=e.world_id AND a.entity_id=e.id"
        " WHERE e.world_id=$1 AND e.id=ANY($2::bigint[]) ORDER BY e.id",[W,Ids]),
    X=site_x(S) div 32+1,
    {ok,_,[{Revision,State}]}=epgsql:equery(C,"SELECT revision,state FROM yonder_ecology_pages WHERE world_id=$1 AND x=$2 AND y=0",[W,X]),
    {ok,_,Due}=epgsql:equery(C,"SELECT due_minute,oldest_minute,cursor,next_minute,candidates FROM yonder_ecology_due WHERE world_id=$1 AND x=$2 AND y=0",[W,X]),
    #{site=>S,observed=>S=<8,animals=>length(Animals),animal_hash=>digest(Animals),
      animal_revisions=>lists:sum([R||{_,R,_,_,_,_}<-Animals]),
      animal_settled_ms_min=>lists:min([At||{_,_,_,_,At,_}<-Animals]),
      ecology_revision=>Revision,ecology_hash=>digest({Revision,State,Due}),
      ecology_harvest_remaining=>length([I||I<-lists:seq(0,1023),maps:get(harvest_due,yonder_ecology:cell(State,I))=/=0]),
      ecology_due=>case Due of []->null;[{At,_,_,_,_}]->At end}.
digest(T)->binary:encode_hex(crypto:hash(sha256,term_to_binary(T,[deterministic]))).
retire(Deadline)->
    Regions=maps:get(regions,yonder_router:status()),
    case Regions=:=1 orelse erlang:monotonic_time(millisecond)>=Deadline of
        true->Regions;
        false->timer:sleep(100),retire(Deadline)
    end.

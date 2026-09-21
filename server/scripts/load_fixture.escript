#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).

%% Test-only listener. Refuses a nonempty directory; never uses server/data.
main([Dir0, Port0, Count0, Layout]) ->
    Root = filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true = code:add_patha(P) || P <- filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    Dir = filename:absname(Dir0),
    {ok,fixture_pg,FixtureCode}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",FixtureCode),
    {ok, []} = file:list_dir(Dir),
    ok = file:set_cwd(Dir),
    ok = application:load(yonder),
    application:set_env(yonder, port, list_to_integer(Port0)),
    case os:getenv("YONDER_LOAD_PUBLIC") of "1"->application:set_env(yonder,ip,{0,0,0,0});_->ok end,
    application:set_env(yonder, metrics_file, filename:join(Dir,"metrics.jsonl")),
    Path = filename:join(Dir,"fixture.ymap"),
    D = 512,
    Terrain=os:getenv("YONDER_LOAD_TERRAIN"),
    Corners = maps:from_list([{{X,Y},{case Terrain of "steep"->40+80*X;_->40 end,grass,20}}
        || Y <- lists:seq(0,D), X <- lists:seq(0,D)]),
    ok = yonder_map:save(Path, #{width=>D,height=>D,spawn=>{256.0,256.0,0.0},corners=>Corners}),
    application:set_env(yonder, map_file, Path),
    ok = fixture_pg:prepare(Path),
    N = list_to_integer(Count0), Side = ceil(math:sqrt(N)),
    [begin
        Pos = case Layout of
            "dense" -> {256.0+(I rem 10)*0.1,256.0+(I rem 7)*0.1};
            "spread" -> {16.0+((I-1) rem Side)*480.0/Side,16.0+((I-1) div Side)*480.0/Side}
        end,
        Player=yonder_player:new(list_to_binary("load_"++integer_to_list(I)),Pos),
        Equipped=case os:getenv("YONDER_LOAD_EQUIPMENT") of
            "1"->Items=[yonder_item:new(fixture_pg:allocate(item),list_to_atom("plate_"++atom_to_list(S)),100.0)||S<-yonder_equipment:slots()],
                Equipment=maps:from_list([{S,maps:get(id,Item)}||{S,Item}<-lists:zip(yonder_equipment:slots(),Items)]),
                Player#{inventory=>Items,equipment=>Equipment,strength_effort=>99.5};
            _->Player end,
        ok = fixture_pg:seed_player(Equipped,<<"load-test-only">>)
    end || I <- lists:seq(1,N)],
    fixture_pg:close(),
    {ok,_} = application:ensure_all_started(yonder),
    {ok,Bin} = file:read_file(Path),
    io:format("READY ~s~n", [json:encode(#{port=>ranch:get_port(yonder_tcp),
        map_sha256=>binary:encode_hex(crypto:hash(sha256,Bin)), tiles=>D,
        storage_backend=>postgres,
        profiled=>os:getenv("YONDER_PROFILE_REGIONS")=:= "1",
        schedulers=>erlang:system_info(schedulers_online), runtime=>list_to_binary(erlang:system_info(system_version))})]),
    case os:getenv("YONDER_PROFILE_REGIONS") of
        "1"->spawn(fun()->
            Delay=case os:getenv("YONDER_PROFILE_DELAY_MS") of false->35000; Value->list_to_integer(Value) end,
            timer:sleep(Delay),
            eprof:start(),eprof:start_profiling([P || {_,P,_}<-yonder_router:owners()]),
            timer:sleep(5000),eprof:stop_profiling(),
            eprof:log(filename:join(Dir,"region-profile.txt")),
            eprof:analyze(total,[{sort,time}]),eprof:stop()
        end);
        _->ok
    end,
    commands();
main(_) -> error({usage,"EMPTY_DIRECTORY PORT PLAYER_COUNT spread|dense"}).

commands() ->
    case io:get_line("") of
        "restart\n" -> exit(whereis(yonder_router), kill), commands();
        "stop\n" ->
            whereis(yonder_metrics) ! sample,
            yonder_metrics:snapshot(),
            application:stop(yonder), halt(0);
        eof -> application:stop(yonder), halt(0);
        _ -> commands()
    end.

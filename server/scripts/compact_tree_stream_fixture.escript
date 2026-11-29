#!/usr/bin/env escript
%%! +S 4:4
-mode(compile).
main([Directory]) ->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Code}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Code),
    ok=application:load(yonder),application:set_env(yonder,port,0),
    application:set_env(yonder,animals,#{spawn_budget=>0}),
    application:set_env(yonder,metrics_file,filename:join(Directory,"metrics.jsonl")),
    ok=fixture_pg:prepare(filename:join(Directory,"fixture.ymap")),
    ok=fixture_pg:seed_player(yonder_player:new(<<"tree_stream">>,{255.5,255.5})),
    fixture_pg:close(),{ok,_}=application:ensure_all_started(yonder),
    io:format("READY ~s~n",[json:encode(#{port=>ranch:get_port(yonder_tcp),protocol=>yonder_proto:protocol_version()})]),
    io:get_line(""),application:stop(yonder),halt(0).

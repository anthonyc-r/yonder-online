#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Dir])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Code}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Code),
    ok=application:load(yonder),application:set_env(yonder,port,0),application:set_env(yonder,animals,#{spawn_budget=>0}),
    Path=filename:join(Dir,"fixture.ymap"),
    Corners=maps:from_list([{{X,Y},{80,grass,20}}||X<-lists:seq(0,64),Y<-lists:seq(0,32)]),
    ok=yonder_map:save(Path,#{width=>64,height=>32,spawn=>{10.5,10.5,0.0},corners=>Corners}),ok=fixture_pg:prepare(Path),
    Needle=yonder_item:new(fixture_pg:next_item_id(),sewing_needle,100.0),
    Banner=(yonder_item:new(fixture_pg:next_item_id(),banner,100.0))#{damage=>4},
    P=yonder_player:new(<<"crafter">>,{10.5,10.5}),Skills=maps:get(skills,P),
    ok=fixture_pg:seed_player(P#{inventory=>[Needle,Banner],selected=>0,skills=>Skills#{clothmaking=>100.0}},<<"fixture">>),
    ok=fixture_pg:seed_player(yonder_player:new(<<"collector">>,{10.5,10.5}),<<"fixture">>),
    fixture_pg:close(),{ok,_}=application:ensure_all_started(yonder),
    io:format("READY ~s~n",[json:encode(#{port=>ranch:get_port(yonder_tcp),banner=>maps:get(id,Banner),needle=>maps:get(id,Needle)})]),
    loop().
loop()->case io:get_line("") of
    "restart\n"->application:stop(yonder),{ok,_}=application:ensure_all_started(yonder),io:format("RESTARTED ~B~n",[ranch:get_port(yonder_tcp)]),loop();
    _->application:stop(yonder),halt(0) end.

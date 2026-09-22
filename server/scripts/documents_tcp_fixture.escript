#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Dir])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Code}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Code),
    ok=application:load(yonder),application:set_env(yonder,port,0),
    application:set_env(yonder,animals,#{spawn_budget=>0}),
    Path=filename:join(Dir,"fixture.ymap"),
    Corners=maps:from_list([{{X,Y},{80,grass,20}}||X<-lists:seq(0,512),Y<-lists:seq(0,32)]),
    ok=yonder_map:save(Path,#{width=>512,height=>32,spawn=>{255.75,10.5,0.0},corners=>Corners}),ok=fixture_pg:prepare(Path),
    Paper=yonder_item:new(fixture_pg:next_item_id(),paper,50.0),
    Pen=(yonder_item:new(fixture_pg:next_item_id(),fountain_pen,100.0))#{ink_ul=>2000,ink_ql=>50.0},
    Bottle=yonder_item:new(fixture_pg:next_item_id(),ink_bottle,50.0),
    Coins=(yonder_item:new(fixture_pg:next_item_id(),gold_coin,100.0,0.1))#{coins=>10},
    P=yonder_player:new(<<"scribe">>,{255.75,10.5}),Skills=maps:get(skills,P),
    ok=fixture_pg:seed_player(P#{inventory=>[Paper,Pen,Bottle],selected=>1,skills=>Skills#{writing=>100.0}},<<"fixture">>),
    ok=fixture_pg:seed_player((yonder_player:new(<<"reader">>,{256.25,10.5}))#{inventory=>[Coins]},<<"fixture">>),
    fixture_pg:close(),{ok,_}=application:ensure_all_started(yonder),
    io:format("READY ~s~n",[json:encode(#{port=>ranch:get_port(yonder_tcp),paper=>maps:get(id,Paper),pen=>maps:get(id,Pen),bottle=>maps:get(id,Bottle),coins=>maps:get(id,Coins)})]),
    _=io:get_line(""),application:stop(yonder),halt(0).

#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
    ok=application:load(yonder),{ok,Modules}=application:get_key(yonder,modules),ok=code:ensure_modules_loaded(Modules),
    {ok,_}=application:ensure_all_started(crypto),
    %% No full-size refuge fits this island; the compact footprint does.
    Corners=maps:from_list([{{X,Y},{case X>=16 andalso X=<34 andalso Y>=16 andalso Y=<34 of true->20;false->-50 end,dirt,-100}}
      ||X<-lists:seq(0,64),Y<-lists:seq(0,64)]),
    File=filename:join(Directory,"compact-refuge.ymap"),
    ok=yonder_map:save(File,#{width=>64,height=>64,spawn=>{17.0,17.0,0.0},corners=>Corners,trees=>#{}}),
    ok=fixture_pg:prepare(File),application:set_env(yonder,starter_refuge,auto),
    {C,W}=get(fixture_pg),Now=erlang:system_time(millisecond),
    %% An old failed bootstrap must no longer suppress the smaller search.
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_civic_refuges(world_id,error) VALUES($1,$2)",[W,<<"No clear refuge site: configure starter_refuge = {X,Y} before enabling the refuge">>]),
    tx(fun()->yonder_civic_refuge_pg:bootstrap(C,W,Now) end),
    {ok,[F]}=yonder_civic_pg:page(C,W,10,0),
    25=maps:get(x,F),25=maps:get(y,F),
    []=maps:get(towers,F),[]=maps:get(walls,F),8=length(maps:get(guards,F)),
    [{_,#{type:=watchtower}}]=yonder_civic_guard_pg:entities(C,W,[maps:get(id,F)]),
    [{_,#{type:=settlement_trader}}]=yonder_civic_guard_pg:entities(C,W,[maps:get(trader,F)]),
    {29.0,25.0}=yonder_civic_refuge_pg:spawn(C,W,{17.0,17.0}),
    {ok,_,[{null}]}=epgsql:equery(C,"SELECT error FROM yonder_civic_refuges WHERE world_id=$1",[W]),
    tx(fun()->yonder_civic_refuge_pg:bootstrap(C,W,Now+1000) end),
    {ok,[F]}=yonder_civic_pg:page(C,W,10,0),
    tx(fun()->yonder_civic_refuge_pg:tick(C,W,F,Now+1800001) end),
    {ok,[Repaired]}=yonder_civic_pg:page(C,W,10,0),
    true=maps:get(trader,F)=:=maps:get(trader,Repaired),
    io:format("PASS compact refuge, legacy failure recovery, guarded tower, trader, spawn and idempotence~n").
tx(F)->{C,_}=get(fixture_pg),epgsql:with_transaction(C,fun(_)->F() end,#{ensure_committed=>true,reraise=>true}).

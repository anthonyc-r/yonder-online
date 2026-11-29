#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Dir])->
 Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
 [code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
 {ok,fixture_pg,Code}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
 {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Code),
 ok=application:load(yonder),application:set_env(yonder,port,0),application:set_env(yonder,animals,#{spawn_budget=>0}),application:set_env(yonder,starter_refuge,disabled),
 Path=filename:join(Dir,"traps.ymap"),Corners=maps:from_list([{{X,Y},{80,grass,20}}||X<-lists:seq(0,512),Y<-lists:seq(0,32)]),
 ok=yonder_map:save(Path,#{width=>512,height=>32,spawn=>{10.0,10.0,0.0},corners=>Corners}),ok=fixture_pg:prepare(Path),
 Basket=(at(item(twig_basket),10,10))#{fitted_trap=>trap(trap_thorn_lash),contents=>[item(rock)]},
 Pit=(at(trap(trap_wooden_pit),256,10))#{fixed=>true},
 Lock=(item(lock))#{lock_id=>12345},
 Chest=(at(item(chest),11,10))#{fitted_trap=>trap(trap_spring_barb),fitted_lock=>Lock},
 [ok=fixture_pg:save_ground_item(I)||I<-[Basket,Pit,Chest]],
 [ok=fixture_pg:seed_player((yonder_player:new(Name,Pos))#{inventory=>[item(crafting_knife)],selected=>0},<<"fixture">>)||{Name,Pos}<-[{<<"carrier">>,{10.0,10.0}},{<<"walker">>,{255.8,10.5}},{<<"follower">>,{255.8,10.5}}]],
 fixture_pg:close(),{ok,_}=application:ensure_all_started(yonder),
 io:format("READY ~s~n",[json:encode(#{port=>ranch:get_port(yonder_tcp),basket=>maps:get(id,Basket),chest=>maps:get(id,Chest),pit=>maps:get(id,Pit)})]),
 _=io:get_line(""),application:stop(yonder),halt(0).
item(T)->yonder_item:new(fixture_pg:next_item_id(),T,80.0).
trap(T)->Now=erlang:system_time(millisecond),(item(T))#{trap=>#{state=>armed,armed_at=>Now,expires=>Now+72*3600000,component_quality=>80.0}}.
at(I,X,Y)->I#{tile_x=>X,tile_y=>Y,ox=>0.5,oy=>0.5}.

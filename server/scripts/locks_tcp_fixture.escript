#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Dir])->
 Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
 [code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
 {ok,fixture_pg,Code}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
 {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Code),
 ok=application:load(yonder),application:set_env(yonder,port,0),application:set_env(yonder,animals,#{spawn_budget=>0}),
 Path=filename:join(Dir,"locks.ymap"),Corners=maps:from_list([{{X,Y},{80,grass,20}}||X<-lists:seq(0,64),Y<-lists:seq(0,32)]),
 ok=yonder_map:save(Path,#{width=>64,height=>32,spawn=>{10.85,10.5,0.0},corners=>Corners}),ok=fixture_pg:prepare(Path),
 DoorLock=item(lock),ChestLock=item(lock),BoatLock=item(lock),
 Door=(ground(item(building_plan)))#{finished=>true,tiles=>[{10,10}],sections=>#{{v,11,10}=>#{type=>wooden_door,progress=>10,required=>10,quality=>80.0,damage=>0,open=>true,fitted_lock=>DoorLock}},roofs=>#{}},
 Chest=(ground(item(chest)))#{contents=>[item(rock)]},
 Sid=fixture_pg:next_item_id(),Boat=yonder_vessel:new(Sid,rowboat,{42.0,46.0},0.0,erlang:system_time(millisecond)),V=maps:get(vessel,Boat),
 Hold=(item(ship_hold))#{ship_id=>Sid,fixed=>true,hold_capacity=>20,contents=>[item(rock)]},
 Ship=Boat#{floor_z=>8.0,fitted_lock=>BoatLock,contents=>[Hold],vessel=>V#{launched=>true,remaining=>[],holds=>[maps:get(id,Hold)]}},
 [ok=fixture_pg:save_ground_item(I)||I<-[Door,Chest,Ship]],
 DoorKey=key(DoorLock),ChestKey=key(ChestLock),BoatKey=key(BoatLock),
 Owner=yonder_player:new(<<"owner">>,{10.85,10.5}),
 ok=fixture_pg:seed_player(Owner#{inventory=>[ChestLock,DoorKey,ChestKey,BoatKey],selected=>0},<<"fixture">>),
 Visitor=yonder_player:new(<<"visitor">>,{10.85,10.5}),
 ok=fixture_pg:seed_player(Visitor#{inventory=>[item(lockpicks)],selected=>0,skills=>(maps:get(skills,Visitor))#{lockpicking=>40.0}},<<"fixture">>),
 fixture_pg:close(),{ok,_}=application:ensure_all_started(yonder),
 io:format("READY ~s~n",[json:encode(#{port=>ranch:get_port(yonder_tcp),chest=>maps:get(id,Chest),chest_lock=>maps:get(id,ChestLock),boat=>Sid,boat_key=>maps:get(id,BoatKey),door_key=>maps:get(id,DoorKey)})]),
 _=io:get_line(""),application:stop(yonder),halt(0).
item(T)->yonder_item:new(fixture_pg:next_item_id(),T,80.0).
key(L)->(item(key))#{lock_id=>maps:get(id,L)}.
ground(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.

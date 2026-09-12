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
 application:set_env(yonder,metrics_file,filename:join(Dir,"metrics.jsonl")),
 ok=fixture_pg:prepare(filename:join(Dir,"fixture.ymap")),
 ok=fixture_pg:seed_player(yonder_player:new(<<"scenery">>,{42.5,30.5}),<<"fixture">>),
 Now=erlang:system_time(millisecond),Id=fixture_pg:allocate(item),
 Empty=(yonder_item:make_corpse(Id,<<"stream regression">>,[],Now-86400000*30))#{tile_x=>42,tile_y=>30,ox=>0.5,oy=>0.5},
 ok=fixture_pg:save_ground_item(Empty),
 Children=[yonder_item:new(fixture_pg:allocate(item),stick,50.0,1.0)||_<-lists:seq(1,103)],
 Corpse=Empty#{contents=>Children},gone=yonder_item:settle(Corpse,Now),
 {C,W}=get(fixture_pg),
 %% Test setup on the disposable database only. Death can legitimately create
 %% this larger inventory, while ordinary decay transactions allow 64 rows.
 [begin {ok,1}=epgsql:equery(C,"INSERT INTO yonder_entities(world_id,id,kind,region_x,region_y,chunk_x,chunk_y,container_id,payload) VALUES($1,$2,2,0,0,1,0,$3,$4)",
  [W,maps:get(id,I),Id,yonder_transfer_pg:item_payload(I)]) end||I<-Children],
 {ok,1}=epgsql:equery(C,"UPDATE yonder_entities SET payload=$3 WHERE world_id=$1 AND id=$2",[W,Id,yonder_transfer_pg:item_payload(Corpse)]),
 fixture_pg:close(),{ok,_}=application:ensure_all_started(yonder),
 io:format("READY ~s~n",[json:encode(#{port=>ranch:get_port(yonder_tcp),corpse_items=>103})]),
 io:get_line(""),application:stop(yonder),halt(0).

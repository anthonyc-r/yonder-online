#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Dir,Width,Dormant])->
 Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
 [code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
 {ok,fixture_pg,Code}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
 {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Code),
 ok=application:load(yonder),application:set_env(yonder,port,0),application:set_env(yonder,animals,#{spawn_budget=>0}),
 application:set_env(yonder,metrics_file,filename:join(Dir,"metrics.jsonl")),
 ok=fixture_pg:prepare(filename:join(Dir,"fixture.ymap")),
 [ok=fixture_pg:seed_player(yonder_player:new(list_to_binary("load_"++integer_to_list(N)),{42.5,30.5+N*0.2}),<<"load-test-only">>)||N<-lists:seq(1,2)],
 Now=erlang:system_time(millisecond),
 [begin I=yonder_animal:new(fixture_pg:allocate(animal),dog,{40.5+(N rem 8)*0.4,28.5+(N div 8)*0.4},Now,N),
  {C,W}=get(fixture_pg),Id=maps:get(id,I),
  {ok,_,committed}=yonder_pg:execute(C,{mutate,W,Id,yonder_commands:uuid(crypto:strong_rand_bytes(16)),1,crypto:hash(sha256,term_to_binary(I)),[{Id,0,0}],[{put,yonder_animal_pg:row(I)}],<<>>}) end||N<-lists:seq(1,64)],
 {SeedC,World}=get(fixture_pg),seed_dormant(SeedC,World,list_to_integer(Dormant),Now),fixture_pg:close(),{ok,_}=application:ensure_all_started(yonder),
 io:format("READY ~s~n",[json:encode(#{port=>ranch:get_port(yonder_tcp),width=>list_to_integer(Width),height=>64,animals=>64,dormant=>list_to_integer(Dormant),players=>2,schedulers=>2})]),
 io:get_line(""),
 {ok,Check}=epgsql:connect(yonder_db_config:connection()),
 {ok,_,[{Changed,Updates}]}=epgsql:equery(Check,"SELECT count(*),coalesce(sum(revision-1),0)::bigint FROM yonder_entities WHERE world_id=$1 AND kind=5 AND chunk_x<8 AND revision>1",[World]),
 {ok,_,[{Settled}]}=epgsql:equery(Check,"SELECT count(*) FROM yonder_animals WHERE world_id=$1 AND entity_id>360287970190639680 AND due_ms>$2",[World,Now]),
 epgsql:close(Check),Status=yonder_router:status(),
 io:format("FINAL ~s~n",[json:encode(#{animals_with_committed_updates=>Changed,animal_committed_revisions=>Updates,dormant_events_settled=>Settled,active_regions=>maps:get(regions,Status)})]),
 application:stop(yonder),halt(0).

%% Bulk loading is test setup only. Keep remote records outside player residency
%% and within the normal per-chunk payload budget; runtime updates use all guards.
seed_dormant(_,_,0,_)->ok;
seed_dormant(C,W,N,Now)->
 {ok,[],[]}=epgsql:squery(C,"CREATE TEMP TABLE animal_templates(n integer, x integer, y integer, payload bytea)"),
 [begin X=(8+K div 2)*32+16,Y=(K rem 2)*32+16,
  I=yonder_animal:new(yonder_identity:entity(animal,1),dog,{X+0.5,Y+0.5},Now,K),A=maps:get(animal,I),
  Due=I#{animal=>A#{fed_until=>Now-1}},
  {ok,1}=epgsql:equery(C,"INSERT INTO animal_templates VALUES($1,$2,$3,$4)",[K,X,Y,yonder_transfer_pg:item_payload(Due)]) end||K<-lists:seq(0,4079)],
 {ok,[],[]}=epgsql:squery(C,"ALTER TABLE yonder_entities DISABLE TRIGGER USER"),
 {ok,[],[]}=epgsql:squery(C,"ALTER TABLE yonder_animals DISABLE TRIGGER USER"),
 try
  {ok,N}=epgsql:equery(C,"INSERT INTO yonder_entities(world_id,id,kind,region_x,region_y,chunk_x,chunk_y,payload) SELECT $1,360287970190639680+n.i,5,t.x/256,t.y/256,t.x/32,t.y/32,t.payload FROM generate_series(1,$2::bigint) n(i) JOIN animal_templates t ON t.n=n.i%4080",[W,N]),
  {ok,N}=epgsql:equery(C,"INSERT INTO yonder_animals(world_id,entity_id,species,region_x,region_y,tile_x,tile_y,owner_id,due_ms,settled_ms) SELECT $1,360287970190639680+n.i,3,t.x/256,t.y/256,t.x,t.y,0,$3,$3 FROM generate_series(1,$2::bigint) n(i) JOIN animal_templates t ON t.n=n.i%4080",[W,N,Now-1])
 after epgsql:squery(C,"ALTER TABLE yonder_entities ENABLE TRIGGER USER"),epgsql:squery(C,"ALTER TABLE yonder_animals ENABLE TRIGGER USER") end,
 {ok,_}=epgsql:equery(C,"INSERT INTO yonder_animal_population SELECT world_id,region_x,region_y,species,count(*) FROM yonder_animals WHERE world_id=$1 GROUP BY world_id,region_x,region_y,species ON CONFLICT(world_id,region_x,region_y,species) DO UPDATE SET population=EXCLUDED.population",[W]),
 {ok,[],[]}=epgsql:squery(C,"ANALYZE yonder_entities"),{ok,[],[]}=epgsql:squery(C,"ANALYZE yonder_animals"),ok.

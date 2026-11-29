#!/usr/bin/env escript
%%! +S 4:4
-mode(compile).
main([Port,Output])->
 Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
 [code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
 application:load(yonder),application:ensure_all_started(epgsql),application:set_env(yonder,animals,#{spawn_budget=>0}),
 Opt=#{host=>"127.0.0.1",port=>list_to_integer(Port),username=>"yonder_test",database=>"postgres"},
 {ok,C}=epgsql:connect(Opt),ok=yonder_pg:migrate(C),Now=erlang:system_time(millisecond),
 {ok,W}=yonder_pg:execute(C,{create_world,<<"animal-capacity">>,65535,65535,crypto:hash(sha256,<<"capacity">>)}),
 {ok,Epoch}=yonder_pg:execute(C,{claim_runtime,W,1}),
 {ok,[],[]}=epgsql:squery(C,"CREATE TEMP TABLE animal_templates(n integer, x integer, y integer, payload bytea)"),
 [begin X=(N rem 64)*1024+20,Y=(N div 64)*1024+20,
  I=yonder_animal:new(yonder_identity:entity(animal,1),dog,{X+0.5,Y+0.5},Now,N),A=maps:get(animal,I),Due=I#{animal=>A#{fed_until=>Now-1}},
  {ok,1}=epgsql:equery(C,"INSERT INTO animal_templates VALUES($1,$2,$3,$4)",[N,X,Y,yonder_transfer_pg:item_payload(Due)]) end||N<-lists:seq(0,4095)],
 Results=[begin load(C,W,N,Now),io:format("Measuring ~B dormant records~n",[N]),sample(C,Opt,W,Epoch,N,Now) end||N<-[0,100000,1000000,2000000]],
 {ok,_,DensityPlan}=epgsql:equery(C,"EXPLAIN (ANALYZE,BUFFERS) WITH RECURSIVE members AS ("
  "SELECT id,octet_length(payload)*2+1024 cost,1 depth FROM yonder_entities WHERE world_id=$1"
  " AND chunk_x=0 AND chunk_y=0 AND kind<>1 AND container_id IS NULL AND NOT deleted"
  " UNION ALL SELECT e.id,octet_length(e.payload)*2+1024,m.depth+1 FROM yonder_entities e"
  " JOIN members m ON e.container_id=m.id WHERE e.world_id=$1 AND NOT e.deleted AND m.depth<64)"
  " SELECT count(*),coalesce(sum(cost),0)::bigint FROM (SELECT cost FROM members LIMIT 4097) bounded",[W]),
 AI=[ai(Width,Now)||Width<-[512,8192,65535]],
 {ok,_,[{Bytes}]}=epgsql:equery(C,"SELECT pg_total_relation_size('yonder_entities')+pg_total_relation_size('yonder_animals')",[]),
 Report=#{qualification=>false,scope=><<"Component measurements, not end-to-end gameplay latency qualification">>,
  erlang=>list_to_binary(erlang:system_info(system_version)),schedulers=>erlang:system_info(schedulers_online),
  concurrency=>#{foreground_connections=>1,background_connections=>1},ai=>AI,storage=>Results,database_bytes=>Bytes,density_query_plan=>[Line||{Line}<-DensityPlan],
  density_query_indexed=>lists:any(fun({Line})->binary:match(Line,<<"yonder_entity_density_chunk">>)=/=nomatch end,DensityPlan)},
 file:write_file(Output,json:encode(Report)),epgsql:close(C).
load(_,_,0,_)->ok;
load(C,W,N,Now)->
 {ok,_,[{Old}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_animals WHERE world_id=$1",[W]),
 %% Only disposable fixture loading bypasses triggers, never measured work.
 {ok,[],[]}=epgsql:squery(C,"ALTER TABLE yonder_entities DISABLE TRIGGER USER"),
 {ok,[],[]}=epgsql:squery(C,"ALTER TABLE yonder_animals DISABLE TRIGGER USER"),
 try
  {ok,_}=epgsql:equery(C,"INSERT INTO yonder_entities(world_id,id,kind,region_x,region_y,chunk_x,chunk_y,payload) SELECT $1,360287970189639680+n.i,5,t.x/256,t.y/256,t.x/32,t.y/32,t.payload FROM generate_series($2::bigint,$3::bigint) n(i) JOIN animal_templates t ON t.n=n.i%4096",[W,Old+1,N]),
  {ok,_}=epgsql:equery(C,"INSERT INTO yonder_animals(world_id,entity_id,species,region_x,region_y,tile_x,tile_y,owner_id,due_ms) SELECT $1,360287970189639680+n.i,3,t.x/256,t.y/256,t.x,t.y,0,$4 FROM generate_series($2::bigint,$3::bigint) n(i) JOIN animal_templates t ON t.n=n.i%4096",[W,Old+1,N,Now-1])
 after epgsql:squery(C,"ALTER TABLE yonder_entities ENABLE TRIGGER USER"),epgsql:squery(C,"ALTER TABLE yonder_animals ENABLE TRIGGER USER") end,
 {ok,_}=epgsql:equery(C,"INSERT INTO yonder_animal_population SELECT world_id,region_x,region_y,species,count(*) FROM yonder_animals WHERE world_id=$1 GROUP BY world_id,region_x,region_y,species ON CONFLICT(world_id,region_x,region_y,species) DO UPDATE SET population=EXCLUDED.population",[W]),
 {ok,[],[]}=epgsql:squery(C,"ANALYZE yonder_entities"),{ok,[],[]}=epgsql:squery(C,"ANALYZE yonder_animals"),ok.
sample(C,Opt,W,Epoch,N,Now)->
 Parent=self(),Pid=spawn_link(fun()->{ok,B}=epgsql:connect(Opt),background(B,W,Epoch,Now,Parent,0) end),
 Samples=[begin {Us,{ok,_,[_]}}=timer:tc(epgsql,equery,[C,"SELECT generation FROM yonder_worlds WHERE id=$1",[W]]),timer:sleep(1),Us end||_<-lists:seq(1,1000)],
 Pid!stop,Count=receive {background,Pid,K}->K after 30000->error(background_timeout) end,
 #{dormant=>N,foreground_read_p95_us=>p95(Samples),foreground_read_max_us=>lists:max(Samples),background_batches=>Count}.
background(C,W,E,Now,Parent,N)->
 receive stop->epgsql:close(C),Parent!{background,self(),N}
 after 10->{ok,Notices}=yonder_pg:execute(C,{runtime,E,{animal_work,W,1,Now}}),
  ok=yonder_pg:execute(C,{runtime,E,{animal_ack,W,1,Notices}}),background(C,W,E,Now,Parent,N+1) end.
ai(Width,Now)->
 Animals=[yonder_animal:new(yonder_identity:entity(animal,N),case N rem 5 of 0->wolf;_->dog end,{20.0+(N rem 8),20.0+(N div 8)},Now,N)||N<-lists:seq(1,64)],
 Ids=maps:from_list([{maps:get(id,I),I}||I<-Animals]),
 W=#{width=>Width,height=>Width,items=>Ids,items_by_chunk=>#{{0,0}=>maps:from_keys(maps:keys(Ids),true)},walls=>#{},expansion_walls=>#{},trees=>#{},tree_at=>#{},
  corners=>maps:from_list([{{X,Y},{80,grass,20}}||X<-lists:seq(0,40),Y<-lists:seq(0,40)])},
 Ps=[#{id=>1,x=>22.0,y=>22.0,mine_cell=>0}],Slice=lists:sublist(Animals,16),
 [yonder_animal_sim:step(W,I,Ps,Now)||I<-Slice],
 Samples=[begin {Us,_}=timer:tc(fun()->[yonder_animal_sim:step(W,I,Ps,Now)||I<-Slice] end),Us end||_<-lists:seq(1,1000)],
 #{map_width=>Width,nearby_animals=>64,animals_per_slice=>16,p95_us=>p95(Samples),retained_bytes=>erlang:external_size(W)}.
p95(L)->lists:nth(ceil(length(L)*0.95),lists:sort(L)).

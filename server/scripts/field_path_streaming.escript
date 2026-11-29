#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory])->
 Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
 [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
 {ok,fixture_pg,Code}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
 {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Code),
 application:load(yonder),application:set_env(yonder,port,0),application:set_env(yonder,animals,#{spawn_budget=>0}),
 File=filename:join(Directory,"fields.ymap"),Now=erlang:system_time(millisecond),Minute=Now div 60000,
 Corners=maps:from_list([{{X,Y},case X>=15 andalso X=<16 andalso Y>=10 andalso Y=<11 of
     true->{80,rock,80};false->{80,fertile_silt,20} end}||X<-lists:seq(0,32),Y<-lists:seq(0,32)]),
 ok=yonder_map:save(File,#{width=>32,height=>32,spawn=>{11.5,10.5,0.0},corners=>Corners}),
 ok=fixture_pg:prepare(File),{C,W}=get(fixture_pg),
 {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_worlds(world_id,format_version,generation_seed) VALUES($1,1,$2)",[W,crypto:hash(sha256,<<"fields">>)]),
 S0=yonder_ecology:new(17,Minute),S1=yonder_ecology:edit(S0,331,#{cover=>1,use=>3}),
 S=yonder_ecology:edit(S1,333,#{cover=>10,use=>1,density=>2,maintained=>Minute-86400}),
 {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_pages(world_id,x,y,baseline,state,protected,borders,tree_capacity,surface) VALUES($1,0,0,$2,$3,$4,$5,0,$6)",
     [W,binary:copy(<<1,4,128,128,0,17,0,230>>,1024),S,yonder_ecology:candidates(),binary:copy(<<255>>,128),yonder_ecology:surface(S)]),
 Crop=(at(item(wheat_crop,0.2),11))#{crop=>wheat,planted_at=>Now-172800001,crop_at=>Now,crop_damage=>0.0,seed_quality=>80.0},
 Packed=at(item(packed_dirt,20.0),12),Road=at(item(gravel_path,20.0),13),
 [ok=fixture_pg:save_ground_item(O)||O<-[Crop,Packed,Road]],
 Farmer=(yonder_player:new(<<"farmer">>,{11.5,10.5}))#{selected=>0,
     inventory=>[item(metal_rake,1.2),item(wheat_seed,1.0),item(compost,2.0)],skills=>(maps:get(skills,yonder_player:new(<<"skills">>,{11.5,10.5})))#{farming=>100.0}},
 Paver=(yonder_player:new(<<"paver">>,{12.5,10.5}))#{selected=>0,inventory=>[item(mallet,1.1),item(aggregate,40.0)]},
 Keeper=(yonder_player:new(<<"keeper">>,{13.5,10.5}))#{selected=>0,inventory=>[item(heather_broom,1.25),item(metal_rake,1.2)]},
 Forager=(yonder_player:new(<<"forager">>,{14.5,10.5}))#{selected=>none},
 [ok=fixture_pg:seed_player(P)||P<-[Farmer,Paver,Keeper,Forager]],
 {ok,Sup}=yonder_sup:start_link(),
 try
  {ok,F,_,_,_,_,_,_}=yonder_world:join(self(),<<"farmer">>),
  wait(fun()->case yonder_ecology_cache:peek({0,0}) of {_,_}->true;_->false end end,300),
  work(F,420,{1,10,10,0,0},0),
  #{use:=2}=cell(C,W,330),
  {ok,_}=yonder_world:select_item(F,1),work(F,500,{1,10,10,0,0},0),#{use:=3}=cell(C,W,330),
  {ok,_}=yonder_world:select_item(F,0),work(F,422,{4,0,0,0,maps:get(id,Crop)},0),
  #{use:=2,fertility:= -5}=cell(C,W,331),
  {ok,Saved}=fixture_pg:load_player(<<"farmer">>),
  [Harvest]=[I||#{type:=wheat}=I<-maps:get(inventory,Saved)],
  true=yonder_item:weight(Harvest)>2.0,
  {ok,_}=yonder_world:select_item(F,2),work(F,1444,{1,11,10,0,0},0),#{fertility:=0}=cell(C,W,331),
  {ok,P,_,_,_,_,_,_}=yonder_world:join(self(),<<"paver">>),work(P,1440,{1,12,10,0,0},0),
  #{use:=1,cover:=10,density:=0}=cell(C,W,332),
  {ok,K,_,_,_,_,_,_}=yonder_world:join(self(),<<"keeper">>),work(K,1442,{1,13,10,0,0},1),
  #{density:=2}=cell(C,W,333),
  {ok,_}=yonder_world:select_item(K,1),work(K,1442,{1,13,10,0,0},0),#{density:=0}=cell(C,W,333),
  {ok,H,_,_,_,_,_,_}=yonder_world:join(self(),<<"forager">>),
  %% Simulate ecology publication lag: cached cover says grass while the
  %% authoritative tile remains fertile silt. Completion reads only its cell.
  sys:replace_state(yonder_ecology_cache,fun(Cache)->
      [{{0,0},{Rev,Surface}}]=ets:lookup(yonder_ecology_cache,{0,0}),
      <<Head:334/binary,_:8,Tail/binary>>=Surface,
      ets:insert(yonder_ecology_cache,{{0,0},{Rev,<<Head/binary,0,Tail/binary>>}}),Cache end),
  work(H,4,{1,14,10,0,0},0),
  #{harvest_due:=ForageDue}=cell(C,W,334),true=ForageDue>=Minute+1440,
  work(H,4,{1,15,10,0,0},0),
  #{cover:=17,harvest_due:=StoneDue,fertility:=0}=cell(C,W,335),true=StoneDue>=Minute+1440,
  #{enabled:=false}=yonder_ecology_jobs:status(),
  io:format("PASS live generated fields and paths: bounded reads, silt yield, planting, harvest, compost, construction and clearing while succession is paused~n")
 after unlink(Sup),Ref=monitor(process,Sup),exit(Sup,shutdown),receive {'DOWN',Ref,process,Sup,_}->ok after 5000->error(shutdown_timeout) end end.
item(Type,Kg)->yonder_item:new(fixture_pg:next_item_id(),Type,80.0,Kg).
at(I,X)->I#{tile_x=>X,tile_y=>10,ox=>0.5,oy=>0.5,fixed=>true,slot=>{surface,{X,10}}}.
cell(C,W,I)->{ok,#{cell:=Cell}}=yonder_pg:execute(C,{ecology_action_cell,W,1,0,0,I,erlang:system_time(second) div 60}),Cell.
work(Id,A,T,Expected)->
 {ok,Messages}=yonder_world:context_act(Id,A,T),
 [Player]=[P||{player_condition,P}<-Messages],Seq=maps:get(action_seq,Player),Owner=yonder_router:player(Id),Session=self(),
 Seed=hd([rand:export_seed_s(R)||N<-lists:seq(1,10000),R<-[rand:seed_s(exsss,{N,2,3})],element(1,rand:uniform_s(R))<0.001]),
 sys:replace_state(Owner,fun(State)->
     Values=[case V of #{Id:=#{busy:=Busy}=P} when is_map(Busy)->
         V#{Id=>P#{busy=>Busy#{field_retry=>#{seed=>Seed,session=>Session},field_deadline=>erlang:monotonic_time(millisecond)+3000}}};_->V end||V<-tuple_to_list(State)],
     list_to_tuple(Values) end),
 Owner!{action_complete,Id,Seq},
 receive {push,{action_done,A,Expected}}->ok;
         {push,{action_done,A,Other}}->error({action_failed,A,Other})
 after 5000->error({action_timeout,A}) end.
wait(_,0)->error(residency_timeout);
wait(F,N)->case F() of true->ok;false->timer:sleep(10),wait(F,N-1) end.

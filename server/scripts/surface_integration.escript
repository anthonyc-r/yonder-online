#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory])->
 Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
 [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
 {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
 {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
 ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
 File=filename:join(Directory,"surface.ymap"),
 Corners=maps:from_list([{{X,Y},{10,dirt,-100}}||X<-lists:seq(0,32),Y<-lists:seq(0,32)]),
 ok=yonder_map:save(File,#{width=>32,height=>32,spawn=>{10.5,10.5,0.0},corners=>Corners}),
 application:set_env(yonder,map_file,File),ok=fixture_pg:prepare(File),
 Table=at(item(table)),Tid=maps:get(id,Table),ok=fixture_pg:save_ground_item(Table),
 {ok,Cup}=yonder_water:fill(item(wooden_cup),fun fixture_pg:next_item_id/0,erlang:system_time(millisecond)),
 Cid=maps:get(id,Cup),[Water]=yonder_item:contents(Cup),Wid=maps:get(id,Water),
 Lamp=(item(clay_lamp))#{fuel_ms=>2000,lit=>false},Lid=maps:get(id,Lamp),
 Spare=item(wooden_cup),Sid=maps:get(id,Spare),Drill=item(fire_drill),Did=maps:get(id,Drill),
 User = <<"surfacelive">>,
 ok=fixture_pg:seed_player((yonder_player:new(User,{10.5,10.5}))#{inventory=>[Cup,Lamp,Spare,Drill],selected=>0}),
 {ok,Sup}=yonder_sup:start_link(),put(surface_fixture_sup,Sup),
 try
  {ok,Id,_,_,_,_,_,_}=yonder_world:join(self(),User),
  work(Id,1940,{4,0,0,0,Tid}),
  T1=load(Tid),CT=target(T1,Cid),assert_parent(Cid,Tid),assert_parent(Wid,Cid),
  250000=yonder_fluids:volume(child(T1,Cid)),
  {error,_}=yonder_world:context_act(Id,5,{4,0,0,0,Tid}),
  select(Id,User,Lid),work(Id,1940,{4,0,0,0,Tid}),
  LT=target(load(Tid),Lid),select(Id,User,Did),work(Id,403,LT),
  ok=yonder_world:leave(Id),wait(fun()->yonder_router:public(Id)=:=none end,5000),
  stop(Sup),{ok,ReloadedSup}=yonder_sup:start_link(),put(surface_fixture_sup,ReloadedSup),
  {ok,Id,_,_,_,_,_,_}=yonder_world:join(self(),User),
  %% The ordinary durable thermal job belongs to the parent support. A lamp
  %% burns down without touching the table or adding a child world root.
  wait(fun()->L=child(load(Tid),Lid),not maps:get(lit,L,false) andalso maps:get(fuel_ms,L,0)=:=0 end,10000),
  assert_parent(Lid,Tid),
  work(Id,1941,CT),assert_parent(Cid,player_id(User)),assert_parent(Wid,Cid),
  {ok,Carried}=fixture_pg:load_player(User),{ok,Recovered}=yonder_player:item_by_id(Carried,Cid),
  250000=yonder_fluids:volume(Recovered),
  select(Id,User,Sid),work(Id,1940,{4,0,0,0,Tid}),
  {12,Slot,0,0,Tid,Sid}=target(load(Tid),Sid),{12,Slot,0,0,Tid,Cid}=CT,
  {error,_}=yonder_world:context_act(Id,1941,CT),assert_parent(Sid,Tid),
  %% Rejoin goes through the production owner/loader while preserving child IDs.
  ok=yonder_world:leave(Id),wait(fun()->yonder_router:public(Id)=:=none end,5000),
  {ok,Again,_,_,_,_,_,_}=yonder_world:join(self(),User),
  T2=load(Tid),2=length(yonder_surface:items(T2)),
  {ok,Menu}=yonder_world:context_query(Again,17,target(T2,Sid)),
  true=lists:any(fun({context_menu,17,As})->lists:any(fun({1941,_,_})->true;({1941,_})->true;(_)->false end,As);(_)->false end,Menu),
  work(Again,1941,target(T2,Sid)),work(Again,1941,target(load(Tid),Lid)),
  {ok,_}=yonder_world:context_act(Again,5,{4,0,0,0,Tid}),
  assert_parent(Tid,player_id(User)),
  io:format("PASS surface live timers, filled-cup ownership, lamp expiry, stale targets, server restart and clearing furniture~n")
 after stop(get(surface_fixture_sup)),fixture_pg:close() end.
item(T)->yonder_item:new(fixture_pg:next_item_id(),T,80.0).
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
load(Id)->load(Id,5).
load(Id,Retries)->case fixture_pg:load_world() of
 {_,_,Items}->maps:get(Id,Items);
 {rollback,{badmatch,{error,revision_conflict}}} when Retries>0->timer:sleep(20),load(Id,Retries-1)
 end.
child(I,Id)->[C]=[C||C<-yonder_surface:items(I),maps:get(id,C)=:=Id],C.
target(I,Id)->[{Slot,_}]=[{S,C}||{S,C}<-maps:to_list(maps:get(surface_items,I)),maps:get(id,C)=:=Id],{12,Slot,0,0,maps:get(id,I),Id}.
player_id(User)->{ok,P}=fixture_pg:load_player(User),maps:get(entity_id,P).
assert_parent(Id,Parent)->{C,W}=get(fixture_pg),{ok,#{container_id:=Parent}}=yonder_pg:execute(C,{get_entity,W,Id}),ok.
select(Id,User,Item)->{ok,P}=fixture_pg:load_player(User),{ok,N}=yonder_player:item_index(P,Item),{ok,_}=yonder_world:select_item(Id,N),ok.
work(Id,A,T)->
 flush(),{ok,Messages}=yonder_world:context_act(Id,A,T),
 case lists:any(fun({action_done,A0,0})->A0=:=A;(_)->false end,Messages) of
  true->ok;
  false->receive {push,{action_done,A,0}}->ok;{push,{action_done,A,Status}}->error({action_failed,A,Status}) after 20000->error({action_timeout,A}) end
 end.
flush()->receive {push,_}->flush() after 0->ok end.
wait(F,Ms)->wait_until(F,erlang:monotonic_time(millisecond)+Ms).
wait_until(F,Until)->case F() of true->ok;false->case erlang:monotonic_time(millisecond)<Until of true->timer:sleep(50),wait_until(F,Until);false->error(wait_timeout) end end.
stop(Sup)->unlink(Sup),Ref=monitor(process,Sup),exit(Sup,shutdown),receive {'DOWN',Ref,process,Sup,_}->ok after 5000->error(shutdown_timeout) end.

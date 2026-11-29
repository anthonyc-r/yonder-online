#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory])->
 Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
 [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
 {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
 {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
 ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
 File=filename:join(Directory,"surface-meals.ymap"),
 Corners=maps:from_list([{{X,Y},{case X of N when N>=15->-1;14->1;13->5;_->40 end,grass,-100}}||X<-lists:seq(0,32),Y<-lists:seq(0,32)]),
 ok=yonder_map:save(File,#{width=>32,height=>32,spawn=>{10.5,10.5,0.0},corners=>Corners}),ok=fixture_pg:prepare(File),
 Now=erlang:system_time(millisecond),Bread=item(bread),Berry=item(blackberry),
 {ok,Cup}=yonder_water:fill(item(wooden_cup),fun fixture_pg:next_item_id/0,Now),[Water]=yonder_item:contents(Cup),
 L1=lamp(Now),L2=lamp(Now),Ground=at(lamp(Now)),Gid=maps:get(id,Ground),
 Chair=at(item(chair)),ChairId=maps:get(id,Chair),Drill=item(fire_drill),
 Table=(at(item(table)))#{surface_items=>#{1=>Bread,2=>Cup,3=>Berry,4=>L1,5=>L2}},Tid=maps:get(id,Table),
 FoodId=maps:get(id,Bread),BerryId=maps:get(id,Berry),CupId=maps:get(id,Cup),WaterId=maps:get(id,Water),
 [ok=fixture_pg:save_ground_item(I)||I<-[Table,Chair,Ground]],
 ok=fixture_pg:seed_player((yonder_player:new(<<"a">>,{10.5,10.5}))#{inventory=>[Drill],selected=>0}),
 ok=fixture_pg:seed_player(yonder_player:new(<<"b">>,{10.5,10.5})),
 Carried=item(bread),CarriedId=maps:get(id,Carried),
 ok=fixture_pg:seed_player((yonder_player:new(<<"shore">>,{14.1,10.5}))#{inventory=>[Carried],selected=>0}),
 {ok,Sup}=yonder_sup:start_link(),put(meal_sup,Sup),Parent=self(),SB=spawn(fun()->sink(Parent) end),
 try
  {ok,A,_,_,_,_,_,_}=yonder_world:join(self(),<<"a">>),{ok,B,_,_,_,_,_,_}=yonder_world:join(SB,<<"b">>),
  Skills=maps:get(skills,player(A)),ok=yonder_world:set_condition(<<"a">>,hunger,80.0),
  work(A,1930,{4,0,0,0,ChairId}),sitting=yonder_rest:mode(player(A)),
  flush(),{ok,_}=act(A,1945,target(Tid,1,FoodId)),
  await(fun()->mass(Tid,FoodId)<0.2 end),sitting=yonder_rest:mode(player(A)),
  {ok,_}=act(A,0,{4,0,0,0,Tid}),1=done(1945),
  Partial=mass(Tid,FoodId),true=Partial>0 andalso Partial<0.2,
  Skills=maps:get(skills,player(A)),true=maps:get(hunger,maps:get(condition,player(A)))<80.0,
  %% Drinking debits the nested water identity, then movement cancels it.
  ok=yonder_world:set_condition(<<"a">>,thirst,80.0),work(A,1930,{4,0,0,0,ChairId}),
  flush(),{ok,_}=act(A,1946,target(Tid,2,CupId)),await(fun()->water(Tid,CupId)<0.25 end),
  sitting=yonder_rest:mode(player(A)),yonder_world:move(A,0.0,1,0),1=done(1946),yonder_world:move(A,0.0,0,0),
  standing=yonder_rest:mode(player(A)),V=water(Tid,CupId),true=V>0 andalso V<0.25,
  assert_parent(WaterId,CupId),assert_parent(CupId,Tid),
  %% The final sip keeps an empty cup and never creates a loose water item.
  work(A,1946,target(Tid,2,CupId)),0.0=water(Tid,CupId),assert_parent(CupId,Tid),assert_deleted(WaterId),
  {error,_}=act(A,1946,target(Tid,2,CupId)),
  %% Remove a serving between admission and a normal condition tick. The
  %% action must stop and schedule ordinary recovery, without a stale source.
  flush(),Wire=crypto:strong_rand_bytes(16),Command={command,A,Wire,0,{context_act,A,1945,target(Tid,1,FoodId)}},
  {ok,Started}=gen_server:call(yonder_router:player(A),Command),{command_result,Wire,0,_}=lists:keyfind(command_result,1,Started),
  {ok,_}=act(B,1941,target(Tid,1,FoodId)),
  complete(B,fun()->ok end),1=done(1945),none=maps:get(busy,player(A)),
  true=is_reference(maps:get(condition_timer,player(A))),assert_parent(FoodId,maps:get(entity_id,player(B))),
  {ok,[{command_result,Wire,2,_}]}=gen_server:call(yonder_router:player(A),Command),
  %% Failed final storage must grant neither nutrition nor a food debit.
  flush(),{ok,_}=act(A,1945,target(Tid,3,BerryId)),
  {ok,Before}=fixture_pg:load_player(<<"a">>),H=maps:get(hunger,maps:get(condition,player(A))),
  complete(A,fun()->fixture_pg:fault_player(<<"a">>) end),1=done(1945),
  true=maps:get(hunger,maps:get(condition,player(A)))>=H-0.01,
  0.05=mass(Tid,BerryId),ok=fixture_pg:save_player(Before#{username=><<"a">>}),
  work(A,1945,target(Tid,3,BerryId)),assert_deleted(BerryId),
  false=lists:any(fun(C)->maps:get(id,C)=:=BerryId end,yonder_surface:items(load(Tid))),
  %% Existing light jobs retain the parent deadline while another lamp burns.
  work(A,1944,{4,0,0,0,Gid}),0=heat_jobs(Gid),G=load(Gid),false=maps:get(lit,G),
  GFuel=maps:get(fuel_ms,G),true=GFuel>0 andalso GFuel<120000,
  work(A,1944,target(Tid,4,maps:get(id,L1))),1=heat_jobs(Tid),
  work(A,1944,target(Tid,5,maps:get(id,L2))),0=heat_jobs(Tid),
  SavedFuel=maps:get(fuel_ms,child(load(Tid),maps:get(id,L1))),
  ok=yonder_world:leave(A),ok=yonder_world:leave(B),await(fun()->yonder_router:public(A)=:=none andalso yonder_router:public(B)=:=none end),
  stop(Sup),{ok,Reloaded}=yonder_sup:start_link(),put(meal_sup,Reloaded),
  {ok,A,_,_,_,_,_,_}=yonder_world:join(self(),<<"a">>),
  false=maps:get(lit,load(Gid)),GFuel=maps:get(fuel_ms,load(Gid)),
  SavedFuel=maps:get(fuel_ms,child(load(Tid),maps:get(id,L1))),0=heat_jobs(Tid),
  work(A,403,target(Tid,4,maps:get(id,L1))),
  Lit=child(load(Tid),maps:get(id,L1)),true=maps:get(lit,Lit),true=maps:get(fuel_ms,Lit)=<SavedFuel,1=heat_jobs(Tid),
  %% Existing carried food and unlimited terrain water retain progressive
  %% consumption and cancellation through the shared plan composition.
  {ok,Diner,_,_,_,_,_,_}=yonder_world:join(self(),<<"shore">>),
  ok=yonder_world:set_condition(<<"shore">>,hunger,80.0),
  flush(),{ok,_}=act(Diner,10,{6,0,0,0,CarriedId}),
  await(fun()->{ok,F}=yonder_player:item_by_id(player(Diner),CarriedId),yonder_item:weight(F)<0.2 end),
  {ok,_}=act(Diner,0,{6,0,0,0,CarriedId}),1=done(10),
  {ok,LeftFood}=yonder_player:item_by_id(player(Diner),CarriedId),true=yonder_item:weight(LeftFood)>0,
  ok=yonder_world:set_condition(<<"shore">>,thirst,80.0),
  flush(),{ok,_}=act(Diner,11,{1,15,10,0,0}),
  await(fun()->maps:get(thirst,maps:get(condition,player(Diner)))<79.9 end),
  yonder_world:move(Diner,0.0,1,0),1=done(11),yonder_world:move(Diner,0.0,0,0),
  Thirst=maps:get(thirst,maps:get(condition,player(Diner))),true=Thirst>0 andalso Thirst<80.0,
  io:format("PASS table meals progressive bites, seated use, movement/Escape cancellation, finite water identity, stale source, storage failure, last bite, extinguish deadlines, restart/relight, carried food and terrain water cancellation~n")
 after exit(SB,kill),stop(get(meal_sup)),fixture_pg:close() end.
item(T)->yonder_item:new(fixture_pg:next_item_id(),T,80.0).
lamp(Now)->(item(clay_lamp))#{fuel_ms=>120000,lit=>true,heat_tick=>Now,temperature=>20.0}.
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
target(Parent,Slot,Child)->{12,Slot,0,0,Parent,Child}.
act(P,A,T)->yonder_world:context_act(P,A,T).
child(I,Id)->[C]=[C||C<-yonder_surface:items(I),maps:get(id,C)=:=Id],C.
mass(Parent,Id)->yonder_item:weight(child(load(Parent),Id)).
water(Parent,Id)->yonder_water:volume(child(load(Parent),Id)).
load(Id)->load(Id,5).
load(Id,N)->case fixture_pg:load_world() of {_,_,Items}->maps:get(Id,Items);
 {rollback,{badmatch,{error,revision_conflict}}} when N>0->timer:sleep(20),load(Id,N-1) end.
assert_parent(Id,Parent)->{C,W}=get(fixture_pg),{ok,#{container_id:=Parent}}=yonder_pg:execute(C,{get_entity,W,Id}),ok.
assert_deleted(Id)->{C,W}=get(fixture_pg),{ok,#{deleted:=true}}=yonder_pg:execute(C,{get_entity,W,Id}),ok.
heat_jobs(Id)->{C,W}=get(fixture_pg),{ok,_,[{N}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_lifecycle_jobs WHERE world_id=$1 AND entity_id=$2 AND kind=20",[W,Id]),N.
player(Id)->S=sys:get_state(yonder_router:player(Id),1000),
 [P]=[P||M<-tuple_to_list(S),is_map(M),{ok,P}<-[maps:find(Id,M)],is_map(P),maps:is_key(inventory,P)],P.
complete(Id,F)->Seq=maps:get(action_seq,player(Id)),sys:replace_state(yonder_router:player(Id),fun(S)->F(),{noreply,N}=yonder_world:handle_info({action_complete,Id,Seq},S),N end),ok.
work(Id,A,T)->flush(),{ok,_}=act(Id,A,T),0=done(A),ok.
done(A)->receive {push,{action_done,A,Status}}->Status after 20000->error({completion_timeout,A}) end.
flush()->receive {push,_}->flush() after 0->ok end.
sink(P)->receive M->P!{b,M},sink(P) end.
await(F)->await(F,700).
await(_,0)->error(await_timeout);
await(F,N)->case F() of true->ok;_->timer:sleep(10),await(F,N-1) end.
stop(Sup)->unlink(Sup),Ref=monitor(process,Sup),exit(Sup,shutdown),receive {'DOWN',Ref,process,Sup,_}->ok after 5000->error(shutdown_timeout) end.

#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory])->
 Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
 [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
 {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
 {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
 ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
 File=filename:join(Directory,"surface-rotation.ymap"),
 Corners=maps:from_list([{{X,Y},{40,grass,20}}||X<-lists:seq(0,32),Y<-lists:seq(0,32)]),
 ok=yonder_map:save(File,#{width=>32,height=>32,spawn=>{10.5,10.5,0.0},corners=>Corners}),ok=fixture_pg:prepare(File),
 Now=erlang:system_time(millisecond),Chair=at(item(chair)),ChairId=id(Chair),
 Spoon=(item(wooden_spoon))#{surface_turn=>1},SpoonId=id(Spoon),Cup=filled(ceramic_mug,water,0.2),CupId=id(Cup),[Water]=yonder_item:contents(Cup),
 Lamp=(item(clay_lamp))#{fuel_ms=>120000,lit=>true,heat_tick=>Now,temperature=>20.0},LampId=id(Lamp),
 Cellar=filled(clay_salt_cellar,salt,0.2),CellarId=id(Cellar),[Salt]=yonder_item:contents(Cellar),
 Table=(at(item(trestle_table)))#{surface_items=>#{1=>Spoon,2=>Cup,3=>Lamp,4=>Cellar}},Tid=id(Table),
 Basket=filled(reed_table_basket,cooked_meat,0.2),BasketId=id(Basket),[Meat]=yonder_item:contents(Basket),Blocker=item(ceramic_mug),BlockerId=id(Blocker),
 Tight=(at(item(trestle_table)))#{surface_items=>#{0=>Basket,5=>Blocker}},TightId=id(Tight),
 EdgeBoat=item(model_rowboat),EdgeBoatId=id(EdgeBoat),Edge=(at(item(table)))#{surface_items=>#{1=>EdgeBoat}},EdgeId=id(Edge),
 Boat=item(model_rowboat),BoatId=id(Boat),PourCup=item(ceramic_mug),PourCupId=id(PourCup),
 Shared=(at(item(trestle_table)))#{surface_items=>#{0=>Boat,1=>PourCup}},SharedId=id(Shared),
 Pitcher=filled(clay_pitcher,water,1.0),PitcherId=id(Pitcher),
 [ok=fixture_pg:save_ground_item(I)||I<-[Chair,Table,Tight,Edge,Shared]],
 ok=fixture_pg:seed_player(yonder_player:new(<<"a">>,{10.5,10.5})),
 ok=fixture_pg:seed_player((yonder_player:new(<<"b">>,{10.5,10.5}))#{inventory=>[Pitcher],selected=>0}),
 {ok,Sup}=yonder_sup:start_link(),put(surface_rotation_sup,Sup),Parent=self(),SB=spawn(fun()->sink(Parent) end),
 try
  {ok,A,_,_,_,_,_,_}=yonder_world:join(self(),<<"a">>),{ok,B,_,_,_,_,_,_}=yonder_world:join(SB,<<"b">>),
  SpoonTarget=surface(Tid,1,SpoonId),menu(A,SpoonTarget),Skills=maps:remove(mind,maps:get(skills,player(A))),
  sit(A,ChairId),ok=yonder_world:set_condition(<<"a">>,stamina,5.0),
  %% A legacy quarter-turn save migrates to the shared yaw on its first turn.
  %% Exercise the real one-second timer at low stamina while seated. Rotation
  %% keeps the anchor and item identity, and changes only the child's yaw.
  BeforePart=render(Tid,SpoonId),flush(),Wire=crypto:strong_rand_bytes(16),
  Command={command,A,Wire,0,{context_act,A,1943,SpoonTarget}},
  Start=erlang:monotonic_time(millisecond),{ok,Started}=gen_server:call(yonder_router:player(A),Command),
  {action_started,1943,1000,_}=lists:keyfind(action_started,1,Started),
  {command_result,Wire,0,_}=lists:keyfind(command_result,1,Started),0=done(1943),
  true=erlang:monotonic_time(millisecond)-Start>=900,
  assert_yaw(Tid,SpoonId,3),sitting=yonder_rest:mode(player(A)),Skills=maps:remove(mind,maps:get(skills,player(A))),
  assert_turn_render(BeforePart,render(Tid,SpoonId),math:pi()/4),
  assert_parent(SpoonId,Tid),assert_parent(CupId,Tid),assert_parent(id(Water),CupId),
  200000=yonder_fluids:volume(displayed(Tid,CupId)),
  %% Both an old timer and the durable command receipt are harmless to replay.
  Seq=maps:get(action_seq,player(A)),yonder_router:player(A)!{action_complete,A,Seq},
  {ok,[{command_result,Wire,1,_}]}=gen_server:call(yonder_router:player(A),Command),assert_yaw(Tid,SpoonId,3),
  %% Escape cancels before completion; delivering its old timer cannot mutate.
  begin_turn(A,1943,SpoonTarget),CancelledSeq=maps:get(action_seq,player(A)),
  {ok,Stopped}=act(A,0,SpoonTarget),true=lists:member({action_done,1943,1},Stopped),
  yonder_router:player(A)!{action_complete,A,CancelledSeq},timer:sleep(50),assert_yaw(Tid,SpoonId,3),sit(A,ChairId),
  %% Existing geometry initially fits. A 45-degree turn either reaches another
  %% prop's 18mm clearance or crosses the tabletop edge and must be refused.
  {error,<<"There is not enough clear space to turn that item">>}=act(A,1943,surface(TightId,0,BasketId)),
  {error,<<"There is not enough clear space to turn that item">>}=act(A,1942,surface(EdgeId,1,EdgeBoatId)),
  assert_yaw(TightId,BasketId,0),assert_yaw(EdgeId,EdgeBoatId,0),sitting=yonder_rest:mode(player(A)),
  {ok,_}=act(B,1941,surface(TightId,5,BlockerId)),complete(B,fun()->ok end),0=observer_done(1941),
  begin_turn(A,1942,surface(TightId,0,BasketId)),0=done(1942),assert_yaw(TightId,BasketId,7),
  assert_parent(BasketId,TightId),assert_parent(id(Meat),BasketId),near(0.2,yonder_item:weight(hd(yonder_item:contents(displayed(TightId,BasketId))))),
  %% Two plans can be admitted from the same orientation. Hold both saves so
  %% neither completion sees the other's result; exactly one may commit.
  begin_turn(A,1943,SpoonTarget),{ok,_}=act(B,1943,SpoonTarget),await(fun()->pending(A)=:=0 end),
  ok=sys:suspend(yonder_db_pool),
  try
   complete(A,fun()->ok end),complete(B,fun()->ok end),
   await(fun()->pending(A)>0 end),assert_yaw(Tid,SpoonId,3)
  after ok=sys:resume(yonder_db_pool) end,
  [0,1]=lists:sort([done(1943),observer_done(1943)]),assert_yaw(Tid,SpoonId,4),sitting=yonder_rest:mode(player(A)),
  %% A committed update to another nonoverlapping prop does not stale the
  %% turn. The completion must preserve the latest water row and its identity.
  begin_turn(A,1943,surface(SharedId,0,BoatId)),{ok,_}=act(B,1947,surface(SharedId,1,PourCupId)),
  complete(B,fun()->ok end),0=observer_done(1947),350000=yonder_fluids:volume(displayed(SharedId,PourCupId)),
  [PouredWater]=yonder_item:contents(displayed(SharedId,PourCupId)),PouredWaterId=id(PouredWater),
  complete(A,fun()->ok end),0=done(1943),assert_yaw(SharedId,BoatId,1),
  350000=yonder_fluids:volume(displayed(SharedId,PourCupId)),650000=yonder_fluids:volume(carried(B,PitcherId)),
  assert_parent(PouredWaterId,PourCupId),assert_parent(PourCupId,SharedId),
  %% Parent orientation and the exact child identity remain pinned. A parent
  %% turn or another player's Take invalidates an already running child turn.
  begin_turn(A,1943,SpoonTarget),{ok,_}=act(B,1943,ground(Tid)),complete(B,fun()->ok end),0=observer_done(1943),
  complete(A,fun()->ok end),1=done(1943),assert_yaw(Tid,SpoonId,4),near(math:pi()/4,maps:get(yaw,load(Tid))),
  begin_turn(A,1943,surface(Tid,4,CellarId)),{ok,_}=act(B,1941,surface(Tid,4,CellarId)),
  complete(B,fun()->ok end),0=observer_done(1941),complete(A,fun()->ok end),1=done(1943),
  assert_parent(CellarId,maps:get(entity_id,player(B))),assert_parent(id(Salt),CellarId),
  near(0.2,yonder_item:weight(hd(yonder_item:contents(carried(B,CellarId))))),
  %% A failed transaction does not persist a turn. A later success still uses
  %% current lamp fuel and leaves water, cargo and all row ownership intact.
  begin_turn(A,1943,surface(Tid,2,CupId)),{ok,Before}=fixture_pg:load_player(<<"a">>),
  complete(A,fun()->fixture_pg:fault_player(<<"a">>) end),1=done(1943),assert_yaw(Tid,CupId,0),
  ok=fixture_pg:save_player(Before#{username=><<"a">>}),
  begin_turn(A,1942,surface(Tid,3,LampId)),0=done(1942),assert_yaw(Tid,LampId,7),
  SavedLamp=displayed(Tid,LampId),Fuel=maps:get(fuel_ms,SavedLamp),true=Fuel>0 andalso Fuel<120000,
  true=maps:get(lit,SavedLamp),assert_parent(LampId,Tid),200000=yonder_fluids:volume(displayed(Tid,CupId)),
  {_,3,LampId,LightMs}=render(Tid,LampId),true=LightMs>0,sitting=yonder_rest:mode(player(A)),Skills=maps:remove(mind,maps:get(skills,player(A))),
  %% Restart reloads local orientations and each nested ownership chain. A
  %% durable replay after reconnect must not apply another 45-degree turn.
  ok=yonder_world:leave(A),ok=yonder_world:leave(B),
  await(fun()->yonder_router:public(A)=:=none andalso yonder_router:public(B)=:=none end),
  stop(Sup),{ok,Reloaded}=yonder_sup:start_link(),put(surface_rotation_sup,Reloaded),
  {ok,A,_,_,_,_,_,_}=yonder_world:join(self(),<<"a">>),{ok,B,_,_,_,_,_,_}=yonder_world:join(SB,<<"b">>),
  assert_yaw(Tid,SpoonId,4),assert_yaw(Tid,LampId,7),assert_yaw(TightId,BasketId,7),assert_yaw(SharedId,BoatId,1),assert_yaw(EdgeId,EdgeBoatId,0),
  200000=yonder_fluids:volume(displayed(Tid,CupId)),350000=yonder_fluids:volume(displayed(SharedId,PourCupId)),
  assert_parent(id(Water),CupId),assert_parent(PouredWaterId,PourCupId),assert_parent(id(Meat),BasketId),assert_parent(id(Salt),CellarId),
  true=maps:get(fuel_ms,displayed(Tid,LampId))=<Fuel,650000=yonder_fluids:volume(carried(B,PitcherId)),
  {ok,[{command_result,Wire,1,_}]}=gen_server:call(yonder_router:player(A),Command),assert_yaw(Tid,SpoonId,4),
  io:format("PASS tabletop rotation live timers, legacy orientation migration, sitting, fixed anchors, edge/clearance refusal, cancellation, duplicate timers, durable replay, concurrent turns, current sibling contents, stale parent/child, failed save, water/cargo/fuel identity and restart~n")
 after exit(SB,kill),stop(get(surface_rotation_sup)),fixture_pg:close() end.
item(T)->yonder_item:new(fixture_pg:next_item_id(),T,80.0).
id(I)->maps:get(id,I).
filled(T,Content,Kg)->(item(T))#{contents=>[(item(Content))#{weight=>Kg}]}.
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
ground(Id)->{4,0,0,0,Id}.
surface(Parent,Slot,Child)->{12,Slot,0,0,Parent,Child}.
act(P,A,T)->yonder_world:context_act(P,A,T).
menu(P,T)->{ok,[{context_menu,8,Actions}]}=yonder_world:context_query(P,8,T),
 true=lists:keymember(1942,1,Actions),true=lists:keymember(1943,1,Actions).
sit(P,Chair)->case yonder_rest:mode(player(P)) of sitting->ok;_->flush(),{ok,_}=act(P,1930,ground(Chair)),0=done(1930),ok end.
begin_turn(P,A,T)->flush(),{ok,Messages}=act(P,A,T),{action_started,A,1000,_}=lists:keyfind(action_started,1,Messages),ok.
carried(P,Id)->{ok,I}=yonder_player:item_by_id(player(P),Id),I.
displayed(Tid,Id)->[I]=[I||I<-yonder_surface:items(load(Tid)),maps:get(id,I)=:=Id],I.
assert_yaw(Tid,Id,Steps)->I=displayed(Tid,Id),
 false=maps:is_key(surface_turn,I),near(Steps*math:pi()/4,maps:get(yaw,I,0.0)).
render(Tid,Id)->[R]=[R||{_,_,Child,_}=R<-yonder_surface:render_entries(load(Tid),erlang:system_time(millisecond)),Child=:=Id],R.
assert_turn_render({{T,X,Y,Z,SX,SY,SZ,Before,R,G,B},Slot,Id,L},{{T,X,Y,Z,SX,SY,SZ,After,R,G,B},Slot,Id,L},Delta)->near(Delta,After-Before).
load(Id)->load(Id,5).
load(Id,N)->case fixture_pg:load_world() of {_,_,Items}->maps:get(Id,Items);
 {rollback,{badmatch,{error,revision_conflict}}} when N>0->timer:sleep(20),load(Id,N-1) end.
assert_parent(Id,Parent)->{C,W}=get(fixture_pg),{ok,#{container_id:=Parent}}=yonder_pg:execute(C,{get_entity,W,Id}),ok.
near(A,B) when abs(A-B)<1.0e-6->ok;near(A,B)->error({different,A,B}).
pending(P)->maps:get(pending,gen_server:call(yonder_router:player(P),commit_status)).
player(Id)->S=sys:get_state(yonder_router:player(Id),1000),
 [P]=[P||M<-tuple_to_list(S),is_map(M),{ok,P}<-[maps:find(Id,M)],is_map(P),maps:is_key(inventory,P)],P.
complete(Id,F)->Seq=maps:get(action_seq,player(Id)),sys:replace_state(yonder_router:player(Id),fun(S)->F(),{noreply,N}=yonder_world:handle_info({action_complete,Id,Seq},S),N end),ok.
done(A)->receive {push,{action_done,A,Status}}->Status after 10000->error({completion_timeout,A}) end.
observer_done(A)->receive {b,{push,{action_done,A,Status}}}->Status after 10000->error({observer_completion_timeout,A}) end.
flush()->receive {push,_}->flush();{b,{push,_}}->flush() after 0->ok end.
sink(P)->receive M->P!{b,M},sink(P) end.
await(F)->await(F,700).
await(_,0)->error(await_timeout);
await(F,N)->case F() of true->ok;_->timer:sleep(10),await(F,N-1) end.
stop(Sup)->unlink(Sup),Ref=monitor(process,Sup),exit(Sup,shutdown),receive {'DOWN',Ref,process,Sup,_}->ok after 5000->error(shutdown_timeout) end.

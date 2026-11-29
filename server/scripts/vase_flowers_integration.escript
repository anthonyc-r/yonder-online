#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory])->
 Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
 [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
 {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
 {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
 ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
 File=filename:join(Directory,"vase-flowers.ymap"),
 Corners=maps:from_list([{{X,Y},case X>=17 of true->{-100,dirt,-110};false->{40,grass,20} end}||X<-lists:seq(0,32),Y<-lists:seq(0,32)]),
 ok=yonder_map:save(File,#{width=>32,height=>32,spawn=>{10.5,10.5,0.0},corners=>Corners}),ok=fixture_pg:prepare(File),
 Now=erlang:system_time(millisecond),Blue={0.25,0.65,0.90},Orange={0.91,0.38,0.15},
 Flower=(bouquet(Blue))#{quality=>63.0,damage=>12,decay_state=>{12,12.375},last_decay_ms=>Now},FlowerId=id(Flower),
 RaceFlower=bouquet(Blue),RaceFlowerId=id(RaceFlower),OtherFlower=bouquet(Orange),OtherFlowerId=id(OtherFlower),
 FaultFlower=bouquet(Orange),FaultFlowerId=id(FaultFlower),BudgetFlower=bouquet(Blue),BudgetFlowerId=id(BudgetFlower),
 Tool=item(mallet),ToolId=id(Tool),Vase=(item(ceramic_vase))#{surface_turn=>1},VaseId=id(Vase),
 Cup=(item(wooden_cup))#{contents=>[(item(water))#{weight=>0.2}]},CupId=id(Cup),[Water]=yonder_item:contents(Cup),
 Lamp=(item(clay_lamp))#{fuel_ms=>120000,lit=>true,heat_tick=>Now,temperature=>20.0},LampId=id(Lamp),
 Table=(at(item(trestle_table)))#{surface_items=>#{0=>Vase,1=>Cup,2=>Lamp},yaw=>0.4},Tid=id(Table),
 Chair=at(item(chair)),ChairId=id(Chair),Race=at(item(ceramic_vase)),RaceId=id(Race),
 Fault=at(item(ceramic_vase)),FaultId=id(Fault),Moving=at(item(ceramic_vase)),MovingId=id(Moving),
 BudgetVase=item(ceramic_vase),BudgetVaseId=id(BudgetVase),
 Budget=(at(item(storage_crate)))#{contents=>[item(rock)||_<-lists:seq(1,47)],surface_items=>#{0=>BudgetVase}},BudgetId=id(Budget),
 FitVase=item(ceramic_vase),FitVaseId=id(FitVase),
 Fits=(at(item(storage_crate)))#{contents=>[item(rock)||_<-lists:seq(1,46)],surface_items=>#{0=>FitVase}},FitsId=id(Fits),
 Expired=(bouquet(Blue))#{last_decay_ms=>Now-1000*86400000},ExpiredId=id(Expired),
 AgeVase=(at(item(ceramic_vase)))#{vase_flowers=>Expired},AgeVaseId=id(AgeVase),
 DestroyFlower=bouquet(Orange),DestroyFlowerId=id(DestroyFlower),
 DestroyVase=(at(item(ceramic_vase)))#{damage=>99,last_decay_ms=>Now+600000,vase_flowers=>DestroyFlower},DestroyVaseId=id(DestroyVase),
 SpillFlower=bouquet(Blue),SpillFlowerId=id(SpillFlower),SpillVase=(item(ceramic_vase))#{vase_flowers=>SpillFlower},SpillVaseId=id(SpillVase),
 DestroyTable=(at(item(table)))#{damage=>99,last_decay_ms=>Now+600000,surface_items=>#{0=>SpillVase}},DestroyTableId=id(DestroyTable),
 CarriedFlower=bouquet(Orange),CarriedFlowerId=id(CarriedFlower),CarriedDue=Now+5000,
 CarriedDying=(item(ceramic_vase))#{quality=>1.0,damage=>99,decay_state=>{99,99.4999},last_decay_ms=>CarriedDue,vase_flowers=>CarriedFlower},CarriedDyingId=id(CarriedDying),
 Ship0=yonder_vessel:new(fixture_pg:next_item_id(),rowboat,{72.0,42.0},0.0,Now),ShipId=id(Ship0),
 Ship=Ship0#{vessel=>(maps:get(vessel,Ship0))#{remaining=>[]}},
 ShipFlower=bouquet(Blue),ShipFlowerId=id(ShipFlower),ShipMarker=item(wooden_spoon),ShipMarkerId=id(ShipMarker),
 ShipDying=(item(ceramic_vase))#{quality=>1.0,damage=>99,decay_state=>{99,99.4999},last_decay_ms=>CarriedDue,vase_flowers=>ShipFlower},ShipDyingId=id(ShipDying),
 Locked=(at(item(ceramic_vase)))#{fitted_lock=>(item(lock))#{lock_id=>54321}},
 Trap=(item(trap_thorn_lash))#{trap=>#{state=>armed,expires=>Now+120000}},Trapped=(at(item(ceramic_vase)))#{fitted_trap=>Trap},
 Far=(at(item(ceramic_vase)))#{tile_x=>15},Floor=(at(item(ceramic_vase)))#{mine_cell=>2},
 [ok=fixture_pg:save_ground_item(I)||I<-[Table,Chair,Race,Fault,Moving,Budget,Fits,AgeVase,DestroyVase,DestroyTable,Locked,Trapped,Far,Floor,Ship]],
 ok=fixture_pg:seed_player((yonder_player:new(<<"a">>,{10.5,10.5}))#{inventory=>[Flower,RaceFlower,FaultFlower,BudgetFlower,Tool,CarriedDying],selected=>0}),
 ok=fixture_pg:seed_player((yonder_player:new(<<"b">>,{10.5,10.5}))#{inventory=>[OtherFlower],selected=>0}),
 ok=fixture_pg:seed_player((yonder_player:new(<<"c">>,{17.1,10.5}))#{inventory=>[ShipDying,ShipMarker],selected=>1}),
 {ok,Sup}=yonder_sup:start_link(),put(vase_flowers_sup,Sup),Parent=self(),SB=spawn(fun()->sink(Parent) end),SC=spawn(fun()->sink_c(Parent) end),
 try
  {ok,A,_,_,_,_,_,_}=yonder_world:join(self(),<<"a">>),{ok,B,_,_,_,_,_,_}=yonder_world:join(SB,<<"b">>),
  {ok,C,_,_,_,_,_,_}=yonder_world:join(SC,<<"c">>),board(C,ShipId,30),
  ShipId=maps:get(ship_id,player(C)),ShipCargo=[id(I)||I<-yonder_item:contents(load(ShipId))],
  true=maps:get(launched,maps:get(vessel,load(ShipId))),
  Target=surface(Tid,0,VaseId),select(A,FlowerId),menu(A,1949,Target),sit(A,ChairId),
  Skills=maps:get(skills,player(A)),ok=yonder_world:set_condition(<<"a">>,stamina,5.0),
  flush(),Wire=crypto:strong_rand_bytes(16),Command={command,A,Wire,0,{context_act,A,1949,Target}},
  Start=erlang:monotonic_time(millisecond),{ok,Started}=gen_server:call(yonder_router:player(A),Command),
  {action_started,1949,1000,_}=lists:keyfind(action_started,1,Started),0=done(1949),
  true=erlang:monotonic_time(millisecond)-Start>=900,sitting=yonder_rest:mode(player(A)),Skills=maps:get(skills,player(A)),
  SavedVase=displayed(Tid,VaseId),SavedFlower=flowers(SavedVase),true=id(SavedFlower)=:=FlowerId,
  same_flower(Flower,SavedFlower),near(yonder_item:body_weight(Vase)+0.3,yonder_item:weight(SavedVase)),
  assert_parent(VaseId,Tid),assert_parent(FlowerId,VaseId),none=yonder_player:item_by_id(player(A),FlowerId),
  assert_parts(Tid,VaseId,Blue),assert_parent(CupId,Tid),assert_parent(id(Water),CupId),assert_parent(LampId,Tid),
  menu(A,1950,Target),Seq=maps:get(action_seq,player(A)),yonder_router:player(A)!{action_complete,A,Seq},
  {ok,[{command_result,Wire,1,_}]}=gen_server:call(yonder_router:player(A),Command),assert_parent(FlowerId,VaseId),
  %% Take the filled vase, drop it, and place it back on the same furniture.
  %% Every transfer retains the bouquet as a child with no new identity.
  work(A,1941,Target),assert_parent(VaseId,maps:get(entity_id,player(A))),assert_parent(FlowerId,VaseId),
  same_flower(Flower,flowers(carried(A,VaseId))),{ok,_}=act(A,2,inv(VaseId)),
  assert_parent(VaseId,null),assert_parent(FlowerId,VaseId),2=length(yonder_expansion:render(load(VaseId),now_ms())),
  {ok,_}=act(A,5,ground(VaseId)),select(A,VaseId),work(A,1940,ground(Tid)),
  Retarget=target(load(Tid),VaseId),assert_parts(Tid,VaseId,Blue),assert_parent(FlowerId,VaseId),
  %% Removing flowers transfers that exact existing row into inventory;
  %% placing them again retains their quality, colour, genes and decay state.
  sit(A,ChairId),work(A,1950,Retarget),sitting=yonder_rest:mode(player(A)),
  assert_parent(FlowerId,maps:get(entity_id,player(A))),false=maps:is_key(vase_flowers,displayed(Tid,VaseId)),
  same_flower(Flower,carried(A,FlowerId)),select(A,FlowerId),work(A,1949,Retarget),assert_parent(FlowerId,VaseId),
  %% Adding one attachment may not exceed the same48-descendant host budget.
  select(A,BudgetFlowerId),{error,_}=act(A,1949,surface(BudgetId,0,BudgetVaseId)),
  assert_parent(BudgetFlowerId,maps:get(entity_id,player(A))),false=maps:is_key(vase_flowers,displayed(BudgetId,BudgetVaseId)),
  work(A,1949,surface(FitsId,0,FitVaseId)),assert_parent(BudgetFlowerId,FitVaseId),48=descendants(load(FitsId)),
  %% Access restrictions and a moved target cannot consume activated flowers.
  select(A,FaultFlowerId),[begin {error,_}=act(A,1949,ground(id(I))) end||I<-[Locked,Trapped,Far,Floor]],
  begin_work(A,1949,ground(MovingId)),{ok,_}=act(B,5,ground(MovingId)),
  complete(A,fun()->ok end),1=done(1949),assert_parent(FaultFlowerId,maps:get(entity_id,player(A))),
  false=maps:is_key(vase_flowers,carried(B,MovingId)),
  %% Cancellation and a failed database write leave both source and vase
  %% untouched, even if the completion timer is subsequently delivered again.
  begin_work(A,1949,ground(FaultId)),Cancelled=maps:get(action_seq,player(A)),
  {ok,Stopped}=act(A,0,ground(FaultId)),true=lists:member({action_done,1949,1},Stopped),
  yonder_router:player(A)!{action_complete,A,Cancelled},timer:sleep(50),false=maps:is_key(vase_flowers,load(FaultId)),
  begin_work(A,1949,ground(FaultId)),{ok,Before}=fixture_pg:load_player(<<"a">>),
  complete(A,fun()->fixture_pg:fault_player(<<"a">>) end),1=done(1949),
  false=maps:is_key(vase_flowers,load(FaultId)),assert_parent(FaultFlowerId,maps:get(entity_id,player(A))),
  ok=fixture_pg:save_player(Before#{username=><<"a">>}),work(A,1949,ground(FaultId)),assert_parent(FaultFlowerId,FaultId),
  %% Two admitted placements cannot replace each other while one save is
  %% pending. The losing bouquet remains in its original actor's inventory.
  select(A,RaceFlowerId),select(B,OtherFlowerId),begin_work(A,1949,ground(RaceId)),{ok,_}=act(B,1949,ground(RaceId)),
  await(fun()->pending(A)=:=0 end),ok=sys:suspend(yonder_db_pool),
  try
   complete(A,fun()->ok end),await(fun()->pending(A)>0 end),complete(B,fun()->ok end),1=observer_done(1949),
   false=maps:is_key(vase_flowers,load(RaceId)),assert_parent(RaceFlowerId,maps:get(entity_id,player(A))),assert_parent(OtherFlowerId,maps:get(entity_id,player(B)))
  after ok=sys:resume(yonder_db_pool) end,
  0=done(1949),assert_parent(RaceFlowerId,RaceId),assert_parent(OtherFlowerId,maps:get(entity_id,player(B))),
  %% A delayed Remove pins its actual attached flower. Another actor may
  %% remove and replace it, but the old action must not remove the replacement.
  begin_work(A,1950,ground(RaceId)),{ok,_}=act(B,1950,ground(RaceId)),complete(B,fun()->ok end),0=observer_done(1950),
  assert_parent(RaceFlowerId,maps:get(entity_id,player(B))),select(B,OtherFlowerId),
  {ok,_}=act(B,1949,ground(RaceId)),complete(B,fun()->ok end),0=observer_done(1949),
  complete(A,fun()->ok end),1=done(1950),assert_parent(OtherFlowerId,RaceId),
  true=id(flowers(load(RaceId)))=:=OtherFlowerId,same_flower(OtherFlower,flowers(load(RaceId))),
  %% Lazy settlement removes naturally expired flowers without destroying
  %% their vase. Ordinary destruction spills a living attachment exactly once.
  {ok,_}=act(A,1,ground(AgeVaseId)),await(fun()->not maps:is_key(vase_flowers,load(AgeVaseId)) end),
  assert_deleted(ExpiredId),assert_parent(AgeVaseId,null),1=length(yonder_expansion:render(load(AgeVaseId),now_ms())),
  select(A,ToolId),work(A,400,ground(DestroyVaseId)),assert_deleted(DestroyVaseId),
  assert_parent(DestroyFlowerId,null),same_flower(DestroyFlower,load(DestroyFlowerId)),
  work(A,400,ground(DestroyTableId)),assert_deleted(DestroyTableId),
  assert_parent(SpillVaseId,null),assert_parent(SpillFlowerId,SpillVaseId),same_flower(SpillFlower,flowers(load(SpillVaseId))),
  %% An ordinary carried-vase decay must also release its still-live bouquet.
  %% The near-expired seeded vase crosses the real clock threshold during this
  %% fixture; eager inventory settlement uses normal production transactions.
  await(fun()->now_ms()>=CarriedDue+2000 end),_=act(A,1,inv(ToolId)),
  await(fun()->yonder_player:item_by_id(player(A),CarriedDyingId)=:=none end),
  assert_deleted(CarriedDyingId),assert_parent(CarriedFlowerId,null),same_flower(CarriedFlower,load(CarriedFlowerId)),
  %% A real passenger aboard a real rowboat keeps the released bouquet in
  %% inventory. Decay must neither orphan it at sea nor invent deck cargo.
  ShipId=maps:get(ship_id,player(C)),_=act(C,1,inv(ShipMarkerId)),
  await(fun()->yonder_player:item_by_id(player(C),ShipDyingId)=:=none end),
  assert_deleted(ShipDyingId),assert_parent(ShipFlowerId,maps:get(entity_id,player(C))),
  same_flower(ShipFlower,carried(C,ShipFlowerId)),ShipCargo=[id(I)||I<-yonder_item:contents(load(ShipId))],
  0=map_size(maps:get(loose,maps:get(vessel,load(ShipId)))),
  %% The exact row graph reloads with no general-container flag on a vase.
  ok=yonder_world:leave(A),ok=yonder_world:leave(B),ok=yonder_world:leave(C),
  await(fun()->yonder_router:public(A)=:=none andalso yonder_router:public(B)=:=none andalso yonder_router:public(C)=:=none end),
  stop(Sup),{ok,Reloaded}=yonder_sup:start_link(),put(vase_flowers_sup,Reloaded),
  {ok,A,_,_,_,_,_,_}=yonder_world:join(self(),<<"a">>),{ok,B,_,_,_,_,_,_}=yonder_world:join(SB,<<"b">>),
  {ok,C,_,_,_,_,_,_}=yonder_world:join(SC,<<"c">>),
  assert_parent(FlowerId,VaseId),assert_parent(VaseId,Tid),same_flower(Flower,flowers(displayed(Tid,VaseId))),assert_parts(Tid,VaseId,Blue),
  assert_parent(FaultFlowerId,FaultId),assert_parent(BudgetFlowerId,FitVaseId),48=descendants(load(FitsId)),
  assert_parent(OtherFlowerId,RaceId),assert_parent(RaceFlowerId,maps:get(entity_id,player(B))),
  assert_parent(DestroyFlowerId,null),assert_parent(SpillFlowerId,SpillVaseId),assert_parent(SpillVaseId,null),
  assert_deleted(CarriedDyingId),assert_parent(CarriedFlowerId,null),
  assert_deleted(ShipDyingId),assert_parent(ShipFlowerId,maps:get(entity_id,player(C))),same_flower(ShipFlower,carried(C,ShipFlowerId)),
  assert_deleted(ExpiredId),false=yonder_item:is_container(load(SpillVaseId)),
  200000=yonder_fluids:volume(displayed(Tid,CupId)),assert_parent(id(Water),CupId),
  {ok,[{command_result,Wire,1,_}]}=gen_server:call(yonder_router:player(A),Command),assert_parent(FlowerId,VaseId),
  io:format("PASS vase flowers real one-second sitting, two-part vase picking, owned metadata/age/mass, Take/drop/replace, exact removal,48-descendant cap, access/move/cancel/fault, concurrent placement/stale removal, natural decay, destruction spills, real-ship carried recovery, durable replay and restart~n")
 after exit(SB,kill),exit(SC,kill),stop(get(vase_flowers_sup)),fixture_pg:close() end.
item(T)->yonder_item:new(fixture_pg:next_item_id(),T,80.0).
id(I)->maps:get(id,I).
now_ms()->erlang:system_time(millisecond).
bouquet(Colour)->(item(bouquet))#{floral=>#{colour=>Colour,species=>bluebell,genes=>yonder_garden_genetics:new(12345)},last_decay_ms=>now_ms()}.
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
inv(Id)->{6,0,0,0,Id}.
ground(Id)->{4,0,0,0,Id}.
surface(Parent,Slot,Child)->{12,Slot,0,0,Parent,Child}.
target(I,Id)->[{Slot,_}]=[{S,C}||{S,C}<-maps:to_list(maps:get(surface_items,I)),id(C)=:=Id],surface(id(I),Slot,Id).
act(P,A,T)->yonder_world:context_act(P,A,T).
board(P,Id,N)->case act(P,810,ground(Id)) of
 {ok,_}->ok;
 {error,<<"Action could not be saved; please try again">>} when N>0->timer:sleep(20),board(P,Id,N-1);
 Other->error({boarding_failed,Other}) end.
select(P,Id)->{ok,Slot}=yonder_player:item_index(player(P),Id),{ok,_}=yonder_world:select_item(P,Slot),ok.
menu(P,A,T)->{ok,[{context_menu,8,As}]}=yonder_world:context_query(P,8,T),true=lists:keymember(A,1,As).
sit(P,Chair)->case yonder_rest:mode(player(P)) of sitting->ok;_->work(P,1930,ground(Chair)),sitting=yonder_rest:mode(player(P)),ok end.
begin_work(P,A,T)->flush(),{ok,Ms}=act(P,A,T),{action_started,A,1000,_}=lists:keyfind(action_started,1,Ms),ok.
work(P,A,T)->flush(),{ok,_}=act(P,A,T),complete(P,fun()->ok end),0=done(A),ok.
carried(P,Id)->{ok,I}=yonder_player:item_by_id(player(P),Id),I.
displayed(Tid,Id)->[I]=[I||I<-yonder_surface:items(load(Tid)),id(I)=:=Id],I.
flowers(I)->maps:get(vase_flowers,I).
same_flower(Before,After)->
 true=maps:with([id,type,quality,weight,material,floral],Before)=:=maps:with([id,type,quality,weight,material,floral],After),
 true=yonder_item:damage(After)>=yonder_item:damage(Before),true=maps:get(last_decay_ms,After)>=maps:get(last_decay_ms,Before),
 true=exact_decay(After)>=exact_decay(Before),ok.
exact_decay(I)->case maps:get(decay_state,I,none) of {_,D}->D;_->yonder_item:damage(I) end.
assert_parts(Tid,VaseId,Colour)->
 Entries=[E||{_,_,Id,_}=E<-yonder_surface:render_entries(load(Tid),now_ms()),Id=:=VaseId],
 [{{ceramic_vase,X,Y,Z,1.0,1.0,1.0,Yaw,_,_,_},Slot,VaseId,0},
  {{bouquet,FX,FY,FZ,Scale,Scale,Scale,FYaw,R,G,B},Slot,VaseId,0}]=Entries,
 near(X,FX),near(Z,FZ),near(Y+0.6,FY),near(0.9,Scale),near(Yaw,FYaw),Colour={R,G,B},ok.
descendants(I)->lists:sum([1+descendants(C)||C<-yonder_lock:children(I)]).
load(Id)->load(Id,5).
load(Id,N)->case fixture_pg:load_world() of {_,_,Items}->maps:get(Id,Items);
 {rollback,{badmatch,{error,revision_conflict}}} when N>0->timer:sleep(20),load(Id,N-1) end.
assert_parent(Id,Parent)->{C,W}=get(fixture_pg),{ok,#{container_id:=Parent,deleted:=false}}=yonder_pg:execute(C,{get_entity,W,Id}),ok.
assert_deleted(Id)->{C,W}=get(fixture_pg),{ok,#{deleted:=true}}=yonder_pg:execute(C,{get_entity,W,Id}),ok.
near(A,B) when abs(A-B)<1.0e-6->ok;near(A,B)->error({different,A,B}).
pending(P)->maps:get(pending,gen_server:call(yonder_router:player(P),commit_status)).
player(Id)->S=sys:get_state(yonder_router:player(Id),1000),
 [P]=[P||M<-tuple_to_list(S),is_map(M),{ok,P}<-[maps:find(Id,M)],is_map(P),maps:is_key(inventory,P)],P.
complete(Id,F)->Seq=maps:get(action_seq,player(Id)),sys:replace_state(yonder_router:player(Id),fun(S)->F(),{noreply,N}=yonder_world:handle_info({action_complete,Id,Seq},S),N end),ok.
done(A)->receive {push,{action_done,A,Status}}->Status after 10000->error({completion_timeout,A}) end.
observer_done(A)->receive {b,{push,{action_done,A,Status}}}->Status after 10000->error({observer_completion_timeout,A}) end.
flush()->receive {push,_}->flush();{b,{push,_}}->flush();{c,{push,_}}->flush() after 0->ok end.
sink(P)->receive M->P!{b,M},sink(P) end.
sink_c(P)->receive M->P!{c,M},sink_c(P) end.
await(F)->await(F,700).
await(_,0)->error(await_timeout);
await(F,N)->case F() of true->ok;_->timer:sleep(10),await(F,N-1) end.
stop(Sup)->unlink(Sup),Ref=monitor(process,Sup),exit(Sup,shutdown),receive {'DOWN',Ref,process,Sup,_}->ok after 5000->error(shutdown_timeout) end.

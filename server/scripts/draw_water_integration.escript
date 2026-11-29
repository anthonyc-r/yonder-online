#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory])->
 Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
 [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
 {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
 {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
 ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
 File=filename:join(Directory,"draw-water.ymap"),
 Corners=maps:from_list([{{X,Y},{40,grass,20}}||X<-lists:seq(0,32),Y<-lists:seq(0,32)]),
 ok=yonder_map:save(File,#{width=>32,height=>32,spawn=>{10.5,10.5,0.0},corners=>Corners}),ok=fixture_pg:prepare(File),
 First=water(0.1,20.0),Second=water(0.4,80.0),Mix=(item(clay_pitcher))#{contents=>[First,Second]},MixId=id(Mix),
 Stale=filled(clay_pitcher,0.5,60.0),StaleId=id(Stale),[StaleWater]=yonder_item:contents(Stale),
 Turn=filled(clay_pitcher,0.5,70.0),TurnId=id(Turn),
 Now=erlang:system_time(millisecond),Lamp=(item(clay_lamp))#{fuel_ms=>120000,lit=>true,heat_tick=>Now,temperature=>20.0},LampId=id(Lamp),
 Table=(at(item(trestle_table)))#{surface_items=>#{1=>Mix,2=>Stale,3=>Turn,4=>Lamp}},Tid=id(Table),
 Chair=at(item(chair)),ChairId=id(Chair),
 Race=at(filled(barrel,0.5,55.0)),RaceId=id(Race),[RaceWater]=yonder_item:contents(Race),
 Fault=at(filled(stone_basin,0.5,60.0)),FaultId=id(Fault),[FaultWater]=yonder_item:contents(Fault),
 Current=at(filled(clay_pitcher,0.2,20.0)),CurrentId=id(Current),[CurrentWater]=yonder_item:contents(Current),
 Tiny=at(filled(wooden_cup,0.000003,90.0)),TinyId=id(Tiny),[TinyWater]=yonder_item:contents(Tiny),
 Removed=at(filled(pottery_amphora,0.5,75.0)),RemovedId=id(Removed),
 Locked=(at(filled(barrel,1.0,80.0)))#{fitted_lock=>(item(lock))#{lock_id=>1234}},
 Trap=(item(trap_thorn_lash))#{trap=>#{state=>armed,expires=>Now+120000}},
 Trapped=(at(filled(barrel,1.0,80.0)))#{fitted_trap=>Trap},
 Far=(at(filled(barrel,1.0,80.0)))#{tile_x=>15},Floor=(at(filled(barrel,1.0,80.0)))#{mine_cell=>2},
 Mug=filled(ceramic_mug,0.1,40.0),MugId=id(Mug),[MugWater]=yonder_item:contents(Mug),
 Drain=item(wooden_cup),DrainId=id(Drain),Spare=item(wooden_cup),SpareId=id(Spare),
 TinyReceiver=filled(wooden_cup,0.249999,40.0),TinyReceiverId=id(TinyReceiver),[TinyReceiverWater]=yonder_item:contents(TinyReceiver),
 CurrentReceiver=item(wooden_cup),CurrentReceiverId=id(CurrentReceiver),RaceA=item(ceramic_mug),RaceAId=id(RaceA),
 RaceB=item(ceramic_mug),RaceBId=id(RaceB),Refill=filled(clay_pitcher,0.4,80.0),RefillId=id(Refill),
 [ok=fixture_pg:save_ground_item(I)||I<-[Table,Chair,Race,Fault,Current,Tiny,Removed,Locked,Trapped,Far,Floor]],
 ok=fixture_pg:seed_player((yonder_player:new(<<"a">>,{10.5,10.5}))#{inventory=>[Mug,Drain,Spare,TinyReceiver,CurrentReceiver,RaceA],selected=>0}),
 ok=fixture_pg:seed_player((yonder_player:new(<<"b">>,{10.5,10.5}))#{inventory=>[RaceB,Refill],selected=>0}),
 {ok,Sup}=yonder_sup:start_link(),put(draw_water_sup,Sup),Parent=self(),SB=spawn(fun()->sink(Parent) end),
 try
  {ok,A,_,_,_,_,_,_}=yonder_world:join(self(),<<"a">>),{ok,B,_,_,_,_,_,_}=yonder_world:join(SB,<<"b">>),
  Target=surface(Tid,1,MixId),select(A,MugId),menu(A,Target),menu(A,ground(RaceId)),
  {ok,_}=act(A,6,inv(MugId)),sit(A,ChairId),Skills=maps:get(skills,player(A)),
  ok=yonder_world:set_condition(<<"a">>,stamina,5.0),flush(),Wire=crypto:strong_rand_bytes(16),
  Command={command,A,Wire,0,{context_act,A,1948,Target}},Start=erlang:monotonic_time(millisecond),
  {ok,Started}=gen_server:call(yonder_router:player(A),Command),
  {action_started,1948,1000,_}=lists:keyfind(action_started,1,Started),
  {command_result,Wire,0,_}=lists:keyfind(command_result,1,Started),0=done(1948),
  true=erlang:monotonic_time(millisecond)-Start>=900,
  sitting=yonder_rest:mode(player(A)),Skills=maps:get(skills,player(A)),
  350000=carried_volume(A,MugId),near(18000.0/350.0,yonder_fluids:quality(carried(A,MugId))),
  [MugOut]=yonder_item:contents(carried(A,MugId)),true=id(MugOut)=:=id(MugWater),
  250000=yonder_fluids:volume(displayed(Tid,MixId)),near(80.0,yonder_fluids:quality(displayed(Tid,MixId))),
  [Remaining]=yonder_item:contents(displayed(Tid,MixId)),true=id(Remaining)=:=id(Second),
  assert_deleted(id(First)),assert_parent(id(Second),MixId),assert_parent(MixId,Tid),assert_parent(id(MugWater),MugId),
  container_refresh(MugId,350000),
  %% Replayed receipt and duplicate timer cannot draw again or refill a full mug.
  Seq=maps:get(action_seq,player(A)),yonder_router:player(A)!{action_complete,A,Seq},
  {ok,[{command_result,Wire,1,_}]}=gen_server:call(yonder_router:player(A),Command),
  250000=yonder_fluids:volume(displayed(Tid,MixId)),
  %% Exhaustion deletes only the source water row. The displayed vessel and
  %% unrelated light remain owned by the table, and the receiver stays active.
  select(A,DrainId),begin_draw(A,Target),0=done(1948),250000=carried_volume(A,DrainId),
  0=yonder_fluids:volume(displayed(Tid,MixId)),assert_deleted(id(Second)),assert_parent(MixId,Tid),
  {ok,#{id:=DrainId}}=yonder_player:selected_item(player(A)),
  SavedLamp=displayed(Tid,LampId),true=maps:get(lit,SavedLamp),true=maps:get(fuel_ms,SavedLamp)>0,
  select(A,SpareId),{error,_}=act(A,1948,Target),
  %% The integer microlitre path retains both existing row identities and a
  %% two-microlitre source remainder without rounding water into existence.
  select(A,TinyReceiverId),begin_draw(A,ground(TinyId)),0=done(1948),
  250000=carried_volume(A,TinyReceiverId),2=yonder_fluids:volume(load(TinyId)),
  near((249999.0*40.0+90.0)/250000.0,yonder_fluids:quality(carried(A,TinyReceiverId))),
  assert_parent(id(TinyWater),TinyId),assert_parent(id(TinyReceiverWater),TinyReceiverId),
  %% A committed refill while the draw waits changes its current contents,
  %% not its identity. Completion draws from that updated row and quality.
  select(A,CurrentReceiverId),select(B,RefillId),begin_draw(A,ground(CurrentId)),
  {ok,_}=act(B,1947,ground(CurrentId)),complete(B,fun()->ok end),0=observer_done(1947),
  600000=yonder_fluids:volume(load(CurrentId)),near(60.0,yonder_fluids:quality(load(CurrentId))),
  complete(A,fun()->ok end),0=done(1948),250000=carried_volume(A,CurrentReceiverId),
  near(60.0,yonder_fluids:quality(carried(A,CurrentReceiverId))),350000=yonder_fluids:volume(load(CurrentId)),
  assert_parent(id(CurrentWater),CurrentId),0=carried_volume(B,RefillId),
  %% Permissions and source location apply at admission, with whole-vessel
  %% activation required even when an exact water row is selected in its UI.
  select(A,SpareId),[begin {error,_}=act(A,1948,ground(id(I))) end||I<-[Locked,Trapped,Far,Floor]],
  {ok,_}=act(A,6,inv(MugId)),{ok,_}=act(A,920,contained(id(MugWater))),
  {error,<<"Activate a carried water vessel">>}=act(A,1948,ground(FaultId)),select(A,SpareId),
  %% Switching the activated receiver or cancelling the normal progress bar
  %% cannot spend source water or leave a late timer that later fills it.
  begin_draw(A,ground(FaultId)),select(A,RaceAId),complete(A,fun()->ok end),1=done(1948),
  500000=yonder_fluids:volume(load(FaultId)),0=carried_volume(A,SpareId),0=carried_volume(A,RaceAId),
  select(A,SpareId),begin_draw(A,ground(FaultId)),Cancelled=maps:get(action_seq,player(A)),
  {ok,Stopped}=act(A,0,ground(FaultId)),true=lists:member({action_done,1948,1},Stopped),
  yonder_router:player(A)!{action_complete,A,Cancelled},timer:sleep(50),
  500000=yonder_fluids:volume(load(FaultId)),0=carried_volume(A,SpareId),
  %% Another actor may take or turn a source while the action waits. The
  %% original root/slot/child/pose signature must fail without recreating it.
  begin_draw(A,surface(Tid,2,StaleId)),{ok,_}=act(B,1941,surface(Tid,2,StaleId)),
  complete(B,fun()->ok end),0=observer_done(1941),complete(A,fun()->ok end),1=done(1948),
  500000=carried_volume(B,StaleId),assert_parent(StaleId,maps:get(entity_id,player(B))),assert_parent(id(StaleWater),StaleId),
  begin_draw(A,surface(Tid,3,TurnId)),{ok,_}=act(B,1943,surface(Tid,3,TurnId)),
  complete(B,fun()->ok end),0=observer_done(1943),complete(A,fun()->ok end),1=done(1948),
  500000=yonder_fluids:volume(displayed(Tid,TurnId)),
  begin_draw(A,surface(Tid,3,TurnId)),{ok,_}=act(B,1943,ground(Tid)),
  complete(B,fun()->ok end),0=observer_done(1943),complete(A,fun()->ok end),1=done(1948),
  begin_draw(A,ground(RemovedId)),{ok,_}=act(B,5,ground(RemovedId)),
  complete(A,fun()->ok end),1=done(1948),500000=carried_volume(B,RemovedId),0=carried_volume(A,SpareId),
  %% A failed durable save changes neither SQL nor the live projection. The
  %% next admitted action still succeeds with the original source row.
  begin_draw(A,ground(FaultId)),{ok,Before}=fixture_pg:load_player(<<"a">>),
  complete(A,fun()->fixture_pg:fault_player(<<"a">>) end),1=done(1948),
  500000=yonder_fluids:volume(load(FaultId)),0=carried_volume(A,SpareId),assert_parent(id(FaultWater),FaultId),
  ok=fixture_pg:save_player(Before#{username=><<"a">>}),
  begin_draw(A,ground(FaultId)),0=done(1948),250000=yonder_fluids:volume(load(FaultId)),250000=carried_volume(A,SpareId),
  %% Hold the first save behind PostgreSQL. The second completion conflicts
  %% with its reserved source; retrying draws only the finite remainder.
  select(A,RaceAId),select(B,RaceBId),begin_draw(A,ground(RaceId)),{ok,_}=act(B,1948,ground(RaceId)),
  await(fun()->pending(A)=:=0 end),ok=sys:suspend(yonder_db_pool),
  StatusB=try
   complete(A,fun()->ok end),await(fun()->pending(A)>0 end),complete(B,fun()->ok end),
   Rejected=observer_done(1948),1=Rejected,
   500000=yonder_fluids:volume(load(RaceId)),0=carried_volume(A,RaceAId),0=carried_volume(B,RaceBId),Rejected
  after ok=sys:resume(yonder_db_pool) end,
  StatusA=done(1948),[0,1]=lists:sort([StatusA,StatusB]),
  150000=yonder_fluids:volume(load(RaceId)),350000=carried_volume(A,RaceAId)+carried_volume(B,RaceBId),
  case StatusA of
   1->begin_draw(A,ground(RaceId)),0=done(1948);
   0->{ok,_}=act(B,1948,ground(RaceId)),0=observer_done(1948)
  end,
  0=yonder_fluids:volume(load(RaceId)),500000=carried_volume(A,RaceAId)+carried_volume(B,RaceBId),
  assert_deleted(id(RaceWater)),assert_ground(RaceId),
  AV=carried_volume(A,RaceAId),BV=carried_volume(B,RaceBId),Skills=maps:get(skills,player(A)),
  %% Restart reconstructs water rows under the receiver or displayed source,
  %% and a replay of the original command still has no physical effect.
  ok=yonder_world:leave(A),ok=yonder_world:leave(B),
  await(fun()->yonder_router:public(A)=:=none andalso yonder_router:public(B)=:=none end),
  stop(Sup),{ok,Reloaded}=yonder_sup:start_link(),put(draw_water_sup,Reloaded),
  {ok,A,_,_,_,_,_,_}=yonder_world:join(self(),<<"a">>),{ok,B,_,_,_,_,_,_}=yonder_world:join(SB,<<"b">>),
  AV=carried_volume(A,RaceAId),BV=carried_volume(B,RaceBId),350000=carried_volume(A,MugId),
  near(18000.0/350.0,yonder_fluids:quality(carried(A,MugId))),assert_parent(id(MugWater),MugId),
  0=yonder_fluids:volume(displayed(Tid,MixId)),assert_parent(MixId,Tid),assert_parent(LampId,Tid),
  500000=yonder_fluids:volume(displayed(Tid,TurnId)),250000=yonder_fluids:volume(load(FaultId)),
  2=yonder_fluids:volume(load(TinyId)),350000=yonder_fluids:volume(load(CurrentId)),
  {ok,[{command_result,Wire,1,_}]}=gen_server:call(yonder_router:player(A),Command),
  0=yonder_fluids:volume(displayed(Tid,MixId)),350000=carried_volume(A,MugId),
  io:format("PASS draw water real one-second seated timer, finite FIFO capacity/quality, microlitres, exact row ownership, current source refill, locks/traps/reach/floor, activation, cancel, stale root/child/pose, failed save, concurrent commits, replay and restart~n")
 after exit(SB,kill),stop(get(draw_water_sup)),fixture_pg:close() end.
item(T)->yonder_item:new(fixture_pg:next_item_id(),T,80.0).
id(I)->maps:get(id,I).
water(Kg,Q)->(item(water))#{weight=>Kg,quality=>Q}.
filled(T,Kg,Q)->(item(T))#{contents=>[water(Kg,Q)]}.
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
inv(Id)->{6,0,0,0,Id}.
ground(Id)->{4,0,0,0,Id}.
contained(Id)->{9,0,0,0,Id}.
surface(Parent,Slot,Child)->{12,Slot,0,0,Parent,Child}.
act(P,A,T)->yonder_world:context_act(P,A,T).
select(P,Id)->{ok,Slot}=yonder_player:item_index(player(P),Id),{ok,_}=yonder_world:select_item(P,Slot),ok.
menu(P,T)->{ok,[{context_menu,8,As}]}=yonder_world:context_query(P,8,T),true=lists:keymember(1948,1,As).
sit(P,Chair)->flush(),{ok,_}=act(P,1930,ground(Chair)),0=done(1930),sitting=yonder_rest:mode(player(P)),ok.
begin_draw(P,T)->flush(),{ok,Ms}=act(P,1948,T),{action_started,1948,1000,_}=lists:keyfind(action_started,1,Ms),ok.
container_refresh(Id,Volume)->receive {push,{container,Id,_,Rows}}->
 case lists:sum([yonder_fluids:volume(W)||#{type:=water}=W<-Rows]) of Volume->ok;_->container_refresh(Id,Volume) end
 after 1000->error({missing_container_refresh,Id,Volume}) end.
carried(P,Id)->{ok,I}=yonder_player:item_by_id(player(P),Id),I.
carried_volume(P,Id)->yonder_fluids:volume(carried(P,Id)).
displayed(Tid,Id)->[I]=[I||I<-yonder_surface:items(load(Tid)),id(I)=:=Id],I.
load(Id)->load(Id,5).
load(Id,N)->case fixture_pg:load_world() of {_,_,Items}->maps:get(Id,Items);
 {rollback,{badmatch,{error,revision_conflict}}} when N>0->timer:sleep(20),load(Id,N-1) end.
assert_parent(Id,Parent)->{C,W}=get(fixture_pg),{ok,#{container_id:=Parent}}=yonder_pg:execute(C,{get_entity,W,Id}),ok.
assert_ground(Id)->assert_parent(Id,null).
assert_deleted(Id)->{C,W}=get(fixture_pg),{ok,#{deleted:=true}}=yonder_pg:execute(C,{get_entity,W,Id}),ok.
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

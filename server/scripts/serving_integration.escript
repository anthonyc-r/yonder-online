#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory])->
 Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
 [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
 {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
 {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
 ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
 File=filename:join(Directory,"serving.ymap"),Corners=maps:from_list([{{X,Y},{40,grass,20}}||X<-lists:seq(0,32),Y<-lists:seq(0,32)]),
 ok=yonder_map:save(File,#{width=>32,height=>32,spawn=>{10.5,10.5,0.0},corners=>Corners}),ok=fixture_pg:prepare(File),
 First=water(0.1,20.0),Second=water(0.4,80.0),Mix=(item(clay_pitcher))#{contents=>[First,Second]},Mid=maps:get(id,Mix),
 Chosen=water(0.05,90.0),Tiny=water(0.000003,30.0),Rows=(item(clay_pitcher))#{contents=>[water(0.1,20.0),Chosen,Tiny]},Rid=maps:get(id,Rows),
 Big=filled(waterskin,2.5,80.0),Bid=maps:get(id,Big),Fault=filled(clay_pitcher,0.5,60.0),Fid=maps:get(id,Fault),
 Cup=item(wooden_cup),CupId=maps:get(id,Cup),Stale=item(wooden_cup),StaleId=maps:get(id,Stale),
 Table=(at(item(table)))#{surface_items=>#{1=>Cup,2=>Stale}},Tid=maps:get(id,Table),
 Chair=at(item(chair)),ChairId=maps:get(id,Chair),
 Empty=at(item(wooden_cup)),Eid=maps:get(id,Empty),Existing=at(filled(wooden_cup,0.05,40.0)),Xid=maps:get(id,Existing),[OldWater]=yonder_item:contents(Existing),
 Failure=at(item(wooden_cup)),FailureId=maps:get(id,Failure),Drink=at(filled(clay_pitcher,1.8,20.0)),Did=maps:get(id,Drink),[DrinkWater]=yonder_item:contents(Drink),
 Locked=(at(item(wooden_cup)))#{fitted_lock=>(item(lock))#{lock_id=>1234}},
 Trap=(item(trap_thorn_lash))#{trap=>#{state=>armed,expires=>erlang:system_time(millisecond)+120000}},
 Trapped=(at(item(barrel)))#{fitted_trap=>Trap},Far=(at(item(wooden_cup)))#{tile_x=>15},Floor=(at(item(wooden_cup)))#{mine_cell=>2},
 [ok=fixture_pg:save_ground_item(I)||I<-[Table,Chair,Empty,Existing,Failure,Drink,Locked,Trapped,Far,Floor]],
 ok=fixture_pg:seed_player((yonder_player:new(<<"a">>,{10.5,10.5}))#{inventory=>[Mix,Rows,Big,Fault],selected=>0}),
 ok=fixture_pg:seed_player(yonder_player:new(<<"b">>,{10.5,10.5})),
 {ok,Sup}=yonder_sup:start_link(),put(serving_sup,Sup),Parent=self(),SB=spawn(fun()->sink(Parent) end),
 try
  {ok,A,_,_,_,_,_,_}=yonder_world:join(self(),<<"a">>),{ok,B,_,_,_,_,_,_}=yonder_world:join(SB,<<"b">>),
  %% Fill a displayed cup while seated, using FIFO source rows and exact capacity.
  select(A,Mid),{ok,_}=act(A,6,inv(Mid)),menu(A,surface(Tid,1,CupId)),
  {ok,_}=act(A,1930,ground(ChairId)),0=done(1930),sitting=yonder_rest:mode(player(A)),
  begin_pour(A,surface(Tid,1,CupId)),0=done(1947),sitting=yonder_rest:mode(player(A)),
  Loaded=displayed(Tid,CupId),250000=yonder_fluids:volume(Loaded),close(56.0,yonder_fluids:quality(Loaded)),
  [CupWater]=yonder_item:contents(Loaded),CWid=maps:get(id,CupWater),assert_parent(CupId,Tid),assert_parent(CWid,CupId),
  250000=carried_volume(A,Mid),[Remaining]=yonder_item:contents(carried(A,Mid)),
  true=maps:get(id,Remaining)=:=maps:get(id,Second),close(80.0,maps:get(quality,Remaining)),assert_deleted(maps:get(id,First)),
  source_refresh(Mid,250000),
  %% Finishing the source preserves its vessel identity, selected slot and UI.
  menu(A,ground(Eid)),begin_pour(A,ground(Eid)),0=done(1947),0=carried_volume(A,Mid),
  {ok,#{id:=Mid}}=yonder_player:selected_item(player(A)),none=maps:get(selected_water,player(A)),
  source_refresh(Mid,0),250000=yonder_fluids:volume(load(Eid)),close(80.0,yonder_fluids:quality(load(Eid))),
  assert_deleted(maps:get(id,Second)),{error,_}=act(A,1947,ground(FailureId)),
  %% Selecting one water row pours only that row and clears its exhausted selection.
  {ok,_}=act(A,6,inv(Rid)),{ok,_}=act(A,920,contained(maps:get(id,Chosen))),
  begin_pour(A,ground(Xid)),0=done(1947),none=maps:get(selected_water,player(A)),
  [KeptFirst,KeptTiny]=yonder_item:contents(carried(A,Rid)),100000=yonder_fluids:volume(KeptFirst),3=yonder_fluids:volume(KeptTiny),
  true=maps:get(id,KeptTiny)=:=maps:get(id,Tiny),assert_deleted(maps:get(id,Chosen)),
  100000=yonder_fluids:volume(load(Xid)),close(65.0,yonder_fluids:quality(load(Xid))),
  [MergedWater]=yonder_item:contents(load(Xid)),true=maps:get(id,MergedWater)=:=maps:get(id,OldWater),assert_parent(maps:get(id,MergedWater),Xid),
  source_refresh(Rid,100003),
  %% Access and source activation are checked again when the timer completes.
  select(A,Bid),[begin {error,_}=act(A,1947,ground(maps:get(id,I))) end||I<-[Locked,Trapped,Far,Floor]],
  begin_pour(A,ground(FailureId)),select(A,Fid),1=done(1947),0=yonder_fluids:volume(load(FailureId)),
  2500000=carried_volume(A,Bid),500000=carried_volume(A,Fid),
  begin_pour(A,ground(FailureId)),{ok,Stopped}=act(A,0,ground(FailureId)),
  true=lists:member({action_done,1947,1},Stopped),timer:sleep(1100),0=yonder_fluids:volume(load(FailureId)),500000=carried_volume(A,Fid),
  %% A stale surface child cannot be replaced or recreated by a later pour.
  select(A,Bid),begin_pour(A,surface(Tid,2,StaleId)),{ok,_}=act(B,1941,surface(Tid,2,StaleId)),
  complete(B,fun()->ok end),1=done(1947),2500000=carried_volume(A,Bid),
  false=lists:any(fun(I)->maps:get(id,I)=:=StaleId end,yonder_surface:items(load(Tid))),assert_parent(StaleId,maps:get(entity_id,player(B))),
  %% Failed storage changes neither source nor destination and leaks no new row.
  select(A,Fid),begin_pour(A,ground(FailureId)),{ok,Before}=fixture_pg:load_player(<<"a">>),
  complete(A,fun()->fixture_pg:fault_player(<<"a">>) end),1=done(1947),
  500000=carried_volume(A,Fid),0=yonder_fluids:volume(load(FailureId)),ok=fixture_pg:save_player(Before#{username=><<"a">>}),
  begin_pour(A,ground(FailureId)),0=done(1947),250000=carried_volume(A,Fid),250000=yonder_fluids:volume(load(FailureId)),
  %% A prior committed sip reduces the target. Pour fills its current room,
  %% preserving the remaining water identity and blending its current quality.
  select(A,Bid),ok=yonder_world:set_condition(<<"b">>,thirst,80.0),
  {ok,_}=act(B,1946,ground(Did)),begin_pour(A,ground(Did)),
  await(fun()->yonder_fluids:volume(load(Did))<1800000 end),
  {ok,_}=act(B,0,ground(Did)),1=observer_done(1946),BeforePour=yonder_fluids:volume(load(Did)),true=BeforePour>0,
  0=done(1947),2000000=yonder_fluids:volume(load(Did)),
  SourceLeft=2500000-(2000000-BeforePour),SourceLeft=carried_volume(A,Bid),
  close((BeforePour*20.0+(2000000-BeforePour)*80.0)/2000000,yonder_fluids:quality(load(Did))),
  [RefilledWater]=yonder_item:contents(load(Did)),true=maps:get(id,RefilledWater)=:=maps:get(id,DrinkWater),
  %% Full restart retains every container identity, volume, and blended quality.
  ok=yonder_world:leave(A),ok=yonder_world:leave(B),await(fun()->yonder_router:public(A)=:=none andalso yonder_router:public(B)=:=none end),
  stop(Sup),{ok,Reloaded}=yonder_sup:start_link(),put(serving_sup,Reloaded),
  {ok,A,_,_,_,_,_,_}=yonder_world:join(self(),<<"a">>),0=carried_volume(A,Mid),100003=carried_volume(A,Rid),
  SourceLeft=carried_volume(A,Bid),250000=yonder_fluids:volume(displayed(Tid,CupId)),
  close(56.0,yonder_fluids:quality(displayed(Tid,CupId))),assert_parent(CWid,CupId),assert_parent(CupId,Tid),
  100000=yonder_fluids:volume(load(Xid)),close(65.0,yonder_fluids:quality(load(Xid))),
  io:format("PASS serving one-second seated pours, ground/table ownership, finite capacity, FIFO quality, exact row selection, open source refresh, locks/traps/reach/floor, changed activation, cancellation, stale child, failed save, concurrent drink and restart~n")
 after exit(SB,kill),stop(get(serving_sup)),fixture_pg:close() end.
item(T)->yonder_item:new(fixture_pg:next_item_id(),T,80.0).
water(Kg,Q)->(item(water))#{weight=>Kg,quality=>Q}.
filled(T,Kg,Q)->(item(T))#{contents=>[water(Kg,Q)]}.
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
inv(Id)->{6,0,0,0,Id}.
ground(Id)->{4,0,0,0,Id}.
contained(Id)->{9,0,0,0,Id}.
surface(Parent,Slot,Child)->{12,Slot,0,0,Parent,Child}.
act(P,A,T)->yonder_world:context_act(P,A,T).
select(P,Id)->{ok,Slot}=yonder_player:item_index(player(P),Id),{ok,_}=yonder_world:select_item(P,Slot),ok.
menu(P,T)->{ok,[{context_menu,8,As}]}=yonder_world:context_query(P,8,T),true=lists:keymember(1947,1,As).
begin_pour(P,T)->flush(),{ok,Ms}=act(P,1947,T),{action_started,1947,1000,_}=lists:keyfind(action_started,1,Ms).
source_refresh(Id,Volume)->receive {push,{container,Id,_,Rows}}->
    case lists:sum([yonder_fluids:volume(W)||#{type:=water}=W<-Rows]) of Volume->ok;_->source_refresh(Id,Volume) end
    after 1000->error({missing_source_refresh,Id,Volume}) end.
carried(P,Id)->{ok,I}=yonder_player:item_by_id(player(P),Id),I.
carried_volume(P,Id)->yonder_fluids:volume(carried(P,Id)).
displayed(Tid,Id)->[I]=[I||I<-yonder_surface:items(load(Tid)),maps:get(id,I)=:=Id],I.
load(Id)->load(Id,5).
load(Id,N)->case fixture_pg:load_world() of {_,_,Items}->maps:get(Id,Items);
 {rollback,{badmatch,{error,revision_conflict}}} when N>0->timer:sleep(20),load(Id,N-1) end.
assert_parent(Id,Parent)->{C,W}=get(fixture_pg),{ok,#{container_id:=Parent}}=yonder_pg:execute(C,{get_entity,W,Id}),ok.
assert_deleted(Id)->{C,W}=get(fixture_pg),{ok,#{deleted:=true}}=yonder_pg:execute(C,{get_entity,W,Id}),ok.
close(A,B)->true=abs(A-B)<1.0e-6,ok.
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

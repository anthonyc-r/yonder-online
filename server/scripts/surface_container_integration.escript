#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory])->
 Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
 [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
 {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
 {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
 ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
 File=filename:join(Directory,"surface-containers.ymap"),
 Corners=maps:from_list([{{X,Y},{40,grass,20}}||X<-lists:seq(0,32),Y<-lists:seq(0,32)]),
 ok=yonder_map:save(File,#{width=>32,height=>32,spawn=>{10.5,10.5,0.0},corners=>Corners}),ok=fixture_pg:prepare(File),
 Now=now_ms(),First=food(bread,0.2,20.0),Chosen=food(berry_bread,0.3,70.0),RaceFood=food(cooked_mushroom,0.1,60.0),
 Basket=(item(reed_table_basket))#{contents=>[First,Chosen,RaceFood]},BasketId=id(Basket),
 Salt=food(salt,0.4,80.0),Cellar=(item(clay_salt_cellar))#{contents=>[Salt]},CellarId=id(Cellar),
 Water=food(water,0.2,50.0),Cup=(item(wooden_cup))#{contents=>[Water]},CupId=id(Cup),
 Flowers=(item(bouquet))#{floral=>#{colour=>{0.25,0.65,0.9},species=>bluebell}},
 Vase=(item(ceramic_vase))#{vase_flowers=>Flowers},VaseId=id(Vase),
 Lamp=(item(clay_lamp))#{fuel_ms=>120000,lit=>true,heat_tick=>Now,temperature=>20.0},LampId=id(Lamp),
 Table=(at(item(trestle_table)))#{surface_items=>#{0=>Vase,1=>Basket,2=>Cellar,3=>Cup,4=>Lamp}},Tid=id(Table),
 Chair=at(item(chair)),ChairId=id(Chair),
 Added=food(cooked_meat,0.2,55.0),AddedId=id(Added),FailureFood=food(bread,0.2,45.0),FailureId=id(FailureFood),
 SmallSalt=food(salt,0.1,65.0),SmallSaltId=id(SmallSalt),BigSalt=food(salt,0.2,30.0),
 Rock=item(rock),Nested=item(wooden_cup),SpareBasket=item(reed_table_basket),SpareId=id(SpareBasket),
 Mallet=item(mallet),MalletId=id(Mallet),Key=(item(key))#{lock_id=>9988},KeyId=id(Key),
 Lock=(item(lock))#{lock_id=>9988},LockedBasket=item(reed_table_basket),LockedId=id(LockedBasket),
 Locked=(at(item(storage_crate)))#{fitted_lock=>Lock,surface_items=>#{0=>LockedBasket}},LockedRoot=id(Locked),
 Trap=(item(trap_thorn_lash))#{trap=>#{state=>armed,expires=>Now+120000}},
 TrapBasket=item(reed_table_basket),Trapped=(at(item(storage_crate)))#{fitted_trap=>Trap,surface_items=>#{0=>TrapBasket}},
 FloorBasket=item(reed_table_basket),Floor=(at(item(table)))#{mine_cell=>2,surface_items=>#{0=>FloorBasket}},
 FullBasket=(item(reed_table_basket))#{contents=>[food(cooked_meat,2.9,80.0)]},FullId=id(FullBasket),
 Full=(at(item(table)))#{surface_items=>#{0=>FullBasket}},FullRoot=id(Full),
 BudgetBasket=item(reed_table_basket),BudgetId=id(BudgetBasket),
 Budget=(at(item(storage_crate)))#{contents=>[item(rock)||_<-lists:seq(1,47)],surface_items=>#{0=>BudgetBasket}},BudgetRoot=id(Budget),
 DecayFood=food(cooked_meat,0.2,80.0),DecayFoodId=id(DecayFood),DecayDue=Now+6000,
 Decaying=(item(reed_table_basket))#{quality=>1.0,damage=>99,decay_state=>{99,99.4999},last_decay_ms=>DecayDue,contents=>[DecayFood]},DecayId=id(Decaying),
 DecayTable=(at(item(table)))#{surface_items=>#{0=>Decaying}},DecayRoot=id(DecayTable),
 SpillFood=food(bread,0.2,80.0),SpillBasket=(item(reed_table_basket))#{contents=>[SpillFood]},SpillId=id(SpillBasket),
 Destroy=(at(item(table)))#{damage=>99,last_decay_ms=>Now+600000,surface_items=>#{0=>SpillBasket}},DestroyId=id(Destroy),
 [ok=fixture_pg:save_ground_item(I)||I<-[Table,Chair,Locked,Trapped,Floor,Full,Budget,DecayTable,Destroy]],
 ok=fixture_pg:seed_player((yonder_player:new(<<"a">>,{10.5,10.5}))#{inventory=>[Added,FailureFood,SmallSalt,BigSalt,Rock,Nested,Key],selected=>0}),
 ok=fixture_pg:seed_player((yonder_player:new(<<"b">>,{10.5,10.5}))#{inventory=>[SpareBasket,Mallet],selected=>0}),
 [ok=fixture_pg:seed_player(yonder_player:new(U,{10.5,10.5}))||U<-[<<"c">>,<<"d">>]],
 {ok,Sup}=yonder_sup:start_link(),put(surface_container_sup,Sup),Parent=self(),
 SB=spawn(fun()->sink(Parent,b) end),SC=spawn(fun()->sink(Parent,c) end),SD=spawn(fun()->sink(Parent,d) end),
 try
  {ok,A,_,_,_,_,_,_}=yonder_world:join(self(),<<"a">>),{ok,B,_,_,_,_,_,_}=yonder_world:join(SB,<<"b">>),
  {ok,C,_,_,_,_,_,_}=yonder_world:join(SC,<<"c">>),{ok,D,_,_,_,_,_,_}=yonder_world:join(SD,<<"d">>),
  open(D,surface(DecayRoot,0,DecayId),DecayId),
  work(A,1930,ground(ChairId)),Skills=maps:get(skills,player(A)),
  Target=surface(Tid,1,BasketId),menu(A,Target),open(A,Target,BasketId),open(B,Target,BasketId),
  bound(A,{Tid,1,BasketId}),bound(B,{Tid,1,BasketId}),sitting=yonder_rest:mode(player(A)),
  %% The user chooses the second row explicitly. Its durable command can be
  %% replayed even after that serving is put back without taking it twice.
  flush(),Wire=crypto:strong_rand_bytes(16),Command={command,A,Wire,0,{container_command,A,2,BasketId,id(Chosen)}},
  {ok,Selected}=gen_server:call(yonder_router:player(A),Command),
  {command_result,Wire,1,_}=lists:keyfind(command_result,1,Selected),
  assert_parent(id(Chosen),maps:get(entity_id,player(A))),assert_parent(id(First),BasketId),
  row_ids(BasketId,Tid,[id(First),id(RaceFood)]),viewer_rows(b,BasketId,[id(First),id(RaceFood)]),
  sitting=yonder_rest:mode(player(A)),
  %% Inventory Eat remains progressive while seated, with the same row and
  %% nutrition rules. Escape retains only the uneaten portion and no skill gain.
  ok=yonder_world:set_condition(<<"a">>,hunger,80.0),flush(),{ok,_}=act(A,10,inv(id(Chosen))),
  await(fun()->yonder_item:weight(carried(A,id(Chosen)))<0.3 end),sitting=yonder_rest:mode(player(A)),
  {ok,_}=act(A,0,inv(id(Chosen))),1=done(10),Partial=yonder_item:weight(carried(A,id(Chosen))),
  true=Partial>0 andalso Partial<0.3,Skills=maps:get(skills,player(A)),true=hunger(A)<80.0,
  70.0=maps:get(quality,carried(A,id(Chosen))),
  standing=yonder_rest:mode(player(A)),work(A,1930,ground(ChairId)),
  {ok,_}=command(A,1,BasketId,id(Chosen)),assert_parent(id(Chosen),BasketId),sitting=yonder_rest:mode(player(A)),
  {ok,[{command_result,Wire,1,_}]}=gen_server:call(yonder_router:player(A),Command),assert_parent(id(Chosen),BasketId),
  close(Partial,yonder_item:weight(content(displayed(Tid,BasketId),id(Chosen)))),
  %% Both windows refresh after stores, but unrelated sibling light and flower
  %% changes must leave the exact binding open and its chosen rows available.
  flush(),{ok,_}=command(A,1,BasketId,AddedId),assert_parent(AddedId,BasketId),
  viewer_rows(b,BasketId,[id(First),id(RaceFood),id(Chosen),AddedId]),bound(A,{Tid,1,BasketId}),
  {ok,_}=act(B,1944,surface(Tid,4,LampId)),complete(B,fun()->ok end),0=other_done(b,1944),
  bound(A,{Tid,1,BasketId}),bound(B,{Tid,1,BasketId}),no_closed(BasketId),
  {ok,_}=act(A,5,contained(AddedId)),assert_parent(AddedId,maps:get(entity_id,player(A))),sitting=yonder_rest:mode(player(A)),
  {error,_}=command(A,1,BasketId,id(Rock)),{error,_}=command(A,1,BasketId,id(Nested)),
  %% Salt and prepared-food capacities keep their ordinary rules; attaching a
  %% container to furniture cannot bypass the parent's48-descendant bound.
  open(A,surface(Tid,2,CellarId),CellarId),{error,_}=command(A,1,CellarId,id(BigSalt)),
  {error,_}=command(A,1,CellarId,AddedId),{ok,_}=command(A,1,CellarId,SmallSaltId),
  close(0.5,lists:sum([yonder_item:weight(I)||I<-yonder_item:contents(displayed(Tid,CellarId))])),
  assert_parent(SmallSaltId,CellarId),open(A,surface(FullRoot,0,FullId),FullId),{error,_}=command(A,1,FullId,AddedId),
  open(A,surface(BudgetRoot,0,BudgetId),BudgetId),{error,_}=command(A,1,BudgetId,AddedId),48=descendants(load(BudgetRoot)),
  assert_parent(AddedId,maps:get(entity_id,player(A))),
  %% Only one actor may take a particular row, including while its first save
  %% is held in PostgreSQL. No inventory or observer may claim an early move.
  open(A,Target,BasketId),open(B,Target,BasketId),flush(),await(fun()->pending(A)=:=0 end),
  ok=sys:suspend(yonder_db_pool),
  {ReqA,ReqB}=try
   RA=gen_server:send_request(yonder_router:player(A),{container_command,A,2,BasketId,id(RaceFood)}),
   await(fun()->pending(A)>0 end),RB=gen_server:send_request(yonder_router:player(B),{container_command,B,2,BasketId,id(RaceFood)}),
   assert_parent(id(RaceFood),BasketId),none=yonder_player:item_by_id(player(A),id(RaceFood)),none=yonder_player:item_by_id(player(B),id(RaceFood)),{RA,RB}
  after ok=sys:resume(yonder_db_pool) end,
  ReplyA=gen_server:wait_response(ReqA,5000),ReplyB=gen_server:wait_response(ReqB,5000),
  {Winner,Loser}=case {ReplyA,ReplyB} of
      {{reply,{ok,_}},{reply,{error,_}}}->{A,B};
      {{reply,{error,_}},{reply,{ok,_}}}->{B,A};
      _->error({invalid_race_outcomes,ReplyA,ReplyB}) end,
  assert_parent(id(RaceFood),maps:get(entity_id,player(Winner))),none=yonder_player:item_by_id(player(Loser),id(RaceFood)),
  %% Failed storage cannot publish moved rows. A fresh request after repair
  %% succeeds using the still-current parent and chosen inventory identity.
  {ok,Before}=fixture_pg:load_player(<<"a">>),fixture_pg:fault_player(<<"a">>),
  {error,_}=command(A,1,BasketId,FailureId),assert_parent(FailureId,maps:get(entity_id,player(A))),
  false=has_content(displayed(Tid,BasketId),FailureId),ok=fixture_pg:save_player(Before#{username=><<"a">>}),
  {ok,_}=command(A,1,BasketId,FailureId),assert_parent(FailureId,BasketId),
  %% Turning the parent closes old pose bindings. Reopening uses the current
  %% pose; trying to take an occupied parent itself remains forbidden.
  {error,_}=act(B,5,ground(Tid)),bound(A,{Tid,1,BasketId}),
  flush(),{ok,_}=act(B,1943,ground(Tid)),complete(B,fun()->ok end),0=other_done(b,1943),
  closed(A),closed(B),viewer_closed(a,BasketId),viewer_closed(b,BasketId),
  {error,_}=command(A,2,BasketId,id(First)),open(A,Target,BasketId),open(B,Target,BasketId),
  %% Taking the whole displayed basket closes both views. A different basket
  %% may occupy its old slot, but stale child IDs can never address that one.
  flush(),{ok,_}=act(B,1941,Target),complete(B,fun()->ok end),0=other_done(b,1941),
  closed(A),closed(B),viewer_closed(a,BasketId),viewer_closed(b,BasketId),
  assert_parent(BasketId,maps:get(entity_id,player(B))),assert_parent(id(First),BasketId),assert_parent(id(Chosen),BasketId),
  select(B,SpareId),{ok,_}=act(B,1940,ground(Tid)),complete(B,fun()->ok end),0=other_done(b,1940),
  NewTarget=target(load(Tid),SpareId),{12,1,0,0,Tid,SpareId}=NewTarget,
  {error,_}=act(A,6,Target),{error,_}=command(A,2,BasketId,id(First)),open(A,NewTarget,SpareId),bound(A,{Tid,1,SpareId}),
  %% Access changes close bindings, with neither another floor nor an armed
  %% host trap becoming reachable through a container's child identity.
  {error,_}=act(A,6,surface(id(Floor),0,id(FloorBasket))),{error,_}=act(A,6,surface(id(Trapped),0,id(TrapBasket))),
  open(A,surface(LockedRoot,0,LockedId),LockedId),flush(),{ok,_}=act(A,2,inv(KeyId)),
  closed(A),viewer_closed(a,LockedId),{error,_}=act(A,6,surface(LockedRoot,0,LockedId)),
  %% A dying displayed basket releases its live contents and closes its
  %% subscribed view. A destroyed host likewise closes even when the basket
  %% survives as a new ground root with the same identity.
  await(fun()->now_ms()>=DecayDue+2000 end),_=act(D,1,ground(DecayRoot)),
  await(fun()->not lists:any(fun(I)->id(I)=:=DecayId end,yonder_surface:items(load(DecayRoot))) end),
  closed(D),viewer_closed(d,DecayId),assert_deleted(DecayId),assert_parent(DecayFoodId,null),
  open(A,surface(DestroyId,0,SpillId),SpillId),select(B,MalletId),flush(),
  {ok,_}=act(B,400,ground(DestroyId)),complete(B,fun()->ok end),0=other_done(b,400),
  closed(A),viewer_closed(a,SpillId),assert_deleted(DestroyId),assert_parent(SpillId,null),assert_parent(id(SpillFood),SpillId),
  {error,_}=command(A,2,SpillId,id(SpillFood)),
  %% Death and walking out of reach invalidate only their own subscriptions.
  open(C,NewTarget,SpareId),dead=yonder_world:kill(<<"c">>),await(fun()->maps:get(pending_death,player(C),false) end),closed(C),
  open(A,NewTarget,SpareId),walk_until_closed(A,150),
  yonder_world:move(A,0.0,0,0),closed(A),
  %% Restart preserves every ownership chain, food remainder and sibling.
  %% Open bindings are transient and replaying the first Take remains harmless.
  [ok=yonder_world:leave(P)||P<-[A,B,C,D]],await(fun()->lists:all(fun(P)->yonder_router:public(P)=:=none end,[A,B,C,D]) end),
  stop(Sup),{ok,Reloaded}=yonder_sup:start_link(),put(surface_container_sup,Reloaded),
  {ok,A,_,_,_,_,_,_}=yonder_world:join(self(),<<"a">>),{ok,B,_,_,_,_,_,_}=yonder_world:join(SB,<<"b">>),closed(A),closed(B),
  assert_parent(BasketId,maps:get(entity_id,player(B))),assert_parent(id(Chosen),BasketId),assert_parent(FailureId,BasketId),
  close(Partial,yonder_item:weight(content(carried(B,BasketId),id(Chosen)))),assert_parent(SpareId,Tid),
  assert_parent(SmallSaltId,CellarId),assert_parent(id(Water),CupId),200000=yonder_fluids:volume(displayed(Tid,CupId)),
  assert_parent(id(Flowers),VaseId),assert_parent(VaseId,Tid),false=maps:get(lit,displayed(Tid,LampId)),
  true=maps:get(fuel_ms,displayed(Tid,LampId))>0,
  {ok,[{command_result,Wire,1,_}]}=gen_server:call(yonder_router:player(A),Command),assert_parent(id(Chosen),BasketId),
  io:format("PASS surface containers exact Open/row transfers, two viewers, seated gradual meal, filters/capacity/48-desc limit, sibling preservation, concurrent take, failed save, stale pose/slot/ownership, lock/floor/trap, decay/destruction/death/range closure, durable replay and restart~n")
 after exit(SB,kill),exit(SC,kill),exit(SD,kill),stop(get(surface_container_sup)),fixture_pg:close() end.
item(T)->yonder_item:new(fixture_pg:next_item_id(),T,80.0).
id(I)->maps:get(id,I).
now_ms()->erlang:system_time(millisecond).
food(T,Kg,Q)->(item(T))#{weight=>Kg,quality=>Q}.
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
inv(Id)->{6,0,0,0,Id}.
ground(Id)->{4,0,0,0,Id}.
contained(Id)->{9,0,0,0,Id}.
surface(Parent,Slot,Child)->{12,Slot,0,0,Parent,Child}.
target(I,Id)->[{Slot,_}]=[{S,C}||{S,C}<-maps:to_list(maps:get(surface_items,I)),id(C)=:=Id],surface(id(I),Slot,Id).
act(P,A,T)->yonder_world:context_act(P,A,T).
command(P,Op,Cid,Item)->gen_server:call(yonder_router:player(P),{container_command,P,Op,Cid,Item}).
select(P,Id)->{ok,Slot}=yonder_player:item_index(player(P),Id),{ok,_}=yonder_world:select_item(P,Slot),ok.
menu(P,T)->{ok,[{context_menu,8,As}]}=yonder_world:context_query(P,8,T),true=lists:keymember(6,1,As).
open(P,T,Cid)->{ok,Ms}=act(P,6,T),{container,Cid,_,_}=lists:keyfind(container,1,Ms),ok.
bound(P,Binding)->Binding=maps:get(open_surface,player(P)),{_,_,Cid}=Binding,Cid=maps:get(open_container,player(P)),ok.
closed(P)->none=maps:get(open_container,player(P),none),none=maps:get(open_surface,player(P),none),ok.
walk_until_closed(P,0)->error({range_close_timeout,maps:with([x,y,rest,locomotion,busy,condition,open_container,open_surface],player(P))});
walk_until_closed(P,N)->case maps:get(open_container,player(P),none) of
    none->ok;
    _->yonder_world:move(P,0.0,1,0),timer:sleep(50),walk_until_closed(P,N-1) end.
work(P,A,T)->flush(),{ok,_}=act(P,A,T),complete(P,fun()->ok end),0=done(A),ok.
carried(P,Id)->{ok,I}=yonder_player:item_by_id(player(P),Id),I.
displayed(Tid,Id)->[I]=[I||I<-yonder_surface:items(load(Tid)),id(I)=:=Id],I.
content(C,Id)->{ok,I}=yonder_item:content_by_id(C,Id),I.
has_content(C,Id)->yonder_item:content_by_id(C,Id)=/=none.
row_ids(Cid,Parent,Ids)->Ids=[id(I)||I<-yonder_item:contents(displayed(Parent,Cid))],ok.
viewer_rows(Label,Cid,Ids)->receive
 {Label,{push,{container,Cid,_,Rows}}}->case [id(I)||I<-Rows] of Ids->ok;_->viewer_rows(Label,Cid,Ids) end
 after 1500->error({missing_rows,Label,Cid,Ids}) end.
viewer_closed(a,Cid)->receive {push,{container_closed,Cid}}->ok after 1500->error({missing_close,a,Cid}) end;
viewer_closed(Label,Cid)->receive {Label,{push,{container_closed,Cid}}}->ok after 1500->error({missing_close,Label,Cid}) end.
no_closed(Cid)->receive {push,{container_closed,Cid}}->error(unexpected_close);{b,{push,{container_closed,Cid}}}->error(unexpected_close) after 0->ok end.
descendants(I)->lists:sum([1+descendants(C)||C<-yonder_lock:children(I)]).
hunger(P)->maps:get(hunger,maps:get(condition,player(P))).
load(Id)->load(Id,5).
load(Id,N)->case fixture_pg:load_world() of {_,_,Items}->maps:get(Id,Items);
 {rollback,{badmatch,{error,revision_conflict}}} when N>0->timer:sleep(20),load(Id,N-1) end.
assert_parent(Id,Parent)->{C,W}=get(fixture_pg),{ok,#{container_id:=Parent,deleted:=false}}=yonder_pg:execute(C,{get_entity,W,Id}),ok.
assert_deleted(Id)->{C,W}=get(fixture_pg),{ok,#{deleted:=true}}=yonder_pg:execute(C,{get_entity,W,Id}),ok.
close(A,B) when abs(A-B)<1.0e-6->ok;close(A,B)->error({different,A,B}).
pending(P)->maps:get(pending,gen_server:call(yonder_router:player(P),commit_status)).
player(Id)->S=sys:get_state(yonder_router:player(Id),1000),
 [P]=[P||M<-tuple_to_list(S),is_map(M),{ok,P}<-[maps:find(Id,M)],is_map(P),maps:is_key(inventory,P)],P.
complete(Id,F)->Seq=maps:get(action_seq,player(Id)),sys:replace_state(yonder_router:player(Id),fun(S)->F(),{noreply,N}=yonder_world:handle_info({action_complete,Id,Seq},S),N end),ok.
done(A)->receive {push,{action_done,A,Status}}->Status after 10000->error({completion_timeout,A}) end.
other_done(Label,A)->receive {Label,{push,{action_done,A,Status}}}->Status after 10000->error({completion_timeout,Label,A}) end.
flush()->receive {push,_}->flush();{b,{push,_}}->flush();{c,{push,_}}->flush() after 0->ok end.
sink(P,Label)->receive M->P!{Label,M},sink(P,Label) end.
await(F)->await(F,700).
await(_,0)->error(await_timeout);
await(F,N)->case F() of true->ok;_->timer:sleep(10),await(F,N-1) end.
stop(Sup)->unlink(Sup),Ref=monitor(process,Sup),exit(Sup,shutdown),receive {'DOWN',Ref,process,Sup,_}->ok after 5000->error(shutdown_timeout) end.

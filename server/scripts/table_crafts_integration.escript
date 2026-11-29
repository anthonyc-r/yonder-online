#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory])->
 Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
 [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
 {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
 {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
 ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
 File=filename:join(Directory,"table-crafts.ymap"),Corners=maps:from_list([{{X,Y},{40,grass,20}}||X<-lists:seq(0,32),Y<-lists:seq(0,32)]),
 ok=yonder_map:save(File,#{width=>32,height=>32,spawn=>{10.5,10.5,0.0},corners=>Corners}),ok=fixture_pg:prepare(File),
 Knife=item(crafting_knife),Needle=item(sewing_needle),Stick=kg(stick,0.1),Reeds=kg(reeds,0.2),Fibre=kg(fibre,0.03),
 Clay=kg(clay,0.55),Cloth=(kg(garment_cloth,0.08))#{dye=>1},Thread=kg(thread,0.005),
 Bread=kg(bread,0.22),Berries=(kg(blackberry,0.11))#{quality=>20.0,damage=>42,decay_state=>{42,42.25}},
 Bread2=kg(bread,0.20),Mushroom=(kg(cooked_mushroom,0.1))#{quality=>40.0,damage=>17,decay_state=>{17,17.25}},
 Onion=kg(onion,0.05),Herbs=kg(culinary_herbs,0.01),Metal=yonder_metal:stamp((kg(metal,0.5))#{material=>copper},1200.0,erlang:system_time(millisecond)),
 Salt=kg(salt,0.4),TooMuchSalt=kg(salt,0.2),Food=kg(cooked_meat,0.2),BadCargo=kg(rock,0.1),
 Pitcher=(item(clay_pitcher))#{contents=>[kg(water,1.0)]},Pid=maps:get(id,Pitcher),
 Table=at(item(trestle_table)),Tid=maps:get(id,Table),Chair=at(item(chair)),ChairId=maps:get(id,Chair),Anvil=at(item(small_anvil)),Aid=maps:get(id,Anvil),
 [ok=fixture_pg:save_ground_item(I)||I<-[Table,Chair,Anvil]],
 P=yonder_player:new(<<"maker">>,{10.5,10.5}),
 Ingredients=[Knife,Needle,Stick,Reeds,Fibre,Clay,Cloth,Thread,Bread,Berries,Bread2,Mushroom,Onion,Herbs,Metal,Salt,TooMuchSalt,Food,BadCargo,Pitcher],
 ok=fixture_pg:seed_player(P#{inventory=>Ingredients,selected=>0,skills=>maps:map(fun(_,_) ->100.0 end,maps:get(skills,P))}),
 {ok,Sup}=yonder_sup:start_link(),put(table_crafts_sup,Sup),
 try
  {ok,A,_,_,_,_,_,_}=yonder_world:join(self(),<<"maker">>),
  %% Cancellation preserves the ingredient and invalidates the old timer.
  select(A,maps:get(id,Knife)),begin_action(A,2000,inv(maps:get(id,Stick))),
  Seq=maps:get(action_seq,player(A)),{ok,Stopped}=act(A,0,inv(maps:get(id,Stick))),
  true=lists:member({action_done,2000,1},Stopped),yonder_router:player(A)!{action_complete,A,Seq},timer:sleep(20),
  []=of_type(A,wooden_spoon),close(0.1,mass(A,maps:get(id,Stick))),
  %% This representative recipe runs through its real fifteen-second timer.
  begin_action(A,2000,inv(maps:get(id,Stick))),0=done(2000),Spoon=one(A,wooden_spoon),
  close(0.025,yonder_item:weight(Spoon)),close(0.075,mass(A,maps:get(id,Stick))),
  craft(A,2001,maps:get(id,Knife),inv(maps:get(id,Reeds))),Basket=one(A,reed_table_basket),BasketId=maps:get(id,Basket),close(0.23,yonder_item:weight(Basket)),
  craft(A,2002,hand,inv(maps:get(id,Clay))),Cellar=one(A,clay_salt_cellar),CellarId=maps:get(id,Cellar),close(0.25,yonder_item:weight(Cellar)),
  craft(A,2003,hand,inv(maps:get(id,Clay))),Mug=one(A,ceramic_mug),MugId=maps:get(id,Mug),close(0.30,yonder_item:weight(Mug)),
  craft(A,2004,maps:get(id,Needle),inv(maps:get(id,Cloth))),Napkin=one(A,folded_napkin),NapkinId=maps:get(id,Napkin),
  close(0.085,yonder_item:weight(Napkin)),1=maps:get(dye,Napkin),
  %% A failed fresh-food craft consumes only 10% and preserves the remaining
  %% ingredient's exact age. A duplicated completion creates no extra debit.
  select(A,maps:get(id,Knife)),begin_action(A,2005,inv(maps:get(id,Bread))),FailSeq=maps:get(action_seq,player(A)),
  complete(A,fun()->seed(failure) end),0=done(2005),[]=of_type(A,berry_bread),
  close(0.2,mass(A,maps:get(id,Bread))),close(0.1,mass(A,maps:get(id,Berries))),
  {42,42.25}=maps:get(decay_state,carried(A,maps:get(id,Berries))),
  yonder_router:player(A)!{action_complete,A,FailSeq},timer:sleep(20),close(0.1,mass(A,maps:get(id,Berries))),
  craft(A,2005,maps:get(id,Knife),inv(maps:get(id,Bread))),BerryBread=one(A,berry_bread),BerryId=maps:get(id,BerryBread),
  close(0.3,yonder_item:weight(BerryBread)),true=maps:get(quality,BerryBread)=<20.0,true=age(BerryBread)>=42.25,
  craft(A,2006,maps:get(id,Knife),inv(maps:get(id,Bread2))),MushroomBread=one(A,mushroom_bread),MushroomId=maps:get(id,MushroomBread),
  close(0.36,yonder_item:weight(MushroomBread)),true=maps:get(quality,MushroomBread)=<40.0,true=age(MushroomBread)>=17.25,
  craft(A,2007,maps:get(id,Metal),ground(Aid)),Tankard=one(A,metal_tankard),TankardId=maps:get(id,Tankard),
  copper=yonder_item:material(Tankard),close(0.342,yonder_item:weight(Tankard)),close(0.158,mass(A,maps:get(id,Metal))),
  %% Dry table containers use ordinary drag storage and keep exact child IDs.
  open(A,BasketId),store(A,BasketId,maps:get(id,Food)),{error,_}=store_result(A,BasketId,maps:get(id,BadCargo)),
  open(A,CellarId),store(A,CellarId,maps:get(id,Salt)),{error,_}=store_result(A,CellarId,maps:get(id,TooMuchSalt)),
  [{FoodChild,_}]=[{maps:get(id,I),maps:get(type,I)}||I<-yonder_item:contents(carried(A,BasketId))],true=FoodChild=:=maps:get(id,Food),
  Props=[Spoon,Basket,Cellar,Mug,Napkin,BerryBread,MushroomBread,Tankard],
  [place(A,Tid,maps:get(id,I))||I<-Props],8=length(yonder_surface:items(load(Tid))),
  [assert_parent(maps:get(id,I),Tid)||I<-Props],assert_parent(maps:get(id,Food),BasketId),assert_parent(maps:get(id,Salt),CellarId),
  %% Fill both new vessels from one finite carried pitcher while sitting.
  work(A,1930,ground(ChairId)),select(A,Pid),work(A,1947,surface(Tid,MugId)),work(A,1947,surface(Tid,TankardId)),
  sitting=yonder_rest:mode(player(A)),350000=volume(Tid,MugId),500000=volume(Tid,TankardId),150000=yonder_fluids:volume(carried(A,Pid)),
  [MugWater]=yonder_item:contents(child(load(Tid),MugId)),MWid=maps:get(id,MugWater),assert_parent(MWid,MugId),
  [TankWater]=yonder_item:contents(child(load(Tid),TankardId)),TWid=maps:get(id,TankWater),assert_parent(TWid,TankardId),
  ok=yonder_world:set_condition(<<"maker">>,thirst,80.0),flush(),{ok,_}=act(A,1946,surface(Tid,MugId)),
  await(fun()->volume(Tid,MugId)<350000 end),sitting=yonder_rest:mode(player(A)),
  {ok,_}=act(A,0,ground(Tid)),1=done(1946),RemainingWater=volume(Tid,MugId),true=RemainingWater>0,
  assert_parent(MWid,MugId),500000=volume(Tid,TankardId),150000=yonder_fluids:volume(carried(A,Pid)),
  %% New prepared food uses normal progressive nutrition and cancellation.
  work(A,1930,ground(ChairId)),ok=yonder_world:set_condition(<<"maker">>,hunger,80.0),flush(),
  {ok,_}=act(A,1945,surface(Tid,BerryId)),await(fun()->yonder_item:weight(child(load(Tid),BerryId))<0.3 end),
  sitting=yonder_rest:mode(player(A)),{ok,_}=act(A,0,ground(Tid)),1=done(1945),
  LeftBread=yonder_item:weight(child(load(Tid),BerryId)),true=LeftBread>0,
  true=maps:get(hunger,maps:get(condition,player(A)))<80.0,
  %% Take each dry vessel before opening it; its contents remain ordinary
  %% container rows, including after moving the host back into inventory.
  fast(A,1941,surface(Tid,BasketId)),open(A,BasketId),container_message(BasketId,maps:get(id,Food)),
  fast(A,1941,surface(Tid,CellarId)),open(A,CellarId),container_message(CellarId,maps:get(id,Salt)),
  assert_parent(BasketId,A),assert_parent(CellarId,A),assert_parent(maps:get(id,Food),BasketId),assert_parent(maps:get(id,Salt),CellarId),
  Identities=lists:sort([maps:get(id,I)||I<-Props]),
  ok=yonder_world:leave(A),await(fun()->yonder_router:public(A)=:=none end),stop(Sup),
  {ok,Reloaded}=yonder_sup:start_link(),put(table_crafts_sup,Reloaded),{ok,A,_,_,_,_,_,_}=yonder_world:join(self(),<<"maker">>),
  SavedTable=load(Tid),Identities=lists:sort([BasketId,CellarId|[maps:get(id,I)||I<-yonder_surface:items(SavedTable)]]),
  RemainingWater=yonder_fluids:volume(child(SavedTable,MugId)),500000=yonder_fluids:volume(child(SavedTable,TankardId)),
  close(LeftBread,yonder_item:weight(child(SavedTable,BerryId))),close(0.36,yonder_item:weight(child(SavedTable,MushroomId))),
  1=maps:get(dye,child(SavedTable,NapkinId)),copper=yonder_item:material(child(SavedTable,TankardId)),
  assert_parent(MWid,MugId),assert_parent(TWid,TankardId),assert_parent(maps:get(id,Food),BasketId),assert_parent(maps:get(id,Salt),CellarId),
  open(A,BasketId),container_message(BasketId,maps:get(id,Food)),open(A,CellarId),container_message(CellarId,maps:get(id,Salt)),
  io:format("PASS table crafts all eight live recipes, real craft timer, cancellation and failed food portions, age and quality, density/dye/mass, dry storage, table placement, seated finite pouring/drinking/eating, exact child IDs, take/open and restart~n")
 after stop(get(table_crafts_sup)),fixture_pg:close() end.
item(T)->(yonder_item:new(fixture_pg:next_item_id(),T,80.0))#{last_decay_ms=>erlang:system_time(millisecond)+600000}.
kg(T,Kg)->(item(T))#{weight=>Kg}.
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
inv(Id)->{6,0,0,0,Id}.
ground(Id)->{4,0,0,0,Id}.
surface(Tid,Id)->[{Slot,_}]=[{S,C}||{S,C}<-maps:to_list(maps:get(surface_items,load(Tid))),maps:get(id,C)=:=Id],{12,Slot,0,0,Tid,Id}.
act(P,A,T)->yonder_world:context_act(P,A,T).
select(P,hand)->{ok,_}=yonder_world:select_item(P,255),ok;
select(P,Id)->{ok,Slot}=yonder_player:item_index(player(P),Id),{ok,_}=yonder_world:select_item(P,Slot),ok.
begin_action(P,A,T)->flush(),sys:replace_state(yonder_router:player(P),fun(S)->seed(success),S end),
 {ok,Ms}=act(P,A,T),{action_started,A,Duration,_}=lists:keyfind(action_started,1,Ms),true=Duration>0,ok.
craft(P,A,Tool,T)->select(P,Tool),begin_action(P,A,T),complete(P,fun()->seed(success) end),0=done(A),ok.
fast(P,A,T)->begin_action(P,A,T),complete(P,fun()->ok end),0=done(A),ok.
work(P,A,T)->flush(),{ok,_}=act(P,A,T),0=done(A),ok.
place(P,Tid,Id)->select(P,Id),fast(P,1940,ground(Tid)),assert_parent(Id,Tid).
open(P,Id)->flush(),{ok,Messages}=act(P,6,inv(Id)),[self()!{push,M}||M<-Messages],ok.
store(P,C,I)->{ok,_}=store_result(P,C,I),ok.
store_result(P,C,I)->gen_server:call(yonder_router:player(P),{container_command,P,1,C,I}).
container_message(Cid,Iid)->receive {push,{container,Cid,_,Rows}}->true=lists:any(fun(I)->maps:get(id,I)=:=Iid end,Rows) after 1000->error(missing_container_contents) end.
of_type(P,T)->[I||I<-maps:get(inventory,player(P)),maps:get(type,I)=:=T].
one(P,T)->[I]=of_type(P,T),I.
carried(P,Id)->{ok,I}=yonder_player:item_by_id(player(P),Id),I.
mass(P,Id)->yonder_item:weight(carried(P,Id)).
age(I)->case maps:get(decay_state,I,none) of {_,V}->V;_->float(yonder_item:damage(I)) end.
child(I,Id)->[C]=[C||C<-yonder_surface:items(I),maps:get(id,C)=:=Id],C.
volume(Tid,Id)->yonder_fluids:volume(child(load(Tid),Id)).
seed(Outcome)->{value,Seed}=lists:search(fun(N)->rand:seed(exsplus,{N,2,3}),R=rand:uniform(),case Outcome of success->R<0.001;failure->R>0.999 end end,lists:seq(1,10000)),rand:seed(exsplus,{Seed,2,3}),ok.
load(Id)->load(Id,5).
load(Id,N)->case fixture_pg:load_world() of {_,_,Items}->maps:get(Id,Items);
 {rollback,{badmatch,{error,revision_conflict}}} when N>0->timer:sleep(20),load(Id,N-1) end.
assert_parent(Id,Parent)->{C,W}=get(fixture_pg),{ok,#{container_id:=Parent}}=yonder_pg:execute(C,{get_entity,W,Id}),ok.
close(A,B)->true=abs(A-B)<1.0e-6,ok.
player(Id)->S=sys:get_state(yonder_router:player(Id),1000),[P]=[P||M<-tuple_to_list(S),is_map(M),{ok,P}<-[maps:find(Id,M)],is_map(P),maps:is_key(inventory,P)],P.
complete(Id,F)->Seq=maps:get(action_seq,player(Id)),sys:replace_state(yonder_router:player(Id),fun(S)->F(),{noreply,N}=yonder_world:handle_info({action_complete,Id,Seq},S),N end),ok.
done(A)->receive {push,{action_done,A,Status}}->Status after 25000->error({completion_timeout,A}) end.
flush()->receive {push,_}->flush() after 0->ok end.
await(F)->await(F,700).
await(_,0)->error(await_timeout);
await(F,N)->case F() of true->ok;_->timer:sleep(10),await(F,N-1) end.
stop(Sup)->unlink(Sup),Ref=monitor(process,Sup),exit(Sup,shutdown),receive {'DOWN',Ref,process,Sup,_}->ok after 5000->error(shutdown_timeout) end.

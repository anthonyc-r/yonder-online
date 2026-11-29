#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory])->
 Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
 [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
 {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
 {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
 ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
 File=filename:join(Directory,"furniture-repair.ymap"),Corners=maps:from_list([{{X,Y},{40,grass,20}}||X<-lists:seq(0,32),Y<-lists:seq(0,32)]),
 ok=yonder_map:save(File,#{width=>32,height=>32,spawn=>{10.5,10.5,0.0},corners=>Corners}),ok=fixture_pg:prepare(File),
 Now=erlang:system_time(millisecond),Mallet=(item(mallet))#{quality=>100.0},Mid=maps:get(id,Mallet),Other=item(mallet),Oid=maps:get(id,Other),
 Knife=(item(crafting_knife))#{damage=>3},Kid=maps:get(id,Knife),
 Lock=item(lock),LockId=maps:get(id,Lock),Key=(item(key))#{lock_id=>LockId},
 Bench=damaged(town_bench,2),Bid=maps:get(id,Bench),Bed=damaged(bed,1),BedId=maps:get(id,Bed),
 Chair=at(item(chair)),ChairId=maps:get(id,Chair),Cup=(item(wooden_cup))#{contents=>[(item(water))#{weight=>0.2}]},
 CupId=maps:get(id,Cup),[Water]=yonder_item:contents(Cup),WaterId=maps:get(id,Water),
 Lamp=(item(clay_lamp))#{fuel_ms=>60000,lit=>true,heat_tick=>Now,temperature=>20.0},LampId=maps:get(id,Lamp),
 Rock=item(rock),RockId=maps:get(id,Rock),Crate=(damaged(storage_crate,1))#{surface_items=>#{1=>Cup,2=>Lamp},contents=>[Rock],yaw=>1.2},Cid=maps:get(id,Crate),
 Frame=(item(pressed_flower_frame))#{floral=>#{colour=>{0.9,0.4,0.2},species=>daisy}},FrameId=maps:get(id,Frame),
 Table=(damaged(table,1))#{surface_items=>#{1=>Frame}},Tid=maps:get(id,Table),Removed=damaged(stool,1),Rid=maps:get(id,Removed),
 Fault=damaged(chair,1),Fid=maps:get(id,Fault),Changed=damaged(carved_chest,1),ChangedId=maps:get(id,Changed),
 Locked=(damaged(carved_chest,1))#{fitted_lock=>item(lock)},
 Trap=(item(trap_thorn_lash))#{trap=>#{state=>armed,expires=>Now+120000}},Trapped=(damaged(carved_chest,1))#{fitted_trap=>Trap},
 Far=(damaged(chair,1))#{tile_x=>15},Floor=(damaged(chair,1))#{mine_cell=>2},Fixed=(damaged(chair,1))#{fixed=>true},
 Dead=damaged(chair,100),Wrong=damaged(stone_plinth,1),
 [ok=fixture_pg:save_ground_item(I)||I<-[Bench,Bed,Chair,Crate,Table,Removed,Fault,Changed,Locked,Trapped,Far,Floor,Fixed,Dead,Wrong]],
 P0=yonder_player:new(<<"a">>,{10.5,10.5}),
 ok=fixture_pg:seed_player(P0#{inventory=>[Mallet,Other,Knife],selected=>0,skills=>(maps:get(skills,P0))#{carpentry=>100.0,construction=>100.0,repair=>90.0}}),
 ok=fixture_pg:seed_player((yonder_player:new(<<"b">>,{10.5,10.5}))#{inventory=>[Lock,Key],selected=>0}),
 {ok,Sup}=yonder_sup:start_link(),put(repair_sup,Sup),Parent=self(),SB=spawn(fun()->sink(Parent) end),
 try
  {ok,A,_,_,_,_,_,_}=yonder_world:join(self(),<<"a">>),{ok,B,_,_,_,_,_,_}=yonder_world:join(SB,<<"b">>),
  %% One continuous bar spans both saved increments and finishes once.
  %% Starting work stands its actor but preserves a different seated occupant.
  {ok,_}=act(A,1930,ground(ChairId)),0=done(1930),
  {ok,_}=act(B,1930,ground(Bid)),await(fun()->yonder_rest:mode(player(B))=:=sitting end),
  Seat=maps:get(rest,player(B)),menu(A,Bid),begin_repair(A,Bid),standing=yonder_rest:mode(player(A)),
  RepairSeq=maps:get(action_seq,player(A)),
  await(fun()->yonder_item:damage(load(Bid))=:=1 end),
  RepairSeq=maps:get(action_seq,player(A)),#{repair:=_}=maps:get(busy,player(A)),
  receive {push,{action_done,1402,_}}->error(early_repair_completion);
          {push,{action_started,1402,_,_}}->error(repair_bar_restarted) after 0->ok end,
  0=done(1402),await(fun()->maps:get(busy,player(A))=:=none end),
  0=yonder_item:damage(load(Bid)),BenchQuality=maps:get(quality,load(Bid)),
  true=BenchQuality>79.94 andalso BenchQuality<79.95,
  2=tool_damage(A,Mid),Seat=maps:get(rest,player(B)),sitting=yonder_rest:mode(player(B)),
  {ok,[{context_menu,7,NoRepair}]}=yonder_world:context_query(A,7,ground(Bid)),false=lists:keymember(1402,1,NoRepair),
  %% Duplicate old timer delivery cannot trigger another repair or wear.
  Seq=maps:get(action_seq,player(A)),yonder_router:player(A)!{action_complete,A,Seq},timer:sleep(30),2=tool_damage(A,Mid),
  {ok,_}=act(B,1932,ground(Bid)),{ok,_}=act(B,1931,ground(BedId)),await(fun()->yonder_rest:mode(player(B))=:=sleeping end),
  Sleep=maps:get(rest,player(B)),begin_repair(A,BedId),complete(A,fun seed_adverse_roll/0),0=done(1402),
  0=yonder_item:damage(load(BedId)),Sleep=maps:get(rest,player(B)),sleeping=yonder_rest:mode(player(B)),
  {ok,_}=act(B,1932,ground(BedId)),
  %% A settled ground root retains yaw, cargo, displayed vessels and fuel.
  begin_repair(A,Cid),complete(A,fun seed/0),0=done(1402),SavedCrate=load(Cid),
  0=yonder_item:damage(SavedCrate),close(1.2,maps:get(yaw,SavedCrate)),
  [SavedCup,SavedLamp]=yonder_surface:items(SavedCrate),200000=yonder_fluids:volume(SavedCup),
  true=maps:get(id,SavedLamp)=:=LampId,Fuel=maps:get(fuel_ms,SavedLamp),true=Fuel>0 andalso Fuel<60000,
  assert_parent(CupId,Cid),assert_parent(WaterId,CupId),assert_parent(LampId,Cid),assert_parent(RockId,Cid),
  true=maps:get(identity,SavedCrate)=:=maps:get(identity,Crate),
  %% Cancel and a changed activated identity spend no tool durability.
  BeforeTool=tool_damage(A,Mid),begin_repair(A,Tid),{ok,Stopped}=act(A,0,ground(Tid)),
  true=lists:member({action_done,1402,1},Stopped),complete(A,fun()->ok end),timer:sleep(30),
  1=yonder_item:damage(load(Tid)),BeforeTool=tool_damage(A,Mid),
  begin_repair(A,Tid),select(A,Oid),complete(A,fun()->ok end),1=done(1402),
  1=yonder_item:damage(load(Tid)),BeforeTool=tool_damage(A,Mid),0=tool_damage(A,Oid),select(A,Mid),
  %% Locked, trapped, remote, other-floor, fixed and destroyed targets reject.
  [begin {error,_}=act(A,1402,ground(maps:get(id,I))) end||I<-[Locked,Trapped,Far,Floor,Fixed,Dead,Wrong]],
  %% A newly fitted lock revokes permission during the pending repair.
  begin_repair(A,ChangedId),{ok,_}=act(B,1250,ground(ChangedId)),
  await(fun()->maps:is_key(fitted_lock,load(ChangedId)) end),
  complete(A,fun()->ok end),1=done(1402),1=yonder_item:damage(load(ChangedId)),BeforeTool=tool_damage(A,Mid),
  assert_parent(LockId,ChangedId),
  %% Moving the exact target into another inventory invalidates completion.
  begin_repair(A,Rid),{ok,_}=act(B,5,ground(Rid)),complete(A,fun()->ok end),1=done(1402),
  {ok,Taken}=yonder_player:item_by_id(player(B),Rid),1=yonder_item:damage(Taken),BeforeTool=tool_damage(A,Mid),
  %% A failed database write applies neither repaired damage nor tool wear.
  begin_repair(A,Fid),{ok,BeforePlayer}=fixture_pg:load_player(<<"a">>),
  complete(A,fun()->seed(),fixture_pg:fault_player(<<"a">>) end),1=done(1402),
  1=yonder_item:damage(load(Fid)),BeforeTool=tool_damage(A,Mid),
  ok=fixture_pg:save_player(BeforePlayer#{username=><<"a">>}),
  begin_repair(A,Fid),complete(A,fun seed/0),0=done(1402),0=yonder_item:damage(load(Fid)),
  await(fun()->maps:get(busy,player(A))=:=none end),true=tool_damage(A,Mid)=:=BeforeTool+1,
  begin_repair(A,Tid),complete(A,fun seed/0),0=done(1402),0=yonder_item:damage(load(Tid)),
  [KeptFrame]=yonder_surface:items(load(Tid)),true=maps:get(floral,KeptFrame)=:=maps:get(floral,Frame),
  assert_parent(FrameId,Tid),FinalTool=tool_damage(A,Mid),true=FinalTool=:=BeforeTool+2,
  %% Inventory repairs always progress, even with a roll that previously failed.
  %% One request completes all three steps and then stops automatically.
  flush(),{ok,_}=act(A,1402,{6,0,0,0,Kid}),
  SkillBefore=maps:get(repair,maps:get(skills,player(A))),
  SmithBefore=maps:get(blacksmithing,maps:get(skills,player(A))),
  [begin
   complete(A,fun seed_adverse_roll/0),await(fun()->tool_damage(A,Kid)=:=Damage end),
   case Damage of
    0->0=done(1402),none=maps:get(busy,player(A));
    _->#{action_id:=1402}=maps:get(busy,player(A)),
       receive {push,{action_done,1402,_}}->error(early_repair_completion);
               {push,{action_started,1402,_,_}}->error(repair_bar_restarted) after 0->ok end
   end
  end||Damage<-[2,1,0]],
  true=maps:get(repair,maps:get(skills,player(A)))>SkillBefore,
  SmithBefore=maps:get(blacksmithing,maps:get(skills,player(A))),
  {ok,FixedKnife}=yonder_player:item_by_id(player(A),Kid),
  true=maps:get(quality,FixedKnife)<maps:get(quality,Knife),FinalTool=tool_damage(A,Mid),
  %% Full restart preserves repairs, names, owned children and finite fuel.
  ok=yonder_world:leave(A),ok=yonder_world:leave(B),await(fun()->yonder_router:public(A)=:=none andalso yonder_router:public(B)=:=none end),
  stop(Sup),{ok,Reloaded}=yonder_sup:start_link(),put(repair_sup,Reloaded),
  {ok,A,_,_,_,_,_,_}=yonder_world:join(self(),<<"a">>),FinalTool=tool_damage(A,Mid),
  {ok,ReloadedKnife}=yonder_player:item_by_id(player(A),Kid),
  0=yonder_item:damage(ReloadedKnife),close(maps:get(quality,FixedKnife),maps:get(quality,ReloadedKnife)),
  0=yonder_item:damage(load(Bid)),0=yonder_item:damage(load(BedId)),0=yonder_item:damage(load(Fid)),
  ReloadedCrate=load(Cid),close(1.2,maps:get(yaw,ReloadedCrate)),
  true=maps:get(identity,ReloadedCrate)=:=maps:get(identity,Crate),
  [ReloadedCup,ReloadedLamp]=yonder_surface:items(ReloadedCrate),200000=yonder_fluids:volume(ReloadedCup),
  true=maps:get(fuel_ms,ReloadedLamp)=<Fuel,
  assert_parent(CupId,Cid),assert_parent(WaterId,CupId),assert_parent(LampId,Cid),assert_parent(RockId,Cid),
  0=yonder_item:damage(load(Tid)),assert_parent(FrameId,Tid),
  [ReloadedFrame]=yonder_surface:items(load(Tid)),true=maps:get(floral,ReloadedFrame)=:=maps:get(floral,Frame),
  io:format("PASS furniture repair one continuous timer with saved progress, guaranteed inventory and ground repairs, actor stand, occupied bench/bed, tool wear and quality, yaw/cargo/props/water/fuel, cancellation, changed tool, access restrictions and revoked lock, source removal, failed save, duplicate completion and restart~n")
 after exit(SB,kill),stop(get(repair_sup)),fixture_pg:close() end.
item(T)->(yonder_item:new(fixture_pg:next_item_id(),T,80.0))#{last_decay_ms=>erlang:system_time(millisecond)+600000}.
damaged(T,D)->(at(item(T)))#{damage=>D,identity=>#{name=><<"Kept furniture">>}}.
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
ground(Id)->{4,0,0,0,Id}.
act(P,A,T)->yonder_world:context_act(P,A,T).
select(P,Id)->{ok,Slot}=yonder_player:item_index(player(P),Id),{ok,_}=yonder_world:select_item(P,Slot),ok.
menu(P,Id)->{ok,[{context_menu,7,As}]}=yonder_world:context_query(P,7,ground(Id)),true=lists:keymember(1402,1,As).
begin_repair(P,Id)->flush(),sys:replace_state(yonder_router:player(P),fun(S)->seed(),S end),
 {ok,Ms}=act(P,1402,ground(Id)),{action_started,1402,Duration,_}=lists:keyfind(action_started,1,Ms),
 #{repair:=#{total_ms:=Duration}}=maps:get(busy,player(P)),true=Duration>0,ok.
seed()->rand:seed(exsss,{1,2,3}),ok.
%% The first roll exceeds the maximum 95% success chance.
seed_adverse_roll()->rand:seed(exsss,{6,2,3}),ok.
tool_damage(P,Id)->{ok,I}=yonder_player:item_by_id(player(P),Id),yonder_item:damage(I).
load(Id)->load(Id,5).
load(Id,N)->case fixture_pg:load_world() of {_,_,Items}->maps:get(Id,Items);
 {rollback,{badmatch,{error,revision_conflict}}} when N>0->timer:sleep(20),load(Id,N-1) end.
assert_parent(Id,Parent)->{C,W}=get(fixture_pg),{ok,#{container_id:=Parent}}=yonder_pg:execute(C,{get_entity,W,Id}),ok.
close(A,B)->true=abs(A-B)<1.0e-6,ok.
player(Id)->S=sys:get_state(yonder_router:player(Id),1000),
 [P]=[P||M<-tuple_to_list(S),is_map(M),{ok,P}<-[maps:find(Id,M)],is_map(P),maps:is_key(inventory,P)],P.
complete(Id,F)->Seq=maps:get(action_seq,player(Id)),sys:replace_state(yonder_router:player(Id),fun(S)->
 F(),Now=erlang:monotonic_time(millisecond),
 Ready=list_to_tuple([case V of M when is_map(M)->case maps:find(Id,M) of
  {ok,#{busy:=#{repair:=R,ref:=Ref}=Busy}=P}->erlang:cancel_timer(Ref),M#{Id=>P#{busy=>Busy#{repair=>R#{due=>Now}}}};
  _->M end;_->V end||V<-tuple_to_list(S)]),
 {noreply,N}=yonder_world:handle_info({action_complete,Id,Seq},Ready),N end),ok.
done(A)->receive {push,{action_done,A,Status}}->Status after 15000->error({completion_timeout,A}) end.
flush()->receive {push,_}->flush();{b,{push,_}}->flush() after 0->ok end.
sink(P)->receive M->P!{b,M},sink(P) end.
await(F)->await(F,1000).
await(_,0)->error(await_timeout);
await(F,N)->case F() of true->ok;_->timer:sleep(10),await(F,N-1) end.
stop(Sup)->unlink(Sup),Ref=monitor(process,Sup),exit(Sup,shutdown),receive {'DOWN',Ref,process,Sup,_}->ok after 5000->error(shutdown_timeout) end.

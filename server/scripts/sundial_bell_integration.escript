#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory])->
 Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
 [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
 {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
 {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
 ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
 File=filename:join(Directory,"sundial-bell.ymap"),
 Corners=maps:from_list([{{X,Y},{40,grass,20}}||X<-lists:seq(0,32),Y<-lists:seq(0,32)]),
 ok=yonder_map:save(File,#{width=>32,height=>32,spawn=>{10.5,10.5,0.0},corners=>Corners}),ok=fixture_pg:prepare(File),
 Carried=item(metal_bell),Cid=id(Carried),ToPlace=item(metal_bell),Sid=id(ToPlace),Fault=item(metal_bell),Fid=id(Fault),
 Cup=(item(wooden_cup))#{contents=>[(item(water))#{weight=>0.2}]},CupId=id(Cup),
 Table=(at(item(table)))#{surface_items=>#{0=>Cup}},Tid=id(Table),
 Chair=at(item(chair)),ChairId=id(Chair),Bed=at(item(bed)),BedId=id(Bed),
 Ground=at(item(metal_bell)),Gid=id(Ground),Pending=at(item(metal_bell)),Pid=id(Pending),
 Cancel=at(item(metal_bell)),Xid=id(Cancel),Removed=at(item(metal_bell)),Rid=id(Removed),
 Replay=at(item(metal_bell)),Did=id(Replay),Competing=at(item(metal_bell)),Mid=id(Competing),
 Dial=at(item(sundial)),DialId=id(Dial),TakenDial=at(item(sundial)),TakenId=id(TakenDial),
 FloorDial=(at(item(sundial)))#{mine_cell=>1},FloorId=id(FloorDial),
 RoofDial=(at(item(sundial)))#{tile_x=>11},RoofId=id(RoofDial),
 Roof=(at(item(building_plan)))#{tiles=>[{11,10}],sections=>#{},
    roofs=>#{{11,10}=>#{type=>wooden_roof,quality=>80.0,progress=>10,required=>10,damage=>0}},finished=>true},
 Lock=(item(lock))#{lock_id=>7799},Locked=(at(item(sundial)))#{fitted_lock=>Lock},LockedId=id(Locked),
 [ok=fixture_pg:save_ground_item(I)||I<-[Table,Chair,Bed,Ground,Pending,Cancel,Removed,Replay,Competing,Dial,TakenDial,FloorDial,RoofDial,Roof,Locked]],
 ok=fixture_pg:seed_player((yonder_player:new(<<"ringer">>,{10.5,10.5}))#{inventory=>[Carried,ToPlace,Fault],selected=>0}),
 [ok=fixture_pg:seed_player(yonder_player:new(U,Pos))||{U,Pos}<-
    [{<<"near">>,{10.9,10.5}},{<<"far">>,{14.5,10.5}},{<<"below">>,{10.9,10.5}}]],
 {ok,Sup}=yonder_sup:start_link(),put(sundial_bell_sup,Sup),Parent=self(),
 Sessions=[{Tag,spawn(fun()->sink(Parent,Tag) end)}||Tag<-[near,far,below]],
 try
  {ok,A,_,_,_,_,_,_}=yonder_world:join(self(),<<"ringer">>),[{near,SN},{far,SF},{below,SL}]=Sessions,
  {ok,B,_,_,_,_,_,_}=yonder_world:join(SN,<<"near">>),{ok,Far,_,_,_,_,_,_}=yonder_world:join(SF,<<"far">>),
  {ok,Below,_,_,_,_,_,_}=yonder_world:join(SL,<<"below">>),set_level(Below,1),
  Skills=maps:get(skills,player(A)),ok=yonder_world:set_condition(<<"ringer">>,stamina,5.0),
  ok=yonder_world:set_weather(clear),ok=yonder_world:set_hour(9.1),
  work(A,1930,ground(ChairId)),sitting=yonder_rest:mode(player(A)),
  %% The normal real timer remains exactly one second even at low stamina.
  begin_action(A,1951,ground(DialId)),0=done(1951),reading(<<"09:00">>),sitting=yonder_rest:mode(player(A)),
  true=maps:get(type,load(DialId))=:=sundial,assert_parent(DialId,null),
  %% Read the authoritative clock at completion, not the earlier menu or start.
  begin_action(A,1951,ground(DialId)),ok=yonder_world:set_hour(15.1),0=done(1951),reading(<<"15:00">>),
  begin_action(A,1951,ground(DialId)),ok=yonder_world:set_hour(23),1=done(1951),no_reading(),
  {error,_}=act(A,1951,ground(DialId)),ok=yonder_world:set_hour(12),
  begin_action(A,1951,ground(DialId)),ok=yonder_world:set_weather(fog,255),1=done(1951),no_reading(),
  {error,_}=act(A,1951,ground(DialId)),ok=yonder_world:set_weather(clear),
  {error,_}=act(A,1951,ground(RoofId)),{error,_}=act(A,1951,ground(FloorId)),
  {error,_}=act(A,1951,ground(LockedId)),{error,_}=act(Far,1951,ground(DialId)),
  {error,_}=act(Below,1951,ground(DialId)),
  begin_action(A,1951,ground(DialId)),{ok,_}=act(A,0,ground(DialId)),timer:sleep(1100),no_reading(),
  begin_action(A,1951,ground(TakenId)),{ok,_}=act(B,5,ground(TakenId)),1=done(1951),no_reading(),
  begin_action(A,1951,ground(DialId)),{ok,BeforeRead}=fixture_pg:load_player(<<"ringer">>),
  complete(A,fun()->fixture_pg:fault_player(<<"ringer">>) end),1=done(1951),no_reading(),
  ok=fixture_pg:save_player(BeforeRead#{username=><<"ringer">>}),
  %% A held read transaction produces neither early time text nor item writes.
  begin_action(A,1951,ground(DialId)),await(fun()->pending(A)=:=0 end),ok=sys:suspend(yonder_db_pool),
  try await(fun()->maps:get(busy,player(A),none)=:=none andalso pending(A)>0 end),no_reading(),no_done(1951),assert_parent(DialId,null)
  after ok=sys:resume(yonder_db_pool) end,
  0=done(1951),reading(<<"12:00">>),
  flush(),ReadWire=crypto:strong_rand_bytes(16),ReadCommand={command,A,ReadWire,0,{context_act,A,1951,ground(DialId)}},
  {ok,ReadStarted}=gen_server:call(yonder_router:player(A),ReadCommand),
  {action_started,1951,1000,_}=lists:keyfind(action_started,1,ReadStarted),0=done(1951),reading(<<"12:00">>),
  ReadSeq=maps:get(action_seq,player(A)),yonder_router:player(A)!{action_complete,A,ReadSeq},
  {ok,[{command_result,ReadWire,1,_}]}=gen_server:call(yonder_router:player(A),ReadCommand),no_reading(),
  BellState=#{actor=>A,near=>B,far=>Far,below=>Below,carried=>Cid,to_place=>Sid,fault=>Fid,
    table=>Tid,cup=>CupId,chair=>ChairId,bed=>BedId,ground=>Gid,pending=>Pid,cancel=>Xid,removed=>Rid,replay=>Did,competing=>Mid},
  {RingCommand,RingSnapshot}=bells(BellState),
  Skills=maps:get(skills,player(A)),
  [ok=yonder_world:leave(Id)||Id<-[A,B,Far,Below]],await(fun()->lists:all(fun(Id)->yonder_router:public(Id)=:=none end,[A,B,Far,Below]) end),
  stop(Sup),{ok,Reloaded}=yonder_sup:start_link(),put(sundial_bell_sup,Reloaded),
  {ok,A,_,_,_,_,_,_}=yonder_world:join(self(),<<"ringer">>),{ok,B,_,_,_,_,_,_}=yonder_world:join(SN,<<"near">>),
  verify_restart(BellState,RingCommand,RingSnapshot),assert_parent(DialId,null),
  flush(),{ok,[{command_result,ReadWire,1,_}]}=gen_server:call(yonder_router:player(A),ReadCommand),no_reading(),
  io:format("PASS sundial and bell authoritative one-second actions, sunlight/current clock, seated use, local postcommit cues, finite cooldown, source races, cancellation/fault/replay/restart~n")
 after [exit(P,kill)||{_,P}<-Sessions],stop(get(sundial_bell_sup)),fixture_pg:close() end.

bells(#{actor:=A,near:=B,far:=Far,below:=Below,carried:=Cid,to_place:=Sid,fault:=Fid,
    table:=Tid,cup:=CupId,chair:=ChairId,bed:=BedId,ground:=Gid,pending:=Pid,cancel:=Xid,removed:=Rid,replay:=Did,competing:=Mid})->
  {error,_}=act(Far,1952,ground(Gid)),{error,_}=act(Below,1952,ground(Gid)),
  work(A,1930,ground(ChairId)),begin_action(A,1952,inv(Cid)),0=done(1952),
  sitting=yonder_rest:mode(player(A)),announced(<<"ringer">>),FirstStamp=bell_stamp(carried(A,Cid)),
  true=FirstStamp>0,{error,_}=act(A,1952,inv(Cid)),no_bells(),
  %% Tabletop access is reached through the real placement action. A bell
  %% cannot be addressed through its old inventory target once attached.
  select(A,Sid),work(A,1940,ground(Tid)),ST=target(load(Tid),Sid),
  {error,_}=act(A,1952,inv(Sid)),work(A,1930,ground(ChairId)),
  begin_action(A,1952,ST),0=done(1952),sitting=yonder_rest:mode(player(A)),announced(<<"ringer">>),
  assert_parent(Sid,Tid),200000=yonder_fluids:volume(displayed(Tid,CupId)),
  %% A placed bell shares its cooldown with another nearby actor.
  begin_action(A,1952,ground(Gid)),0=done(1952),announced(<<"ringer">>),
  {error,_}=act(B,1952,ground(Gid)),no_bells(),
  %% Starting a physical interaction wakes sleepers; sitting is retained.
  {ok,_}=act(A,1932,ground(ChairId)),
  work(A,1931,ground(BedId)),sleeping=yonder_rest:mode(player(A)),
  await(fun()->pending(A)=:=0 end),
  begin_action(A,1952,ground(Pid)),standing=yonder_rest:mode(player(A)),
  try complete(A,fun()->ok=sys:suspend(yonder_db_pool) end),await_held(A,700),
      0=bell_stamp(load(Pid)),no_bells(),no_done(1952)
  after ok=sys:resume(yonder_db_pool) end,
  0=done(1952),announced(<<"ringer">>),true=bell_stamp(load(Pid))>0,
  begin_action(A,1952,ground(Xid)),{ok,Stopped}=act(A,0,ground(Xid)),
  true=lists:member({action_done,1952,1},Stopped),timer:sleep(1100),0=bell_stamp(load(Xid)),no_bells(),
  %% Ordinary movement cancels these short prop actions even while the bell
  %% remains reachable; cancellation cannot persist a cooldown or a cue.
  begin_action(A,1952,ground(Xid)),yonder_world:move(A,0.0,1,0),1=done(1952),yonder_world:move(A,0.0,0,0),
  true=yonder_map:tile_reach(maps:get(x,player(A)),maps:get(y,player(A)),10,10,32,32),
  timer:sleep(1100),0=bell_stamp(load(Xid)),no_bells(),
  begin_action(A,1952,inv(Fid)),{ok,Before}=fixture_pg:load_player(<<"ringer">>),
  complete(A,fun()->fixture_pg:fault_player(<<"ringer">>) end),1=done(1952),
  0=bell_stamp(carried(A,Fid)),no_bells(),ok=fixture_pg:save_player(Before#{username=><<"ringer">>}),
  begin_action(A,1952,ground(Rid)),{ok,_}=act(B,5,ground(Rid)),1=done(1952),
  0=bell_stamp(carried(B,Rid)),no_bells(),
  %% Both actors may start before either completion. Only one authoritative
  %% event may commit; the other must fail against current cooldown/source.
  begin_action(A,1952,ground(Mid)),{ok,BStarted}=act(B,1952,ground(Mid)),
  {action_started,1952,1000,_}=lists:keyfind(action_started,1,BStarted),
  Winner=case {done(1952),other_done(near,1952)} of {0,1}-> <<"ringer">>;{1,0}-> <<"near">>;R->error({ring_race,R}) end,
  announced(Winner),true=bell_stamp(load(Mid))>0,
  %% A tabletop action pins the host pose and exact child. Rotating its host
  %% or taking the bell while its bar runs must not produce a stale cue.
  await(fun()->erlang:system_time(millisecond)-bell_stamp(displayed(Tid,Sid))>=5000 end),
  begin_action(A,1952,ST),{ok,_}=act(B,1943,ground(Tid)),complete(B,fun()->ok end),
  0=other_done(near,1943),1=done(1952),no_bells(),
  begin_action(A,1952,ST),{ok,_}=act(B,1941,ST),complete(B,fun()->ok end),
  0=other_done(near,1941),1=done(1952),no_bells(),assert_parent(Sid,maps:get(entity_id,player(B))),
  select(B,Sid),{ok,_}=act(B,1940,ground(Tid)),complete(B,fun()->ok end),0=other_done(near,1940),
  assert_parent(Sid,Tid),200000=yonder_fluids:volume(displayed(Tid,CupId)),
  %% A duplicate completion and durable replay cannot rebroadcast the sound.
  flush(),Wire=crypto:strong_rand_bytes(16),Command={command,A,Wire,0,{context_act,A,1952,ground(Did)}},
  {ok,Started}=gen_server:call(yonder_router:player(A),Command),
  {action_started,1952,1000,_}=lists:keyfind(action_started,1,Started),
  0=done(1952),announced(<<"ringer">>),Stamp=bell_stamp(load(Did)),
  Seq=maps:get(action_seq,player(A)),yonder_router:player(A)!{action_complete,A,Seq},
  {ok,[{command_result,Wire,1,_}]}=gen_server:call(yonder_router:player(A),Command),no_bells(),
  {Command,#{replay=>Stamp,carried=>FirstStamp,surface=>bell_stamp(displayed(Tid,Sid))}}.
verify_restart(#{actor:=A,near:=B,carried:=Cid,to_place:=Sid,table:=Tid,cup:=CupId,replay:=Did},Command,
    #{replay:=Stamp,carried:=FirstStamp,surface:=SurfaceStamp})->
  Stamp=bell_stamp(load(Did)),FirstStamp=bell_stamp(carried(A,Cid)),SurfaceStamp=bell_stamp(displayed(Tid,Sid)),
  assert_parent(Sid,Tid),200000=yonder_fluids:volume(displayed(Tid,CupId)),
  flush(),{command,_,Wire,_,_}=Command,
  {ok,[{command_result,Wire,1,_}]}=gen_server:call(yonder_router:player(A),Command),no_bells(),
  true=erlang:system_time(millisecond)-Stamp<5000,{error,_}=act(B,1952,ground(Did)),no_bells().
bell_stamp(I)->maps:get(bell_rung_at,I,0).
announced(Name)->Text= <<Name/binary," rings a bell.">>,
  [{actor,trap_alarm},{actor,{log,Text}},{near,trap_alarm},{near,{log,Text}}]=lists:sort(bell_events(150)),ok.
no_bells()->[]=bell_events(150),ok.
bell_events(Ms)->collect_bells(erlang:monotonic_time(millisecond)+Ms,[]).
collect_bells(End,Acc)->Wait=max(0,End-erlang:monotonic_time(millisecond)),receive
 {push,trap_alarm}->collect_bells(End,[{actor,trap_alarm}|Acc]);
 {Tag,{push,trap_alarm}}->collect_bells(End,[{Tag,trap_alarm}|Acc]);
 {push,{log,Text}} when Text=:= <<"ringer rings a bell.">>;Text=:= <<"near rings a bell.">>->
    collect_bells(End,[{actor,{log,Text}}|Acc]);
 {Tag,{push,{log,Text}}} when Text=:= <<"ringer rings a bell.">>;Text=:= <<"near rings a bell.">>->
    collect_bells(End,[{Tag,{log,Text}}|Acc])
 after Wait->Acc end.

item(T)->yonder_item:new(fixture_pg:next_item_id(),T,80.0).
id(I)->maps:get(id,I).
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
inv(Id)->{6,0,0,0,Id}.
ground(Id)->{4,0,0,0,Id}.
surface(Parent,Slot,Child)->{12,Slot,0,0,Parent,Child}.
act(P,A,T)->yonder_world:context_act(P,A,T).
begin_action(P,A,T)->flush(),{ok,Ms}=act(P,A,T),{action_started,A,1000,_}=lists:keyfind(action_started,1,Ms),ok.
work(P,A,T)->flush(),{ok,_}=act(P,A,T),complete(P,fun()->ok end),0=done(A),ok.
reading(Time)->[{actor,Text}]=reading_logs(100),true=binary:match(Text,Time)=/=nomatch,ok.
no_reading()->[]=reading_logs(100),ok.
reading_logs(Ms)->collect_reading(erlang:monotonic_time(millisecond)+Ms,[]).
collect_reading(End,Acc)->Wait=max(0,End-erlang:monotonic_time(millisecond)),receive
 {push,{log,<<"The sundial's shadow suggests ",_/binary>>=Text}}->collect_reading(End,[{actor,Text}|Acc]);
 {Tag,{push,{log,<<"The sundial's shadow suggests ",_/binary>>=Text}}}->collect_reading(End,[{Tag,Text}|Acc])
 after Wait->Acc end.
carried(P,Id)->{ok,I}=yonder_player:item_by_id(player(P),Id),I.
select(P,Id)->{ok,Slot}=yonder_player:item_index(player(P),Id),{ok,_}=yonder_world:select_item(P,Slot),ok.
target(H,Id)->[{Slot,_}]=[{S,C}||{S,C}<-maps:to_list(maps:get(surface_items,H)),id(C)=:=Id],surface(id(H),Slot,Id).
displayed(Tid,Id)->[I]=[I||I<-yonder_surface:items(load(Tid)),id(I)=:=Id],I.
load(Id)->load(Id,5).
load(Id,N)->case fixture_pg:load_world() of {_,_,Items}->maps:get(Id,Items);
 {rollback,{badmatch,{error,revision_conflict}}} when N>0->timer:sleep(20),load(Id,N-1) end.
assert_parent(Id,Parent)->{C,W}=get(fixture_pg),{ok,#{container_id:=Parent,deleted:=false}}=yonder_pg:execute(C,{get_entity,W,Id}),ok.
pending(P)->maps:get(pending,gen_server:call(yonder_router:player(P),commit_status)).
await_held(P,0)->Owner=yonder_router:player(P),error({held_commit_timeout,
    maps:with([busy,action_seq,x,y,rest,condition],player(P)),
    gen_server:call(Owner,commit_status),gen_server:call(Owner,checkpoint_status),
    gen_server:call(Owner,terrain_residency_status)});
await_held(P,N)->case maps:get(busy,player(P),none)=:=none andalso pending(P)>0 of
    true->ok;false->timer:sleep(10),await_held(P,N-1) end.
player(Id)->S=sys:get_state(yonder_router:player(Id),1000),
 [P]=[P||M<-tuple_to_list(S),is_map(M),{ok,P}<-[maps:find(Id,M)],is_map(P),maps:is_key(inventory,P)],P.
set_level(Id,Cell)->sys:replace_state(yonder_router:player(Id),fun(S)->
 list_to_tuple([case is_map(M) andalso maps:is_key(Id,M) of
  true->case maps:get(Id,M) of #{inventory:=_}=P->N=P#{mine_cell=>Cell},yonder_router:publish(N,4.05),M#{Id=>N};_->M end;
  false->M end||M<-tuple_to_list(S)]) end),ok.
complete(Id,F)->Seq=maps:get(action_seq,player(Id)),sys:replace_state(yonder_router:player(Id),fun(S)->F(),{noreply,N}=yonder_world:handle_info({action_complete,Id,Seq},S),N end),ok.
done(A)->receive {push,{action_done,A,Status}}->Status after 10000->error({completion_timeout,A}) end.
other_done(Tag,A)->receive {Tag,{push,{action_done,A,Status}}}->Status after 10000->error({completion_timeout,Tag,A}) end.
no_done(A)->receive {push,{action_done,A,_}}->error(premature_completion) after 0->ok end.
flush()->receive {push,_}->flush();{_,{push,_}}->flush() after 0->ok end.
sink(P,Tag)->receive M->P!{Tag,M},sink(P,Tag) end.
await(F)->await(F,700).
await(_,0)->error(await_timeout);
await(F,N)->case F() of true->ok;_->timer:sleep(10),await(F,N-1) end.
stop(Sup)->unlink(Sup),Ref=monitor(process,Sup),exit(Sup,shutdown),receive {'DOWN',Ref,process,Sup,_}->ok after 5000->error(shutdown_timeout) end.

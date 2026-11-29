#!/usr/bin/env escript
%%! +S 4:4
-mode(compile).
main([Dir])->run(Dir,galleon);
main([Dir,"caravel"])->run(Dir,caravel).
run(Dir,Type)->
 CrewSize=case Type of caravel->2;galleon->24 end,
 CargoCount=case Type of caravel->0;galleon->240 end,
 AnimalCount=case Type of caravel->0;galleon->6 end,
 Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
 [code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
 {ok,fixture_pg,Code}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
 {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Code),
 ok=application:load(yonder),application:set_env(yonder,port,0),application:set_env(yonder,animals,#{spawn_budget=>0}),
 Corners=maps:from_list([{{X,Y},{-100,dirt,-110}}||X<-lists:seq(0,512),Y<-lists:seq(0,64)]),
 File=filename:join(Dir,"vessels.ymap"),ok=yonder_map:save(File,#{width=>512,height=>64,spawn=>{255.98,32.0,0.0},corners=>Corners}),
 ok=fixture_pg:prepare(File),Now=erlang:system_time(millisecond),Sid=fixture_pg:next_item_id(),
 Base=yonder_vessel:new(Sid,Type,{255.98*4,32.0*4},math:pi()/2,Now),
 People=[begin
  User=iolist_to_binary(io_lib:format("sailor~B",[N])),
  Pose=#{x=>case N rem 2 of 0-> -1.0;_->1.0 end,y=>(N div 2)*0.5,z=>2.0,slot=>N,rowing=>false},
  {X,Y}=yonder_vessel:local_to_world(Base,maps:get(x,Pose),maps:get(y,Pose)),
  P=(yonder_player:new(User,{X/4,Y/4}))#{ship_id=>Sid,ship_local=>Pose,
      locomotion=>#{mode=>walking,z=>2.0,vx=>0.0,vy=>0.0,vz=>0.0,peak=>0.0}},
  ok=fixture_pg:seed_player(P),{ok,Saved}=fixture_pg:load_player(User),
  {User,maps:get(entity_id,Saved),Pose}
 end||N<-lists:seq(0,CrewSize-1)],
 Holds=[(yonder_item:new(fixture_pg:next_item_id(),ship_hold,90.0,1.0))#{fixed=>true,ship_id=>Sid,hold_capacity=>60,contents=>[]}||_<-yonder_vessel:hold_capacities(Type)],
 V=maps:get(vessel,Base),Ship=Base#{contents=>Holds,vessel=>V#{launched=>true,remaining=>[],holds=>[maps:get(id,H)||H<-Holds],
  cargo_kg=>CargoCount*2.0,passengers=>maps:from_list([{Id,A}||{_,Id,A}<-People])}},
 ok=fixture_pg:save_ground_item(Ship),
 case Type of galleon->seed_cargo(Sid,Holds),seed_animals(Sid,People,Now);caravel->ok end,
 {ok,_}=application:ensure_all_started(yonder),
 try
  io:format("STEP crew login~n"),
  Sockets=[begin {S,Id}=login(U),{S,Id} end||{U,Id,_}<-People],
  [{PilotSocket,Pilot}|_]=Sockets,Old=yonder_router:player(Pilot),
  true=lists:all(fun({_,Id})->yonder_router:player(Id)=:=Old end,Sockets),
  %% The first root checkpoint can still be committing after a short login.
  wait(fun()->case gen_server:call(Old,{context_act,Pilot,812,{4,0,0,0,Sid}},5000) of {ok,_}->true;_->false end end,200),
  wait(fun()->case gen_server:call(Old,{context_act,Pilot,814,{4,0,0,0,Sid}},5000) of {ok,_}->true;_->false end end,200),
  assert_crew_visible(Sockets),
  io:format("STEP sail across boundary~n"),
  drive(PilotSocket,Pilot,Old,1),
  wait(fun()->case yonder_router:owner({1,0}) of {ok,New,_}->New=/=Old andalso lists:all(fun({_,Id})->yonder_router:player(Id)=:=New end,Sockets);_->false end end,1000),
  {C,W}=get(fixture_pg),
  {ok,_,[{CrewSize}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_vessel_members WHERE world_id=$1 AND vessel_id=$2 AND kind=0",[W,Sid]),
  {ok,_,[{CargoCount}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_entities e JOIN yonder_entities h ON h.world_id=e.world_id AND h.id=e.container_id WHERE e.world_id=$1 AND h.container_id=$2 AND NOT e.deleted",[W,Sid]),
  {ok,_,[{AnimalCount}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_vessel_members WHERE world_id=$1 AND vessel_id=$2 AND kind=1",[W,Sid]),
  assert_crew_visible(Sockets),
  io:format("STEP handoff completed and crew visible~n"),
  [TickRow]=ets:lookup(yonder_metrics,{histogram,vessel_tick}),
  TickCount=element(2,TickRow),TickUs=element(3,TickRow),
  true=TickCount>0,
  [{_,TickMax}]=ets:lookup(yonder_metrics,vessel_tick_max_us),
  io:format("Vessel tick with populated crew: ~B samples, mean ~.2f ms, max ~.2f ms~n",[TickCount,TickUs/TickCount/1000,TickMax/1000]),
  NewOwner=yonder_router:player(Pilot),
  wait(fun()->case gen_server:call(NewOwner,{context_act,Pilot,813,{4,0,0,0,Sid}},5000) of {ok,_}->true;_->false end end,200),
  %% The former pilot can walk and remains visible after leaving the helm.
  [begin yonder_world:move(Pilot,0.0,1,0),timer:sleep(50) end||_<-lists:seq(1,6)],
  assert_crew_visible(Sockets),
  {ok,_,[{1}]}=epgsql:equery(C,"SELECT region_x FROM yonder_vessels WHERE world_id=$1 AND entity_id=$2",[W,Sid]),
  [begin ok=gen_tcp:send(S,yonder_proto:encode_client({probe,33})),next_type(S,131),gen_tcp:close(S) end||{S,_}<-Sockets],
  io:format("STEP crash recovery~n"),
  exit(NewOwner,kill),timer:sleep(100),
  {Reconnect,_}=login(element(1,hd(People))),
  Packet=next_type(Reconnect,147),{ok,[{vessel_state,Recovered}],<<>>}=yonder_proto:decode_frames(<<(byte_size(Packet)):32/little,Packet/binary>>),
  0=maps:get(helm,Recovered),true=(maps:get(flags,Recovered) band 1)=:=1,
  CrewSize=length(maps:get(passengers,Recovered)),gen_tcp:close(Reconnect),
  io:format("PASS populated ~p TCP crossing: ~B passengers, ~B cargo identities, ~B animals, mutual visibility restored; crash recovery anchored~n",[Type,CrewSize,CargoCount,AnimalCount])
 after application:stop(yonder),fixture_pg:close() end.
seed_cargo(Sid,Holds)->
 {C,W}=get(fixture_pg),
 [begin
  Goods=[yonder_item:new(fixture_pg:next_item_id(),plank,90.0,2.0)||_<-lists:seq(1,60)],Hid=maps:get(id,H),
  [begin
   Batch=lists:sublist(lists:nthtail(Start,Goods),20),
   {ok,SR}=yonder_pg:execute(C,{get_entity,W,Sid}),{ok,HR}=yonder_pg:execute(C,{get_entity,W,Hid}),
   NextH=H#{contents=>lists:sublist(Goods,Start+20)},
   Rows=[(maps:with([region_x,region_y,chunk_x,chunk_y],HR))#{id=>maps:get(id,I),kind=>item,container_id=>Hid,owner_epoch=>1,payload=>yonder_transfer_pg:item_payload(I)}||I<-Batch],
   Locks=[yonder_animal_pg:lock(SR),yonder_animal_pg:lock(HR)]++[{maps:get(id,I),0,0}||I<-Batch],
   {ok,_,committed}=yonder_pg:execute(C,{mutate,W,Sid,uuid(),1,crypto:hash(sha256,term_to_binary(Locks)),Locks,
      [{put,HR#{payload=>yonder_transfer_pg:item_payload(NextH)}}]++[{put,R}||R<-Rows],<<"fixture cargo">>})
  end||Start<-[0,20,40]]
 end||H<-Holds],ok.
seed_animals(Sid,People,Now)->
 {C,W}=get(fixture_pg),{_,_,Roots}=fixture_pg:load_world(),I=maps:get(Sid,Roots),{_,Owner,_}=hd(People),
 Animals=[begin
  A0=yonder_animal:new(fixture_pg:allocate(animal),dog,{255.98,32.0},Now,N),
  A0#{ship_id=>Sid,ship_local=>(yonder_vessel_animals:berth(I,N,0))#{reserved=>[]},animal=>(maps:get(animal,A0))#{owner=>Owner}}
 end||N<-lists:seq(0,5)],
 V=maps:get(vessel,I),Next=I#{contents=>yonder_item:contents(I)++Animals,
   vessel=>V#{animals=>maps:from_list([{maps:get(id,A),maps:get(ship_local,A)}||A<-Animals]),animal_kg=>150.0}},
 {ok,SR}=yonder_pg:execute(C,{get_entity,W,Sid}),
 Locks=[yonder_animal_pg:lock(SR)]++[{maps:get(id,A),0,0}||A<-Animals],
 Writes=[{put,SR#{payload=>yonder_transfer_pg:item_payload(Next)}}]++[{put,(yonder_animal_pg:row(A))#{container_id=>Sid}}||A<-Animals],
 {ok,_,committed}=yonder_pg:execute(C,{mutate,W,Sid,uuid(),1,crypto:hash(sha256,term_to_binary(Locks)),Locks,Writes,<<"fixture animals">>}),ok.
login(User)->
 {ok,S}=gen_tcp:connect({127,0,0,1},ranch:get_port(yonder_tcp),[binary,{active,false}],5000),
 ok=gen_tcp:send(S,[yonder_proto:encode_client({handshake,yonder_proto:protocol_version()}),yonder_proto:encode_client({login,User,<<"fixture">>})]),
 <<101:16/little,Id:64/little,_/binary>>=next_type(S,101),next_type(S,126),{S,Id}.
next_type(S,T)->next_type(S,T,erlang:monotonic_time(millisecond)+10000).
next_type(S,T,Deadline)->
 Left=Deadline-erlang:monotonic_time(millisecond),case Left>0 of true->ok;false->error({packet_timeout,T}) end,
 {ok,<<N:32/little>>}=gen_tcp:recv(S,4,Left),{ok,B}=gen_tcp:recv(S,N,Left),
 track_visibility(S,B),
 case B of <<T:16/little,_/binary>>->B;_->next_type(S,T,Deadline) end.
drive(_,_,_,201)->error(crossing_timeout);
drive(S,Id,Old,N)->
 case yonder_router:player(Id)=/=Old of true->ok;false->
  ok=gen_tcp:send(S,yonder_proto:encode_client({move_intent,N,0.0,1,0})),timer:sleep(50),drive(S,Id,Old,N+1) end.
wait(_,0)->error(handoff_timeout);
wait(F,N)->case F() of true->ok;_->timer:sleep(10),wait(F,N-1) end.
uuid()->yonder_commands:uuid(crypto:strong_rand_bytes(16)).

%% Reconstruct the client's actor registry from reliable lifecycle packets.
%% Vessel/pose packets only move actors; they cannot recreate a missing one.
track_visibility(S,<<103:16/little,_/binary>>=B)->
 {ok,[{zone_snapshot,#{players:=Players}}],<<>>}=yonder_proto:decode_frames(<<(byte_size(B)):32/little,B/binary>>),
 put({visible,S},maps:from_list([{maps:get(id,P),true}||P<-Players]));
track_visibility(S,<<104:16/little,Id:64/little,_/binary>>)->put({visible,S},(visible(S))#{Id=>true});
track_visibility(S,<<105:16/little,Id:64/little>>)->put({visible,S},maps:remove(Id,visible(S)));
track_visibility(_,_)->ok.
visible(S)->case get({visible,S}) of undefined->#{};V->V end.
assert_crew_visible(Sockets)->
 %% Allow the destination's bounded publication slice, then drain through a
 %% probe on every session so queued Left/Joined events are actually consumed.
 timer:sleep(400),
 [begin
  ok=gen_tcp:send(S,yonder_proto:encode_client({probe,77})),next_type(S,131),
  Missing=[Other||{_,Other}<-Sockets,Other=/=Id,not maps:is_key(Other,visible(S))],
  case Missing of []->ok;_->error({invisible_crew,Id,Missing}) end
 end||{S,Id}<-Sockets].

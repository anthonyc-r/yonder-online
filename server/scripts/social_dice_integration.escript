#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory])->
 Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
 [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
 {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
 {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
 ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
 File=filename:join(Directory,"social-dice.ymap"),
 Corners=maps:from_list([{{X,Y},{40,grass,20}}||X<-lists:seq(0,32),Y<-lists:seq(0,32)]),
 ok=yonder_map:save(File,#{width=>32,height=>32,spawn=>{10.5,10.5,0.0},corners=>Corners}),ok=fixture_pg:prepare(File),
 Carried=item(carved_die),Cid=maps:get(id,Carried),Fault=item(carved_die),Fid=maps:get(id,Fault),
 Surface=item(carved_die),Sid=maps:get(id,Surface),Table=(at(item(table)))#{surface_items=>#{1=>Surface}},Tid=maps:get(id,Table),
 Chair=at(item(chair)),ChairId=maps:get(id,Chair),Ground=at(item(carved_die)),Gid=maps:get(id,Ground),
 Pending=at(item(carved_die)),Pid=maps:get(id,Pending),Cancel=at(item(carved_die)),Xid=maps:get(id,Cancel),
 Removed=at(item(carved_die)),Rid=maps:get(id,Removed),Replay=at(item(carved_die)),Did=maps:get(id,Replay),
 [ok=fixture_pg:save_ground_item(I)||I<-[Table,Chair,Ground,Pending,Cancel,Removed,Replay]],
 ok=fixture_pg:seed_player((yonder_player:new(<<"roller">>,{10.5,10.5}))#{inventory=>[Carried,Fault],selected=>0}),
 [ok=fixture_pg:seed_player(yonder_player:new(U,Pos))||{U,Pos}<-
    [{<<"near">>,{10.9,10.5}},{<<"far">>,{14.5,10.5}},{<<"below">>,{10.9,10.5}}]],
 {ok,Sup}=yonder_sup:start_link(),put(dice_sup,Sup),Parent=self(),
 Sessions=[{Tag,spawn(fun()->sink(Parent,Tag) end)}||Tag<-[near,far,below]],
 try
  {ok,A,_,_,_,_,_,_}=yonder_world:join(self(),<<"roller">>),
  [{near,SN},{far,SF},{below,SL}]=Sessions,
  {ok,B,_,_,_,_,_,_}=yonder_world:join(SN,<<"near">>),
  {ok,Far,_,_,_,_,_,_}=yonder_world:join(SF,<<"far">>),
  {ok,Below,_,_,_,_,_,_}=yonder_world:join(SL,<<"below">>),
  %% Keep an observer at the same XY but another authoritative level. Its
  %% router replica is updated in the owner, exactly as a level transition is.
  set_level(Below,1),Skills=maps:get(skills,player(A)),
  {error,_}=act(Far,1920,ground(Gid)),{error,_}=act(Below,1920,ground(Gid)),
  ok=yonder_world:set_condition(<<"roller">>,stamina,5.0),
  begin_roll(A,inv(Cid)),0=done(1920),R1=roll(carried(A,Cid)),assert_roll(R1,A),announced(R1),
  Skills=maps:get(skills,player(A)),
  %% Surface wrappers retain both the new child payload and its single event.
  {ok,_}=act(A,1930,ground(ChairId)),0=done(1930),sitting=yonder_rest:mode(player(A)),
  begin_roll(A,surface(Tid,Sid)),0=done(1920),sitting=yonder_rest:mode(player(A)),
  R2=roll(surface_die(Tid,Sid)),assert_roll(R2,A),announced(R2),
  {ok,_}=act(A,1932,ground(ChairId)),
  begin_roll(A,ground(Gid)),0=done(1920),R3=roll(load(Gid)),assert_roll(R3,A),announced(R3),
  %% While PostgreSQL is paused, neither the die nor any announcement advances.
  begin_roll(A,ground(Pid)),await(fun()->pending(A)=:=0 end),ok=sys:suspend(yonder_db_pool),
  try
   await(fun()->maps:get(busy,player(A),none)=:=none andalso pending(A)>0 end),none=maps:get(die_roll,load(Pid),none),
   no_announcements(),no_done()
  after ok=sys:resume(yonder_db_pool) end,
  0=done(1920),R4=roll(load(Pid)),assert_roll(R4,A),announced(R4),
  %% Escape before the real timer fires creates no result or observer event.
  begin_roll(A,ground(Xid)),{ok,Stopped}=act(A,0,ground(Xid)),
  true=lists:member({action_done,1920,1},Stopped),timer:sleep(1100),
  none=maps:get(die_roll,load(Xid),none),no_announcements(),
  %% Failed saves cannot leak a random outcome, even though work completed.
  begin_roll(A,inv(Fid)),{ok,Before}=fixture_pg:load_player(<<"roller">>),
  complete(A,fun()->fixture_pg:fault_player(<<"roller">>) end),1=done(1920),
  none=maps:get(die_roll,carried(A,Fid),none),no_announcements(),
  ok=fixture_pg:save_player(Before#{username=><<"roller">>}),
  %% Another actor taking the source during the timer invalidates the roll.
  begin_roll(A,ground(Rid)),{ok,_}=act(B,5,ground(Rid)),1=done(1920),
  none=maps:get(die_roll,carried(B,Rid),none),no_announcements(),
  %% Duplicate timer delivery and durable command replay return no fresh event.
  flush(),Wire=crypto:strong_rand_bytes(16),Command={command,A,Wire,0,{context_act,A,1920,ground(Did)}},
  {ok,Started}=gen_server:call(yonder_router:player(A),Command),
  {action_started,1920,1000,_}=lists:keyfind(action_started,1,Started),
  {command_result,Wire,0,_}=lists:keyfind(command_result,1,Started),
  0=done(1920),R5=roll(load(Did)),assert_roll(R5,A),announced(R5),
  Seq=maps:get(action_seq,player(A)),yonder_router:player(A)!{action_complete,A,Seq},
  {ok,[{command_result,Wire,1,_}]}=gen_server:call(yonder_router:player(A),Command),
  R5=roll(load(Did)),no_announcements(),
  {ok,Examined}=act(A,1,ground(Did)),
  true=lists:any(fun({log,Text})->binary:match(Text,<<"roller">>)=/=nomatch;(_)->false end,Examined),
  %% Results and the command receipt survive a complete supervisor restart.
  [ok=yonder_world:leave(Id)||Id<-[A,B,Far,Below]],
  await(fun()->lists:all(fun(Id)->yonder_router:public(Id)=:=none end,[A,B,Far,Below]) end),
  stop(Sup),{ok,Reloaded}=yonder_sup:start_link(),put(dice_sup,Reloaded),
  {ok,A,_,_,_,_,_,_}=yonder_world:join(self(),<<"roller">>),
  {ok,B,_,_,_,_,_,_}=yonder_world:join(SN,<<"near">>),
  R1=roll(carried(A,Cid)),R2=roll(surface_die(Tid,Sid)),R3=roll(load(Gid)),R4=roll(load(Pid)),R5=roll(load(Did)),
  flush(),{ok,[{command_result,Wire,1,_}]}=gen_server:call(yonder_router:player(A),Command),no_announcements(),
  io:format("PASS social dice one-second timers, sitting, carried/ground/table persistence, identical nearby logs, range/level exclusion, postcommit delivery, cancellation, failed save, source removal, duplicate timers, durable replay and restart~n")
 after [exit(P,kill)||{_,P}<-Sessions],stop(get(dice_sup)),fixture_pg:close() end.
item(T)->yonder_item:new(fixture_pg:next_item_id(),T,80.0).
at(I)->I#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
inv(Id)->{6,0,0,0,Id}.
ground(Id)->{4,0,0,0,Id}.
surface(Parent,Child)->{12,1,0,0,Parent,Child}.
act(P,A,T)->yonder_world:context_act(P,A,T).
begin_roll(P,T)->flush(),{ok,Ms}=act(P,1920,T),{action_started,1920,1000,_}=lists:keyfind(action_started,1,Ms).
roll(I)->maps:get(die_roll,I).
assert_roll(#{value:=V,roller:=A,name:= <<"roller">>,at:=At},A)->true=V>=1 andalso V=<6,
    true=is_integer(At) andalso At>0,true=abs(erlang:system_time(millisecond)-At)<10000.
announced(#{value:=V})->Text=iolist_to_binary([<<"roller rolls the die: ">>,integer_to_binary(V),<<".">>]),
    [{actor,Text},{near,Text}]=lists:sort(roll_logs(150)),ok.
no_announcements()->[]=roll_logs(150),ok.
roll_logs(Ms)->collect(erlang:monotonic_time(millisecond)+Ms,[]).
collect(End,Acc)->Wait=max(0,End-erlang:monotonic_time(millisecond)),
    receive
        {push,{log,<<"roller rolls the die: ",_/binary>>=Text}}->collect(End,[{actor,Text}|Acc]);
        {Tag,{push,{log,<<"roller rolls the die: ",_/binary>>=Text}}}->collect(End,[{Tag,Text}|Acc])
    after Wait->Acc end.
carried(P,Id)->{ok,I}=yonder_player:item_by_id(player(P),Id),I.
surface_die(Tid,Id)->[I]=[I||I<-yonder_surface:items(load(Tid)),maps:get(id,I)=:=Id],I.
load(Id)->load(Id,5).
load(Id,N)->case fixture_pg:load_world() of {_,_,Items}->maps:get(Id,Items);
 {rollback,{badmatch,{error,revision_conflict}}} when N>0->timer:sleep(20),load(Id,N-1) end.
pending(P)->maps:get(pending,gen_server:call(yonder_router:player(P),commit_status)).
player(Id)->S=sys:get_state(yonder_router:player(Id),1000),
 [P]=[P||M<-tuple_to_list(S),is_map(M),{ok,P}<-[maps:find(Id,M)],is_map(P),maps:is_key(inventory,P)],P.
set_level(Id,Cell)->sys:replace_state(yonder_router:player(Id),fun(S)->
    list_to_tuple([case is_map(M) andalso maps:is_key(Id,M) of
        true->case maps:get(Id,M) of #{inventory:=_}=P->N=P#{mine_cell=>Cell},yonder_router:publish(N,4.05),M#{Id=>N};_->M end;
        false->M end||M<-tuple_to_list(S)]) end),ok.
complete(Id,F)->Seq=maps:get(action_seq,player(Id)),sys:replace_state(yonder_router:player(Id),fun(S)->F(),{noreply,N}=yonder_world:handle_info({action_complete,Id,Seq},S),N end),ok.
done(A)->receive {push,{action_done,A,Status}}->Status after 10000->error({completion_timeout,A}) end.
no_done()->receive {push,{action_done,1920,_}}->error(premature_completion) after 0->ok end.
flush()->receive {push,_}->flush();{_,{push,_}}->flush() after 0->ok end.
sink(P,Tag)->receive M->P!{Tag,M},sink(P,Tag) end.
await(F)->await(F,700).
await(_,0)->error(await_timeout);
await(F,N)->case F() of true->ok;_->timer:sleep(10),await(F,N-1) end.
stop(Sup)->unlink(Sup),Ref=monitor(process,Sup),exit(Sup,shutdown),receive {'DOWN',Ref,process,Sup,_}->ok after 5000->error(shutdown_timeout) end.

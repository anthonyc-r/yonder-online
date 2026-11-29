#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).

main([Directory])->
 Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
 [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
 {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
 {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
 ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
 File=filename:join(Directory,"craft-project.ymap"),
 Corners=maps:from_list([{{X,Y},{40,grass,20}}||X<-lists:seq(0,32),Y<-lists:seq(0,32)]),
 ok=yonder_map:save(File,#{width=>32,height=>32,spawn=>{10.5,10.5,0.0},corners=>Corners}),
 ok=fixture_pg:prepare(File),
 Hammer=item(mallet,100.0,1.1),Low=item(plank,20.0,2.0),High=item(plank,80.0,2.0),
 Middle=item(plank,60.0,4.0),Nails=item(large_nail,50.0,0.2),Cargo=item(rock,80.0,0.1),
 OtherHammer=item(mallet,100.0,1.1),OtherPlank=item(plank,90.0,2.0),OtherNail=item(large_nail,90.0,0.05),
 seed_player(<<"maker">>,[Hammer,Low,High,Middle,Nails,Cargo]),
 seed_player(<<"helper">>,[OtherHammer,OtherPlank,OtherNail]),
 {ok,Sup}=yonder_sup:start_link(),put(craft_project_sup,Sup),Parent=self(),Sink=spawn(fun()->sink(Parent) end),
 try
  {ok,A,_,_,_,_,_,_}=yonder_world:join(self(),<<"maker">>),
  {ok,B,_,_,_,_,_,_}=yonder_world:join(Sink,<<"helper">>),
  select(A,id(Hammer)),
  %% The base is twenty seconds; exhaustion scales it without a hard cap.
  ok=yonder_world:set_condition(<<"maker">>,stamina,0.0),
  ExhaustedMs=begin_action(A,308,inv(id(Low))),
  true=ExhaustedMs>39000 andalso ExhaustedMs=<40000,
  Cancelled=maps:get(action_seq,player(A)),
  {ok,Stopped}=act(A,0,inv(id(Low))),true=lists:member({action_done,308,1},Stopped),
  yonder_router:player(A)!{action_complete,A,Cancelled},timer:sleep(30),
  []=projects(A),close(2.0,mass(A,id(Low))),close(0.2,mass(A,id(Nails))),
  ok=yonder_world:set_condition(<<"maker">>,stamina,100.0),
  %% At least one craft uses the real wall-clock timer and database commit.
  20000=begin_action(A,308,inv(id(Low))),
  0=done(308),[Started]=projects(A),ProjectId=id(Started),
  check_progress(Started,4,2.05),false=yonder_item:is_container(Started),
  close(0.15,mass(A,id(Nails))),none=yonder_player:item_by_id(player(A),id(Low)),
  true=maps:get(quality,Started)=<21.0,
  {ok,Examined}=act(A,1,inv(ProjectId)),
  true=lists:any(fun({log,T})->binary:match(T,<<"Needs 4 planks and 4 large nails to complete.">>)=/=nomatch;(_)->false end,Examined),
  %% Inventory continuation uses the activated higher-quality stack first.
  select(A,id(High)),20000=begin_action(A,2160,inv(ProjectId)),
  complete(A),0=done(2160),Advanced=carried(A,ProjectId),
  check_progress(Advanced,3,4.10),true=maps:get(quality,Advanced)>maps:get(quality,Started),
  close(0.10,mass(A,id(Nails))),close(4.0,mass(A,id(Middle))),
  none=yonder_player:item_by_id(player(A),id(High)),
  %% Drop preserves identity and exposes the same project to another builder.
  {ok,_}=act(A,2,inv(ProjectId)),GroundProject=load(ProjectId),
  true=maps:get(craft_project,Advanced)=:=maps:get(craft_project,GroundProject),
  assert_parent(ProjectId,null),
  select(A,id(Middle)),select(B,id(OtherPlank)),
  20000=begin_action(A,2160,ground(ProjectId)),
  20000=begin_action(B,2160,ground(ProjectId)),
  %% Both actions captured the same revision. Only the first may spend it.
  complete(A),0=done(2160),check_progress(load(ProjectId),2,6.15),
  complete(B),1=done_b(2160),
  close(2.0,mass(B,id(OtherPlank))),close(0.05,mass(B,id(OtherNail))),
  check_progress(load(ProjectId),2,6.15),
  %% Repeating a delivered timer does not apply a second contribution.
  OldSeq=maps:get(action_seq,player(A)),
  yonder_router:player(A)!{action_complete,A,OldSeq},timer:sleep(30),
  check_progress(load(ProjectId),2,6.15),close(2.0,mass(A,id(Middle))),
  20000=begin_action(B,2160,ground(ProjectId)),complete(B),0=done_b(2160),
  Saved=load(ProjectId),check_progress(Saved,1,8.20),
  SavedProject=maps:get(craft_project,Saved),SavedQuality=maps:get(quality,Saved),SavedDamage=yonder_item:damage(Saved),
  close(2.0,mass(A,id(Middle))),close(0.05,mass(A,id(Nails))),
  none=yonder_player:item_by_id(player(B),id(OtherPlank)),
  none=yonder_player:item_by_id(player(B),id(OtherNail)),
  %% A complete supervisor restart reloads the exact saved bill and QL.
  ok=yonder_world:leave(A),ok=yonder_world:leave(B),
  await(fun()->yonder_router:public(A)=:=none andalso yonder_router:public(B)=:=none end),
  stop(Sup),{ok,Reloaded}=yonder_sup:start_link(),put(craft_project_sup,Reloaded),
  {ok,A,_,_,_,_,_,_}=yonder_world:join(self(),<<"maker">>),
  Restored=load(ProjectId),SavedProject=maps:get(craft_project,Restored),
  SavedQuality=maps:get(quality,Restored),SavedDamage=yonder_item:damage(Restored),
  true=maps:with([tile_x,tile_y,ox,oy],Saved)=:=maps:with([tile_x,tile_y,ox,oy],Restored),
  select(A,id(Middle)),20000=begin_action(A,2160,ground(ProjectId)),
  complete(A),0=done(2160),Finished=load(ProjectId),
  chest=maps:get(type,Finished),ProjectId=id(Finished),
  false=maps:is_key(craft_project,Finished),true=yonder_item:is_container(Finished),
  close(10.25,yonder_item:weight(Finished)),SavedDamage=yonder_item:damage(Finished),
  %% Ordinary chests retain their existing lack of inscription identity.
  false=yonder_item_identity:eligible(Finished),false=maps:is_key(identity,Finished),
  none=yonder_player:item_by_id(player(A),id(Middle)),none=yonder_player:item_by_id(player(A),id(Nails)),
  %% Completion makes the same ground entity usable as an ordinary container.
  {ok,_}=act(A,6,ground(ProjectId)),
  {ok,_}=gen_server:call(yonder_router:player(A),{container_command,A,1,ProjectId,id(Cargo)}),
  [StoredCargo]=yonder_item:contents(load(ProjectId)),true=id(StoredCargo)=:=id(Cargo),
  assert_parent(ProjectId,null),assert_parent(id(Cargo),ProjectId),
  {ok,[{context_menu,7,Actions}]}=yonder_world:context_query(A,7,ground(ProjectId)),
  false=lists:keymember(2160,1,Actions),
  io:format("PASS craft project real 20s timer, exhausted scaling, cancellation and stale timer, inventory and ground contributions, exact selected materials and quality, competing builders, persistent progress after restart, same-ID completion and usable container~n")
 after exit(Sink,kill),stop(get(craft_project_sup)),fixture_pg:close() end.

seed_player(Name,Items)->P=yonder_player:new(Name,{10.5,10.5}),
 fixture_pg:seed_player(P#{inventory=>Items,selected=>0,skills=>maps:map(fun(_,_) ->100.0 end,maps:get(skills,P))}).
item(T,Q,Kg)->(yonder_item:new(fixture_pg:next_item_id(),T,Q,Kg))#{last_decay_ms=>erlang:system_time(millisecond)+600000}.
id(I)->maps:get(id,I).
inv(Id)->{6,0,0,0,Id}.
ground(Id)->{4,0,0,0,Id}.
act(P,A,T)->yonder_world:context_act(P,A,T).
select(P,Id)->{ok,Slot}=yonder_player:item_index(player(P),Id),{ok,_}=yonder_world:select_item(P,Slot),ok.
begin_action(P,A,T)->flush(),sys:replace_state(yonder_router:player(P),fun(S)->seed(),S end),
 {ok,Messages}=act(P,A,T),{action_started,A,Duration,_}=lists:keyfind(action_started,1,Messages),Duration.
projects(P)->[I||#{type:=unfinished_craft}=I<-maps:get(inventory,player(P))].
carried(P,Id)->{ok,I}=yonder_player:item_by_id(player(P),Id),I.
mass(P,Id)->yonder_item:weight(carried(P,Id)).
check_progress(I,Count,Mass)->
 unfinished_craft=maps:get(type,I),CP=maps:get(craft_project,I),
 Count=length(maps:get(bundles,CP)),close(Mass,maps:get(mass,CP)),
 close(Mass,yonder_item:weight(I)),close(maps:get(quality,I),maps:get(quality_mass,CP)/Mass),ok.
seed()->{value,Seed}=lists:search(fun(N)->rand:seed(exsplus,{N,2,3}),rand:uniform()<0.001 end,lists:seq(1,10000)),rand:seed(exsplus,{Seed,2,3}),ok.
load(Id)->load(Id,5).
load(Id,N)->case fixture_pg:load_world() of {_,_,Items}->maps:get(Id,Items);
 {rollback,{badmatch,{error,revision_conflict}}} when N>0->timer:sleep(20),load(Id,N-1) end.
assert_parent(Id,Parent)->{C,W}=get(fixture_pg),{ok,#{container_id:=Parent}}=yonder_pg:execute(C,{get_entity,W,Id}),ok.
close(A,B)->true=abs(A-B)<1.0e-6,ok.
player(Id)->S=sys:get_state(yonder_router:player(Id),1000),
 [P]=[P||M<-tuple_to_list(S),is_map(M),{ok,P}<-[maps:find(Id,M)],is_map(P),maps:is_key(inventory,P)],P.
complete(Id)->Seq=maps:get(action_seq,player(Id)),sys:replace_state(yonder_router:player(Id),fun(S)->
 seed(),{noreply,N}=yonder_world:handle_info({action_complete,Id,Seq},S),N end),ok.
done(A)->receive {push,{action_done,A,Status}}->Status after 30000->error({completion_timeout,A}) end.
done_b(A)->receive {b,{push,{action_done,A,Status}}}->Status after 10000->error({helper_completion_timeout,A}) end.
flush()->receive {push,_}->flush();{b,{push,_}}->flush() after 0->ok end.
sink(P)->receive M->P!{b,M},sink(P) end.
await(F)->await(F,1000).
await(_,0)->error(await_timeout);
await(F,N)->case F() of true->ok;_->timer:sleep(10),await(F,N-1) end.
stop(Sup)->unlink(Sup),Ref=monitor(process,Sup),exit(Sup,shutdown),receive {'DOWN',Ref,process,Sup,_}->ok after 5000->error(shutdown_timeout) end.

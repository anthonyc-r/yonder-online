#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory])->
 Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
 [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
 {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
 {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
 ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
 File=filename:join(Directory,"vessel-drinking.ymap"),
 Corners=maps:from_list([{{X,Y},{40,grass,20}}||X<-lists:seq(0,32),Y<-lists:seq(0,32)]),
 ok=yonder_map:save(File,#{width=>32,height=>32,spawn=>{10.5,10.5,0.0},corners=>Corners}),ok=fixture_pg:prepare(File),
 Cup=filled(wooden_cup,0.25),Cid=maps:get(id,Cup),[Water]=yonder_item:contents(Cup),Wid=maps:get(id,Water),
 Tiny=water(0.000001),Other=water(0.000003),Rows=(item(wooden_cup))#{contents=>[water(0.1),Tiny,Other]},Rid=maps:get(id,Rows),
 Skin=filled(waterskin,2.5),Sid=maps:get(id,Skin),
 Pick=at(filled(wooden_cup,0.25)),Pid=maps:get(id,Pick),
 Shared=at(filled(wooden_cup,0.25)),Gid=maps:get(id,Shared),
 Fault=at(filled(wooden_cup,0.25)),Fid=maps:get(id,Fault),Chair=at(item(chair)),ChairId=maps:get(id,Chair),
 [ok=fixture_pg:save_ground_item(I)||I<-[Pick,Shared,Fault,Chair]],
 ok=fixture_pg:seed_player((yonder_player:new(<<"a">>,{10.5,10.5}))#{inventory=>[Cup,Rows,Skin],selected=>0}),
 ok=fixture_pg:seed_player(yonder_player:new(<<"b">>,{10.5,10.5})),
 {ok,Sup}=yonder_sup:start_link(),put(drink_sup,Sup),Parent=self(),SB=spawn(fun()->sink(Parent) end),
 try
  {ok,A,_,_,_,_,_,_}=yonder_world:join(self(),<<"a">>),{ok,B,_,_,_,_,_,_}=yonder_world:join(SB,<<"b">>),
  ok=yonder_world:set_condition(<<"a">>,thirst,80.0),menu(A,inv(Cid)),menu(A,ground(Gid)),
  %% Carried drinking uses real condition ticks, with exact partial cancellation.
  {ok,_}=act(A,1930,ground(ChairId)),0=done(1930),sitting=yonder_rest:mode(player(A)),
  begin_drink(A,inv(Cid)),await(fun()->carried_volume(A,Cid)<0.25 end),sitting=yonder_rest:mode(player(A)),
  {ok,_}=act(A,0,inv(Cid)),1=done(1946),V=carried_volume(A,Cid),true=V>0 andalso V<0.25,
  assert_parent(Wid,Cid),assert_parent(Cid,maps:get(entity_id,player(A))),
  begin_drink(A,inv(Cid)),complete(A,fun()->ok end),0=done(1946),
  +0.0=carried_volume(A,Cid),assert_deleted(Wid),{ok,_}=yonder_player:item_by_id(player(A),Cid),
  %% The row target selects that identity even when another row comes first.
  {ok,_}=act(A,6,inv(Rid)),menu(A,contained(maps:get(id,Tiny))),
  {ok,_}=act(A,920,contained(maps:get(id,Tiny))),
  begin_drink(A,contained(maps:get(id,Tiny))),complete(A,fun()->ok end),0=done(1946),
  none=maps:get(selected_water,player(A)),assert_deleted(maps:get(id,Tiny)),
  {ok,RowsAfter}=yonder_player:item_by_id(player(A),Rid),
  [First,OtherAfter]=yonder_item:contents(RowsAfter),0.1=yonder_item:weight(First),
  true=maps:get(id,OtherAfter)=:=maps:get(id,Other),0.000003=yonder_item:weight(OtherAfter),
  %% Cancellation waits for a pending sip; no hydration is granted before save.
  ok=yonder_world:set_condition(<<"a">>,thirst,80.0),begin_drink(A,inv(Sid)),
  await(fun()->pending(A)=:=0 end),ok=sys:suspend(yonder_db_pool),
  Cancel=try
   await(fun()->pending(A)>0 end),2.5=carried_volume(A,Sid),true=thirst(A)>=79.99,
   Ref=gen_server:send_request(yonder_router:player(A),{context_act,A,0,inv(Sid)}),
   timer:sleep(50),no_done(),2.5=carried_volume(A,Sid),Ref
  after ok=sys:resume(yonder_db_pool) end,
  {reply,{ok,_}}=gen_server:wait_response(Cancel,5000),1=done(1946),SavedSkin=carried_volume(A,Sid),true=SavedSkin>0 andalso SavedSkin<2.5,
  true=thirst(A)<80.0,
  %% Moving stops a ground drink, retaining exactly the committed water left.
  begin_drink(A,ground(Fid)),await(fun()->volume(Fid)<0.25 end),
  yonder_world:move(A,0.0,1,0),1=done(1946),yonder_world:move(A,0.0,0,0),
  FV=volume(Fid),true=FV>0 andalso FV<0.25,
  %% Taking a vessel while another actor drinks invalidates the source.
  begin_drink(A,ground(Pid)),{ok,_}=act(B,5,ground(Pid)),1=done(1946),
  assert_parent(Pid,maps:get(entity_id,player(B))),none=maps:get(busy,player(A)),
  true=is_reference(maps:get(condition_timer,player(A))),
  %% Two drinkers cannot restore one another's previous water mass.
  ok=yonder_world:set_condition(<<"b">>,thirst,80.0),
  begin_drink(A,ground(Gid)),{ok,_}=act(B,1946,ground(Gid)),
  complete(A,fun()->ok end),0=done(1946),await(fun()->maps:get(busy,player(B))=:=none end),
  +0.0=volume(Gid),true=thirst(B)>=79.99,
  %% A failed commit grants neither hydration nor a source debit.
  ok=yonder_world:set_condition(<<"a">>,thirst,80.0),begin_drink(A,ground(Fid)),
  {ok,Before}=fixture_pg:load_player(<<"a">>),BeforeWater=volume(Fid),H=thirst(A),
  complete(A,fun()->fixture_pg:fault_player(<<"a">>) end),1=done(1946),
  BeforeWater=volume(Fid),true=thirst(A)>=H-0.01,ok=fixture_pg:save_player(Before#{username=><<"a">>}),
  begin_drink(A,ground(Fid)),complete(A,fun()->ok end),0=done(1946),+0.0=volume(Fid),
  %% Empty vessels and precise unrelated rows survive a full server restart.
  ok=yonder_world:leave(A),ok=yonder_world:leave(B),await(fun()->yonder_router:public(A)=:=none andalso yonder_router:public(B)=:=none end),
  stop(Sup),{ok,Reloaded}=yonder_sup:start_link(),put(drink_sup,Reloaded),
  {ok,A,_,_,_,_,_,_}=yonder_world:join(self(),<<"a">>),+0.0=carried_volume(A,Cid),
  SavedSkin=carried_volume(A,Sid),+0.0=volume(Fid),+0.0=volume(Gid),
  {ok,Restored}=yonder_player:item_by_id(player(A),Rid),[RestoredFirst,RestoredOther]=yonder_item:contents(Restored),
  0.1=yonder_item:weight(RestoredFirst),0.000003=yonder_item:weight(RestoredOther),
  io:format("PASS vessel drinking carried/ground/row menus, progressive cancellation, pending saves, empty vessels, exact tiny rows, selection cleanup, movement, pickup, shared source, storage failure and restart~n")
 after exit(SB,kill),stop(get(drink_sup)),fixture_pg:close() end.
item(T)->yonder_item:new(fixture_pg:next_item_id(),T,80.0).
water(Kg)->(item(water))#{weight=>Kg}.
filled(T,Kg)->(item(T))#{contents=>[water(Kg)]}.
at(C)->C#{tile_x=>10,tile_y=>10,ox=>0.5,oy=>0.5}.
inv(Id)->{6,0,0,0,Id}.
ground(Id)->{4,0,0,0,Id}.
contained(Id)->{9,0,0,0,Id}.
act(P,A,T)->yonder_world:context_act(P,A,T).
menu(P,T)->{ok,[{context_menu,9,As}]}=yonder_world:context_query(P,9,T),true=lists:keymember(1946,1,As).
begin_drink(P,T)->flush(),{ok,Ms}=act(P,1946,T),{action_started,1946,Duration,_}=lists:keyfind(action_started,1,Ms),true=Duration>0.
carried_volume(P,Cid)->{ok,C}=yonder_player:item_by_id(player(P),Cid),yonder_water:volume(C).
volume(Id)->yonder_water:volume(load(Id)).
thirst(P)->maps:get(thirst,maps:get(condition,player(P))).
pending(P)->maps:get(pending,gen_server:call(yonder_router:player(P),commit_status)).
load(Id)->load(Id,5).
load(Id,N)->case fixture_pg:load_world() of {_,_,Items}->maps:get(Id,Items);
 {rollback,{badmatch,{error,revision_conflict}}} when N>0->timer:sleep(20),load(Id,N-1) end.
assert_parent(Id,Parent)->{C,W}=get(fixture_pg),{ok,#{container_id:=Parent}}=yonder_pg:execute(C,{get_entity,W,Id}),ok.
assert_deleted(Id)->{C,W}=get(fixture_pg),{ok,#{deleted:=true}}=yonder_pg:execute(C,{get_entity,W,Id}),ok.
player(Id)->S=sys:get_state(yonder_router:player(Id),1000),
 [P]=[P||M<-tuple_to_list(S),is_map(M),{ok,P}<-[maps:find(Id,M)],is_map(P),maps:is_key(inventory,P)],P.
complete(Id,F)->Seq=maps:get(action_seq,player(Id)),sys:replace_state(yonder_router:player(Id),fun(S)->F(),{noreply,N}=yonder_world:handle_info({action_complete,Id,Seq},S),N end),ok.
done(A)->receive {push,{action_done,A,Status}}->Status after 10000->error({completion_timeout,A}) end.
no_done()->receive {push,{action_done,1946,_}}->error(premature_completion) after 0->ok end.
flush()->receive {push,_}->flush() after 0->ok end.
sink(P)->receive M->P!{b,M},sink(P) end.
await(F)->await(F,700).
await(_,0)->error(await_timeout);
await(F,N)->case F() of true->ok;_->timer:sleep(10),await(F,N-1) end.
stop(Sup)->unlink(Sup),Ref=monitor(process,Sup),exit(Sup,shutdown),receive {'DOWN',Ref,process,Sup,_}->ok after 5000->error(shutdown_timeout) end.

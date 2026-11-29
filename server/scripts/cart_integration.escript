#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory])->
 Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
 [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
 {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
 {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
 ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
 File=filename:join(Directory,"cart.ymap"),Corners=maps:from_list([{{X,Y},{40,grass,20}}||X<-lists:seq(0,288),Y<-lists:seq(0,32)]),
 ok=yonder_map:save(File,#{width=>288,height=>32,spawn=>{255.9,10.5,0.0},corners=>Corners}),ok=fixture_pg:prepare(File),
 Cart=at(item(handcart)),Cid=maps:get(id,Cart),Cargo=(item(rock))#{weight=>250.0},Gid=maps:get(id,Cargo),
 ok=fixture_pg:save_ground_item(Cart),
 ok=fixture_pg:seed_player((yonder_player:new(<<"carter">>,{255.9,10.5}))#{inventory=>[Cargo]}),
 ok=fixture_pg:seed_player((yonder_player:new(<<"bystander">>,{255.9,10.5}))#{inventory=>[]}),
 {ok,Sup}=yonder_sup:start_link(),put(cart_sup,Sup),Sink=spawn(fun sink/0),
 try
  {ok,A,_,_,_,_,_,_}=yonder_world:join(self(),<<"carter">>),{ok,B,_,_,_,_,_,_}=yonder_world:join(Sink,<<"bystander">>),
  {ok,_}=act(A,6,{4,0,0,0,Cid}),
  {ok,_}=gen_server:call(yonder_router:player(A),{container_command,A,1,Cid,Gid}),
  assert_parent(Gid,Cid),{ok,_}=act(A,5,{4,0,0,0,Cid}),
  Cid=yonder_cart:id(player(A)),assert_parent(Cid,null),assert_parent(Gid,Cid),
  none=yonder_player:item_by_id(player(A),Cid),
  {error,_}=act(B,5,{4,0,0,0,Cid}),
  0=round(maps:get(kg,yonder_strength:load(player(A)))),
  X=maps:get(x,player(A)),
  [begin yonder_world:move(A,math:pi()/2,1,0),timer:sleep(75),session_messages() end||_<-lists:seq(1,48)],
  yonder_world:move(A,math:pi()/2,0,0),await(fun()->maps:get(x,player(A))>X+0.5 end),
  await(fun()->{_,_,Ground}=fixture_pg:load_world(),Moving=maps:get(Cid,Ground),maps:get(tile_x,Moving)>=256 end),
  assert_parent(Cid,null),assert_parent(Gid,Cid),
  %% Park at the visible trailing pose, retaining the same cargo identities.
  {ok,_}=act(A,5,{4,0,0,0,Cid}),0=yonder_cart:id(player(A)),
  {_,_,Items}=fixture_pg:load_world(),Parked=maps:get(Cid,Items),[Kept]=yonder_item:contents(Parked),
  Gid=maps:get(id,Kept),250.0=yonder_item:weight(Kept),assert_parent(Gid,Cid),
  true=maps:get(tile_x,Parked)+maps:get(ox,Parked)<maps:get(x,player(A)),
  {ok,_}=act(A,5,{4,0,0,0,Cid}),
  assert_parent(Cid,null),
  ok=yonder_world:leave(A),ok=yonder_world:leave(B),await(fun()->yonder_router:public(A)=:=none andalso yonder_router:public(B)=:=none end),
  stop(Sup),{ok,Reloaded}=yonder_sup:start_link(),put(cart_sup,Reloaded),
  {ok,A,_,_,_,_,_,_}=yonder_world:join(self(),<<"carter">>),
  %% A clean logout lets go of the handles; the durable cart stays in the world.
  0=yonder_cart:id(player(A)),
  assert_parent(Cid,null),assert_parent(Gid,Cid),0=round(maps:get(kg,yonder_strength:load(player(A)))),
  {ok,_}=act(A,6,{4,0,0,0,Cid}),{ok,_}=act(A,5,{9,0,0,0,Gid}),
  250=round(maps:get(kg,yonder_strength:load(player(A)))),assert_parent(Gid,A),
  {ok,_}=gen_server:call(yonder_router:player(A),{container_command,A,1,Cid,Gid}),
  0=round(maps:get(kg,yonder_strength:load(player(A)))),assert_parent(Gid,Cid),
  io:format("PASS cart live loading, exclusive ownership, world ownership, movement, stopping, restart and unloading~n")
 after exit(Sink,kill),stop(get(cart_sup)),fixture_pg:close() end.
item(T)->(yonder_item:new(fixture_pg:next_item_id(),T,80.0))#{last_decay_ms=>erlang:system_time(millisecond)+600000}.
at(I)->I#{tile_x=>255,tile_y=>10,ox=>0.9,oy=>0.5}.
act(P,A,T)->yonder_world:context_act(P,A,T).
player(Id)->S=sys:get_state(yonder_router:player(Id),1000),
 [P]=[P||M<-tuple_to_list(S),is_map(M),{ok,P}<-[maps:find(Id,M)],is_map(P),maps:is_key(inventory,P)],P.
assert_parent(Id,Parent)->{C,W}=get(fixture_pg),{ok,#{container_id:=Parent}}=yonder_pg:execute(C,{get_entity,W,Id}),ok.
await(F)->await(F,1000).
await(_,0)->error(await_timeout);
await(F,N)->session_messages(),case F() of true->ok;_->timer:sleep(10),await(F,N-1) end.
session_messages()->receive
 {handoff_prepare,Owner,Id,Ticket}->Owner!{handoff_ready,Id,self(),Ticket},session_messages();
 {handoff_saved,_,_,Stream,Acked}->
  {ok,Id,_,_,_,_,_,_}=yonder_world:join(self(),<<"carter">>),
  gen_server:cast(yonder_router:player(Id),{resume_handoff,Id,self(),Acked,none,Stream}),session_messages();
 _->session_messages()
 after 0->ok end.
sink()->receive _->sink() end.
stop(Sup)->unlink(Sup),Ref=monitor(process,Sup),exit(Sup,shutdown),receive {'DOWN',Ref,process,Sup,_}->ok after 5000->error(shutdown_timeout) end.

#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory])->
 Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
 [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
 {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
 {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
 ok=application:load(yonder),{ok,_}=application:ensure_all_started(crypto),
 File=filename:join(Directory,"join-ids.ymap"),Corners=maps:from_list([{{X,Y},{40,grass,20}}||X<-lists:seq(0,32),Y<-lists:seq(0,32)]),
 ok=yonder_map:save(File,#{width=>32,height=>32,spawn=>{10.5,10.5,0.0},corners=>Corners}),ok=fixture_pg:prepare(File),
 ok=fixture_pg:seed_player(yonder_player:new(<<"existing">>,{10.5,10.5})),
 {C,W}=get(fixture_pg),{ok,created}=yonder_pg:execute(C,{create_account,<<"newcomer">>,<<0:128>>,<<0:256>>}),
 not_found=yonder_pg:execute(C,{load_player,W,1,<<"newcomer">>,{10.5,10.5},none}),
 not_found=yonder_pg:execute(C,{get_player_identity,W,1,<<"newcomer">>}),
 {ok,Sup}=yonder_sup:start_link(),Sink=spawn(fun sink/0),
 try
  Owner=whereis(yonder_world),empty_pools(Owner),
  %% Existing characters load successfully even with no allocatable IDs.
  {ok,A,_,_,_,_,_,_}=yonder_world:join(self(),<<"existing">>),
  {[],[],#{}}=pools(Owner),{ok,Empty}=fixture_pg:load_player(<<"existing">>),[]=maps:get(inventory,Empty),
  %% A real first join waits for bounded asynchronous refill, then atomically
  %% creates its single character and eleven starter child identities.
  {ok,B,_,_,_,_,_,_}=yonder_world:join(Sink,<<"newcomer">>),
  {ok,New}=fixture_pg:load_player(<<"newcomer">>),B=maps:get(entity_id,New),Kit=maps:get(inventory,New),11=length(Kit),
  [metal_axe,metal_pickaxe,metal_shovel,candle,candle,candle,fire_drill,crafting_knife,compass,rope,book]=[maps:get(type,I)||I<-Kit],
  [Rope]=[I||I<-Kit,maps:get(type,I)=:=rope],1.0=maps:get(weight,Rope),0=yonder_item:damage(Rope),
  10.0=maps:get(mind,maps:get(skills,New)),10.0=maps:get(strength,maps:get(skills,New)),
  [Book]=[I||I<-Kit,maps:get(type,I)=:=book],
  {ok,Page}=yonder_pg:execute(C,{document_read,W,1,maps:get(id,Book),1}),
  Text=maps:get(text,Page),true=byte_size(Text)>1000,
  {Text,<<>>}=yonder_documents:read(Page,maps:get(characters,maps:get(document,Book)),0.0,B),
  KitIds=[maps:get(id,I)||I<-Kit],11=length(lists:usort(KitIds)),
  [begin ExpectedQl=case maps:get(type,I) of book->100.0;_->10.0 end,ExpectedQl=maps:get(quality,I),{ok,#{container_id:=B}}=yonder_pg:execute(C,{get_entity,W,maps:get(id,I)}) end||I<-Kit],
  {ok,_,[{1}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_player_identity WHERE world_id=$1 AND username=$2",[W,<<"newcomer">>]),
  {error,<<"Already online">>}=yonder_world:join(self(),<<"newcomer">>),
  %% Reconnecting that same character neither replaces nor duplicates gear.
  ok=yonder_world:leave(B),await(fun()->yonder_router:public(B)=:=none end),empty_pools(Owner),
  {ok,B,_,_,_,_,_,_}=yonder_world:join(Sink,<<"newcomer">>),{[],[],#{}}=pools(Owner),
  {ok,Reloaded}=fixture_pg:load_player(<<"newcomer">>),KitIds=[maps:get(id,I)||I<-maps:get(inventory,Reloaded)],
  [ReloadedRope]=[I||I<-maps:get(inventory,Reloaded),maps:get(type,I)=:=rope],
  RopeState=maps:with([id,type,weight,quality,damage],Rope),
  RopeState=maps:with([id,type,weight,quality,damage],ReloadedRope),
  {ok,_,[{12}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_entities WHERE world_id=$1 AND (id=$2 OR container_id=$2) AND NOT deleted",[W,B]),
  ok=yonder_world:leave(A),ok=yonder_world:leave(B),
  io:format("PASS allocation-free existing/reconnecting joins with empty caches, missing identity read without creation, asynchronous first-account refill, one character and eleven stable starter identities including one kilogram of rope~n")
 after exit(Sink,kill),stop(Sup),fixture_pg:close() end.
empty_pools(Pid)->sys:replace_state(Pid,fun(S)->
    #{allocations:=Pending}=get(yonder_store_pg),0=map_size(Pending),
    put({yonder_store_pg,ids,item},[]),put({yonder_store_pg,ids,player},[]),S end),ok.
pools(Pid)->{dictionary,D}=process_info(Pid,dictionary),
    C=proplists:get_value(yonder_store_pg,D),{proplists:get_value({yonder_store_pg,ids,item},D),
      proplists:get_value({yonder_store_pg,ids,player},D),maps:get(allocations,C)}.
sink()->receive _->sink() end.
await(F)->await(F,700).
await(_,0)->error(await_timeout);
await(F,N)->case F() of true->ok;_->timer:sleep(10),await(F,N-1) end.
stop(Sup)->unlink(Sup),Ref=monitor(process,Sup),exit(Sup,shutdown),receive {'DOWN',Ref,process,Sup,_}->ok after 5000->error(shutdown_timeout) end.

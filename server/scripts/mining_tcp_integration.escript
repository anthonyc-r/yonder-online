#!/usr/bin/env escript
%%! +S 4:4
-mode(compile).
main([Directory])->main([Directory,"flat"]);
main([Directory,Terrain])->
 Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
 [code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
 {ok,fixture_pg,Code}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
 {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Code),
 ok=application:load(yonder),application:set_env(yonder,port,0),application:set_env(yonder,mining,#{enabled=>true}),
 Offset=case Terrain of "steep"->1;"flat"->0 end,
 Corners=maps:from_list([{{X,Y},{1000+Offset*min(1,max(0,Y-253))*80,rock,1000}}
    ||X<-lists:seq(0,64),Y<-lists:seq(0,512)]),
 Path=filename:join(Directory,"mining.ymap"),
 ok=yonder_map:save(Path,#{width=>64,height=>512,spawn=>{10.5,252.8,0.0},corners=>Corners}),ok=fixture_pg:prepare(Path),
 [ok=fixture_pg:seed_player((yonder_player:new(U,{10.5,252.8}))#{inventory=>[yonder_item:new(fixture_pg:next_item_id(),metal_pickaxe,100.0)],selected=>0})||U<-[<<"alice">>,<<"bob">>]],
 Now=erlang:system_time(millisecond),Ids=[fixture_pg:next_item_id()||_<-lists:seq(0,6)],
 [begin
  Links=maps:from_list((case N of 0->[];_->[{2,lists:nth(N,Ids)}] end)++(case N of 6->[];_->[{0,lists:nth(N+2,Ids)}] end)),
  I=#{id=>lists:nth(N+1,Ids),type=>mine_section,material=>stone,quality=>1.0,weight=>1.0,damage=>0,fixed=>true,
   tile_x=>10,tile_y=>253+N,ox=>0.5,oy=>0.5,mining=>#{floor=>100.0-min(max(0,N-Offset),4),
   rise=>case N>=Offset andalso N<4+Offset of true->-1;false->0 end,
   dir=>0,entrance=>N<4+Offset,geological=>{10,253+N,24},mineral=>rock,quality=>100.0,remaining=>0,status=>open,
   links=>Links,support_until=>Now+86400000,collapse_at=>Now+87000000}},ok=fixture_pg:save_ground_item(I)
 end||N<-lists:seq(0,6)],
 {ok,_}=application:ensure_all_started(yonder),
 try
  {A,Aid}=login(<<"alice">>),{B,Bid}=login(<<"bob">>),
  %% Both real TCP sessions enter the same opening with ordinary movement input.
  travel(A,Aid,1,257.2),travel(B,Bid,1,255.2),
  #{mine_cell:=AC,z:=AZ}=yonder_router:public(Aid),true=AC>0,true=AZ<99.0,
  #{mine_cell:=BC,z:=BZ}=yonder_router:public(Bid),true=BC>0,true=BZ<100.0,
  %% Surface actions and objects on another floor are rejected by the server.
  {error,_}=yonder_world:context_act(Aid,4,{1,10,257,0,0}),
  {ok,[{context_menu,7,Menu}]}=yonder_world:context_query(Aid,7,{10,10,257,4,AC}),
  true=lists:keymember(710,1,Menu),
  %% Reconnect restores the underground floor rather than snapping to terrain.
  gen_tcp:close(A),wait(fun()->yonder_router:public(Aid)=:=none end),
  {A2,Aid}=login(<<"alice">>),#{mine_cell:=AC,z:=AZ2}=yonder_router:public(Aid),true=abs(AZ2-AZ)<0.1,
  %% Walking backward leaves via the physical entrance.
  travel(A2,Aid,-1,252.8),#{mine_cell:=0}=yonder_router:public(Aid),
  gen_tcp:close(A2),gen_tcp:close(B),
  io:format("PASS mining two TCP clients: walk in, descend, prospect menu, surface isolation, regional handoff, reconnect, walk out~n")
 after application:stop(yonder),fixture_pg:close() end.
travel(S,Id,Fwd,Target)->travel(S,Id,Fwd,Target,1,500).
travel(_,_,_,_,_,0)->error(movement_timeout);
travel(S,Id,Fwd,Target,Seq,N)->
 case yonder_router:public(Id) of
 none->timer:sleep(40),travel(S,Id,Fwd,Target,Seq,N-1);
 #{y:=Y}->
 Done=case Fwd of 1->Y>=Target;_->Y=<Target end,
 case Done of true->gen_tcp:send(S,yonder_proto:encode_client({move_intent,Seq,0.0,0,0}));false->
  ok=gen_tcp:send(S,yonder_proto:encode_client({move_intent,Seq,0.0,Fwd,0})),timer:sleep(40),travel(S,Id,Fwd,Target,Seq+1,N-1) end end.

login(User)->
    {ok,S}=gen_tcp:connect({127,0,0,1},ranch:get_port(yonder_tcp),[binary,{active,false}],2000),
    ok=gen_tcp:send(S,[yonder_proto:encode_client({handshake,yonder_proto:protocol_version()}),yonder_proto:encode_client({login,User,<<"fixture">>})]),
    <<101:16/little,Id:64/little,_/binary>>=next_type(S,101),next_type(S,126),{S,Id}.
next_type(S,Type)->
    {ok,<<N:32/little>>}=gen_tcp:recv(S,4,5000),{ok,B}=gen_tcp:recv(S,N,5000),
    case B of
        <<130:16/little,Seq:32/little,_/binary>>->
            Previous=case get({ack,S}) of undefined->none; Old->Old end,
            true=yonder_motion:newer(Seq,Previous),put({ack,S},Seq);
        _->ok end,
    case B of <<Type:16/little,_/binary>>->B; _->next_type(S,Type) end.
wait(F)->wait(F,300).
wait(_,0)->error(wait_timeout);
wait(F,N)->case F() of true->ok; _->timer:sleep(10),wait(F,N-1) end.

#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true=code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
    ok=application:load(yonder),{ok,Modules}=application:get_key(yonder,modules),ok=code:ensure_modules_loaded(Modules),
    {ok,_}=application:ensure_all_started(crypto),
    Corners=maps:from_list([{{X,Y},{20,dirt,0}}||X<-lists:seq(0,128),Y<-lists:seq(0,128)]),
    %% A dense neighbouring forest shares collision chunks with the refuge.
    %% Real worlds must load these bounded pages without a query per tree.
    Trees=maps:from_list([{X*128+Y,#{id=>X*128+Y,type=>0,stage=>2,tile_x=>X,tile_y=>Y,
      ox=>0.5,oy=>0.5,yaw=>0,scale=>128}}||X<-lists:seq(32,47),Y<-lists:seq(32,63)]),
    File=filename:join(Directory,"refuge.ymap"),ok=yonder_map:save(File,#{width=>128,height=>128,spawn=>{64.0,64.0,0.0},corners=>Corners,trees=>Trees}),
    ok=fixture_pg:prepare(File),application:set_env(yonder,starter_refuge,auto),{C,W}=get(fixture_pg),Now=erlang:system_time(millisecond),
    tx(fun()->yonder_civic_refuge_pg:bootstrap(C,W,Now) end),
    {ok,[F]}=yonder_civic_pg:page(C,W,10,0),8=length(maps:get(guards,F)),
    {ok,Ts}=yonder_civic_pg:page(C,W,2,0),4=length(Ts),[4=length(maps:get(guards,T))||T<-Ts],
    tx(fun()->yonder_civic_refuge_pg:bootstrap(C,W,Now) end),{ok,[F]}=yonder_civic_pg:page(C,W,10,0),
    View=tx(fun()->yonder_civic_refuge_pg:local_world(C,W,{64,64},16) end),
    512=length([I||I<-maps:values(maps:get(items,View)),maps:get(tile_x,I)>=32,maps:get(tile_x,I)=<47]),
    TraderId=maps:get(trader,F),
    #{type:=settlement_trader,fixed:=true}=maps:get(TraderId,maps:get(items,View)),
    %% Upgrade an existing starter town that predates traders without duplication.
    tx(fun()->yonder_civic_pg:save(C,W,maps:remove(trader,F)),
        [{TR,_}]=yonder_civic_guard_pg:entities(C,W,[TraderId]),yonder_civic_guard_pg:save_item(C,W,TR,gone),
        yonder_civic_refuge_pg:bootstrap(C,W,Now) end),
    {ok,[WithTrader]}=yonder_civic_pg:page(C,W,10,0),NewTraderId=maps:get(trader,WithTrader),true=NewTraderId=/=TraderId,
    tx(fun()->yonder_civic_refuge_pg:bootstrap(C,W,Now) end),{ok,[WithTrader]}=yonder_civic_pg:page(C,W,10,0),
    true=map_size(maps:get(expansion_walls,View))>80,
    false=maps:is_key({h,64,50},maps:get(expansion_walls,View)),
    io:format("PASS refuge bootstrap, initial garrisons, physical walls, entrances and idempotence~n"),
    %% Only the attacked home raises an alarm; unalarmed neighbours lend real guards.
    tx(fun()->yonder_civic_guard_pg:alarm(C,W,0,assault,1,{64,64},Now),
      Current=yonder_civic_pg:get(C,W,refuge,maps:get(id,F)),yonder_civic_guard_pg:garrison(C,W,Current,Now,true) end),
    {ok,Ds}=yonder_civic_pg:page(C,W,11,0),4=length(Ds),
    [begin H=yonder_civic_pg:get(C,W,tower,maps:get(home_id,D)),true=lists:member(maps:get(id,D),maps:get(guards,H)) end||D<-Ds],
    %% Repeated alarms cannot duplicate deployments or consume more home slots.
    tx(fun()->Current=yonder_civic_pg:get(C,W,refuge,maps:get(id,F)),yonder_civic_guard_pg:garrison(C,W,Current,Now+1000,true) end),
    {ok,Ds}=yonder_civic_pg:page(C,W,11,0),
    %% An empty scene still uses the same collision route, never teleportation.
    [D|_]=Ds,[{_,I}]=yonder_civic_guard_pg:entities(C,W,[maps:get(id,D)]),
    New=yonder_animal_sim:travel(View,I,{64.0,64.0},Now+250),
    false=yonder_animal:position(I)=:=yonder_animal:position(New),
    false=yonder_animal:position(New)=:={64.0,64.0},
    %% Alarm expiry recalls survivors. Restarted missions keep the same guard IDs.
    tx(fun()->yonder_civic_guard_pg:deployment(C,W,D,Now+180001) end),
    #{phase:=returning}=yonder_civic_pg:get(C,W,deployment,maps:get(id,D)),
    io:format("PASS bounded reinforcements, reserved slots, physical travel and recall~n"),
    %% Two walls enclosing a guard are real barriers even without observers.
    Locked=View#{walls=>#{{v,54,53}=>wooden_wall,{v,55,53}=>wooden_wall,{h,54,53}=>wooden_wall,{h,54,54}=>wooden_wall},expansion_walls=>#{}},
    Enclosed=yonder_animal:locate(I,{54.5,53.5}),
    Stayed=lists:foldl(fun(N,G)->yonder_animal_sim:travel(Locked,G,{64.0,64.0},Now+N*250) end,Enclosed,lists:seq(1,20)),
    {LX,LY}=yonder_animal:position(Stayed),true=LX>54 andalso LX<55 andalso LY>53 andalso LY<54,
    io:format("PASS unobserved movement respects closed structural barriers~n"),
    %% Quiet neutral repair restores the original walls without duplicate IDs.
    [Wall|_]=maps:get(walls,F),[{Row,_}]=yonder_civic_guard_pg:entities(C,W,[maps:get(id,Wall)]),
    tx(fun()->yonder_civic_guard_pg:save_item(C,W,Row,gone) end),
    tx(fun()->R=yonder_civic_pg:get(C,W,refuge,maps:get(id,F)),yonder_civic_refuge_pg:tick(C,W,R,Now+1800001) end),
    Fixed=tx(fun()->yonder_civic_refuge_pg:local_world(C,W,{64,64},16) end),
    true=maps:is_key(maps:get(edge,Wall),maps:get(expansion_walls,Fixed)),
    io:format("PASS quiet refuge repairs~n"),
    live_conquest(C,W,F,Ts).
tx(F)->{C,_}=get(fixture_pg),epgsql:with_transaction(C,fun(_)->F() end,#{ensure_committed=>true,reraise=>true}).

live_conquest(C,W,F,Ts)->
    {ok,Sup}=yonder_sup:start_link(),try
      ready(120),ok=sys:suspend(yonder_civic_service),
      Now=erlang:system_time(millisecond),
      %% A persisted deployment sleeps without interest, then resumes locally.
      {ok,[D|_]}=yonder_civic_pg:page(C,W,11,0),
      H=yonder_civic_pg:get(C,W,tower,maps:get(home_id,D)),
      [{_,Old}]=yonder_civic_guard_pg:entities(C,W,[maps:get(id,D)]),
      tx(fun()->R=yonder_civic_pg:get(C,W,refuge,maps:get(id,F)),yonder_civic_pg:save(C,W,R#{alarm_until=>Now+180000}),
        Fresh=D#{phase=>outbound,until=>Now+300000,x=>maps:get(x,F),y=>maps:get(y,F),retire=>false},
        yonder_civic_guard_pg:deployment(C,W,Fresh,Now+500) end),
      [{_,Sleeping}]=yonder_civic_guard_pg:entities(C,W,[maps:get(id,D)]),
      true=yonder_animal:position(Old)=:=yonder_animal:position(Sleeping),
      {GX,GY}=yonder_animal:position(Old),
      yonder_simulation_interest:with_scope(W,[{floor(GX/32),floor(GY/32)}],fun()->
        tx(fun()->Fresh=D#{phase=>outbound,until=>Now+300000,x=>maps:get(x,F),y=>maps:get(y,F),retire=>false},
          yonder_civic_guard_pg:deployment(C,W,Fresh,Now+500) end)
      end),
      [{_,Moved}]=yonder_civic_guard_pg:entities(C,W,[maps:get(id,D)]),
      true=yonder_animal:position(Old)=/=yonder_animal:position(Moved),
      true=lists:member(maps:get(id,D),maps:get(guards,H)),
      %% Real public occupants drive the ordinary capture hold.
      Sid=900001,OtherSid=900002,Actor=900003,
      S=#{kind=>settlement,id=>Sid,parent=>0,x=>20,y=>20,radius=>16,leader=>Actor,name=><<"Captors">>,population=>0,guards=>[],due=>9223372036854775807},
      tx(fun()->yonder_civic_pg:save(C,W,S),yonder_civic_pg:save(C,W,S#{id=>OtherSid,x=>110,y=>110,name=><<"Other captors">>}),
        yonder_civic_pg:save(C,W,(yonder_civic:person(Actor,Now))#{parent=>Sid}),
        [begin [{Row,_}]=yonder_civic_guard_pg:entities(C,W,[Id]),yonder_civic_guard_pg:save_item(C,W,Row,gone) end||Id<-maps:get(guards,F)++[maps:get(id,Deployment)||Deployment<-element(2,yonder_civic_pg:page(C,W,11,0))]],
        [D0|_]=Ts,yonder_civic_pg:save(C,W,D0#{parent=>OtherSid}),
        Current=yonder_civic_pg:get(C,W,refuge,maps:get(id,F)),yonder_civic_pg:save(C,W,Current#{guards=>[],alarm_until=>Now+180000}) end),
      X=maps:get(x,F)*1.0,Y=maps:get(y,F)*1.0,Cell=yonder_map:aoi_cell(X,Y),
      [{Region,Owner,Token}|_]=yonder_router:owners(),
      Replica=#{id=>Actor,x=>X,y=>Y,cell=>Cell,owner=>Owner,region=>Region,token=>Token,mine_cell=>0,username=><<"Conqueror">>},
      ets:insert(yonder_player_replicas,{Actor,Replica}),ets:insert(yonder_player_cells,{Cell,Actor,Owner}),
      application:set_env(yonder,kingdoms,#{capture_ms=>2000}),
      yonder_simulation_interest:with_scope(W,[{floor(X/32),floor(Y/32)}],fun()->
        [tx(fun()->Current=yonder_civic_pg:get(C,W,refuge,maps:get(id,F)),yonder_civic_refuge_pg:tick(C,W,Current,Now+N) end)||N<-[1000,2000,3000]]
      end),
      #{parent:=Sid,guards:=[]}=yonder_civic_pg:get(C,W,refuge,maps:get(id,F)),
      [First|Remaining]=Ts,#{parent:=OtherSid}=yonder_civic_pg:get(C,W,tower,maps:get(id,First)),
      [Sid=maps:get(parent,yonder_civic_pg:get(C,W,tower,maps:get(id,T)))||T<-Remaining],
      %% The site never counts as a sixth settlement or moves after conquest.
      {ok,Settlements}=yonder_civic_pg:page(C,W,1,0),2=length(Settlements),
      {SX,Y}=yonder_civic_service:spawn_position({0.0,0.0}),true=SX=:=X+4.0,
      ets:delete(yonder_player_replicas,Actor),ets:delete_object(yonder_player_cells,{Cell,Actor,Owner}),
      io:format("PASS dormant deployment wake, refuge conquest, prior tower ownership and newcomer spawn~n")
    after unlink(Sup),Ref=monitor(process,Sup),exit(Sup,shutdown),receive {'DOWN',Ref,process,Sup,_}->ok after 5000->error(shutdown_timeout) end end.
ready(0)->error(civic_cache_timeout);
ready(N)->case yonder_civic_service:ready() of true->ok;false->receive after 100->ready(N-1) end end.

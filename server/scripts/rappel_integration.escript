#!/usr/bin/env escript
%%! +S 4:4
-mode(compile).
main([Directory])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Code}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Code),
    ok=application:load(yonder),application:set_env(yonder,port,0),
    application:set_env(yonder,animals,#{spawn_budget=>0,retire_ms=>0}),
    Path=filename:join(Directory,"fixture.ymap"),
    Corners=maps:from_list([{{X,Y},{height(X,Y),grass,20}}||X<-lists:seq(0,32),Y<-lists:seq(0,32)]),
    ok=yonder_map:save(Path,#{width=>32,height=>32,spawn=>{9.5,10.5,0.0},corners=>Corners}),
    ok=fixture_pg:prepare(Path),
    Rope=(yonder_item:new(fixture_pg:next_item_id(),rope,40.0,1.0))#{damage=>17.0},
    ok=fixture_pg:seed_player((yonder_player:new(<<"climber">>,{9.5,10.5}))#{inventory=>[Rope],selected=>0}),
    ok=fixture_pg:seed_player(yonder_player:new(<<"distant">>,{20.5,10.5})),
    ok=fixture_pg:seed_player(yonder_player:new(<<"helper">>,{9.5,10.6})),
    GentleRope=(yonder_item:new(fixture_pg:next_item_id(),rope,55.0,1.0))#{damage=>9.0},
    ok=fixture_pg:seed_player((yonder_player:new(<<"gentle">>,{10.99,24.99}))#{inventory=>[GentleRope],selected=>0}),
    SteepRope=(yonder_item:new(fixture_pg:next_item_id(),rope,62.0,1.0))#{damage=>13.0},
    ok=fixture_pg:seed_player((yonder_player:new(<<"steep">>,{2.75,2.6}))#{inventory=>[SteepRope],selected=>0}),
    MiddleRope=(yonder_item:new(fixture_pg:next_item_id(),rope,62.0,1.0))#{damage=>13.0},
    ok=fixture_pg:seed_player((yonder_player:new(<<"middle">>,{2.75,3.2}))#{inventory=>[MiddleRope],selected=>0}),
    [begin
        HoldingRope=(yonder_item:new(fixture_pg:next_item_id(),rope,62.0,1.0))#{damage=>13.0},
        ok=fixture_pg:seed_player((yonder_player:new(User,{10.5,Y}))#{inventory=>[HoldingRope],selected=>0,
            locomotion=>#{mode=>climbing,z=>20.05,peak=>20.05,vx=>0.0,vy=>0.0,vz=>0.0}})
    end||{User,Y}<-[{<<"holding">>,14.5},{<<"exhausted">>,15.5}]],
    {ok,_}=application:ensure_all_started(yonder),
    try
        {Socket,Id}=login(<<"climber">>),{Distant,Far}=login(<<"distant">>),
        {HelperSocket,Helper}=login(<<"helper">>),
        Tile={1,9,10,0,0},
        {ok,[{context_menu,1,Actions}]}=yonder_world:context_query(Id,1,Tile),
        [{1980,<<"Establish rope line">>}]=[{A,L}||{A,L}<-Actions,A>=1980,A=<1983],
        0=yonder_expansion:group(1980),
        [{error,_},{error,_},{error,_}]=[act(Id,A,Tile)||A<-lists:seq(1981,1983)],
        {ok,Start}=act(Id,1980,Tile),
        {action_started,1980,10000,_}=lists:keyfind(action_started,1,Start),
        complete(Id,fun seed_success/0),
        await(fun()->maps:get(busy,player(Id),none)=:=none end),
        {ok,Placed}=fixture_pg:load_player(<<"climber">>),[]=maps:get(inventory,Placed),
        {_,_,Ground}=fixture_pg:load_world(),
        [Line]=[I||I<-maps:values(Ground),maps:get(type,I)=:=rappel_line],
        LineId=maps:get(id,Line),Target={4,0,0,0,LineId},
        Route=maps:get(path,maps:get(rappel,Line)),
        LineLength=yonder_rappel:length(Route),true=LineLength>16 andalso LineLength<20,
        {_,_,Top}=hd(Route),{BottomX,_,BottomZ}=lists:last(Route),
        {error,_}=act(Far,1985,Target),
        {error,_}=act(Far,1986,Target),
        io:format("PASS automatic timed placement from a flat cliff lip, durable shortened line and reach checks~n"),

        %% Let the real motion clock move before canceling the normal action.
        DownMs=begin_travel(Id,1985,Target),true=abs(DownMs-ceil(LineLength/0.5*1000))=<1,
        {error,<<"The rope is in use; wait for the climbers to finish">>}=act(Helper,1986,Target),
        await(fun()->maps:get(x,player(Id))>9.52 end),
        BeforeCancel=player(Id),true=maps:get(x,BeforeCancel)<10.0,
        {ok,_}=act(Id,0,Target),none=maps:get(busy,player(Id)),
        CancelX=maps:get(x,player(Id)),timer:sleep(120),
        true=abs(maps:get(x,player(Id))-CancelX)<0.001,
        io:format("PASS continuous motion and ordinary cancellation~n"),

        _=begin_travel(Id,1985,Target),
        advance_clock(Id,10000),
        await(fun()->maps:get(x,player(Id))>10.1 end),
        Mid=player(Id),MidZ=maps:get(z,maps:get(locomotion,Mid)),
        true=MidZ<Top andalso MidZ>BottomZ,
        true=maps:get(x,Mid)<BottomX,
        complete(Id,fun()->ok end),
        await(fun()->maps:get(busy,player(Id),none)=:=none end),
        true=abs(maps:get(x,player(Id))-BottomX)<0.001,
        _=begin_travel(Id,1984,Target),
        await(fun()->maps:get(x,player(Id))<BottomX-0.02 end),
        complete(Id,fun()->ok end),
        await(fun()->maps:get(busy,player(Id),none)=:=none end),
        true=abs(maps:get(x,player(Id))-9.5)<0.001,
        io:format("PASS intermediate cliff position and completion in both directions~n"),

        %% Recovery owns the rope until its durable deletion finishes. A
        %% repeated request must not release the first action's reservation.
        begin_recovery(Id,Target),
        {ok,[{action_queued,_,_}]}=act(Id,1986,Target),
        {error,<<"Someone is recovering this rope">>}=act(Helper,1985,Target),
        {ok,_}=act(Id,0,Target),
        _=begin_travel(Helper,1985,Target),
        {ok,_}=act(Helper,0,Target),
        begin_recovery(Id,Target),
        Pool=whereis(yonder_db_pool),Cache=whereis(yonder_read_cache),
        ok=sys:suspend(Pool),ok=sys:suspend(Cache),
        try
            complete_now(Id,fun()->ok end),
            await(fun()->maps:get(pending,gen_server:call(yonder_router:player(Id),commit_status))>0 end),
            {error,<<"Someone is recovering this rope">>}=act(Helper,1985,Target),
            ok=sys:resume(Pool),
            await(fun()->case maps:get(inventory,player(Id)) of [#{type:=rope}]->true;_->false end end),
            %% The local removal has committed, but remote readers still have
            %% no invalidation. Even another regional owner cannot acquire it.
            {error,<<"Someone is recovering this rope">>}=yonder_rappel_usage:claim(LineId,Far,travel),
            ok=sys:resume(Cache)
        after sys:resume(Pool),sys:resume(Cache) end,
        await(fun()->maps:get(lines,sys:get_state(yonder_rappel_usage))=:=#{} end),
        {ok,RecoveredPlayer}=fixture_pg:load_player(<<"climber">>),
        [Recovered]=maps:get(inventory,RecoveredPlayer),
        rope=maps:get(type,Recovered),LineId=maps:get(id,Recovered),
        true=abs(maps:get(quality,Recovered)-40.0)<0.0001,
        true=abs(yonder_item:damage(Recovered)-17.0)<0.01,
        true=abs(yonder_item:weight(Recovered)-1.0)<0.0001,
        {_,_,AfterRecovery}=fixture_pg:load_world(),false=maps:is_key(LineId,AfterRecovery),
        {error,_}=act(Id,1986,Target),
        {error,_}=act(Helper,1985,Target),
        {ok,NoDuplicate}=fixture_pg:load_player(<<"climber">>),
        [Recovered]=maps:get(inventory,NoDuplicate),
        io:format("PASS in-use recovery blocking, recovery reservation/cancellation and durable recovery without duplication~n"),

        GentleSocket=gentle_slope(),
        SteepSockets=steep_recovery(),
        HoldingSockets=climbing_establishment(),
        {ok,_}=yonder_world:select_item(Id,0),
        {ok,_}=act(Id,1980,Tile),complete(Id,fun seed_success/0),
        {_,_,Redeployed}=fixture_pg:load_world(),
        [NewLine]=[I||I<-maps:values(Redeployed),maps:get(type,I)=:=rappel_line],
        NewLineId=maps:get(id,NewLine),NewTarget={4,0,0,0,NewLineId},
        _=begin_travel(Id,1985,NewTarget),
        invalidate_line(Id,NewLineId),
        await(fun()->maps:get(busy,player(Id),none)=:=none end),
        true=maps:get(x,player(Id))<10.0,
        [gen_tcp:close(S)||S<-[Socket,Distant,HelperSocket,GentleSocket]++SteepSockets++HoldingSockets],
        io:format("PASS rappel integration: changing line stops traversal~n")
    after application:stop(yonder),fixture_pg:close() end.

%% Keep the original cliff fixture at Y=10. The separate northern band has
%% a 2.5 m fall per 4 m tile (32 degrees), ending on a walkable landing.
height(X,Y) when Y>=20->280-25*max(0,min(4,X-10));
height(X,Y) when Y=<4->600-37*min(12,X);
height(X,_) when X=<10->280;
height(_,_)->120.
gentle_slope()->
    {Socket,Id}=login(<<"gentle">>),
    Tile={1,10,24,0,0},
    {ok,Start}=act(Id,1980,Tile),
    {action_started,1980,10000,<<"Establish rope line">>}=lists:keyfind(action_started,1,Start),
    complete(Id,fun seed_success/0),
    {ok,Placed}=fixture_pg:load_player(<<"gentle">>),[]=maps:get(inventory,Placed),
    {_,_,Ground}=fixture_pg:load_world(),
    [Line]=[I||I<-maps:values(Ground),maps:get(type,I)=:=rappel_line,maps:get(tile_y,I)=:=24],
    LineId=maps:get(id,Line),Target={4,0,0,0,LineId},
    Route=maps:get(path,maps:get(rappel,Line)),
    {TopX,TopY,TopZ}=hd(Route),{BottomX,BottomY,BottomZ}=lists:last(Route),
    true=abs(TopX-10.99)<0.000001,true=abs(TopY-24.99)<0.000001,
    true=abs(maps:get(ox,Line)-0.99)<0.000001,
    true=abs(maps:get(oy,Line)-0.99)<0.000001,
    [{Ax,Ay,Az},{Bx,By,Bz}|_]=Route,
    Slope=math:atan2(Az-Bz,4*math:sqrt((Ax-Bx)*(Ax-Bx)+(Ay-By)*(Ay-By)))*180/math:pi(),
    true=Slope>31.0 andalso Slope<33.0,
    Len=yonder_rappel:length(Route),true=Len>10.0 andalso Len<20.0,
    true=BottomZ<TopZ,
    _=begin_travel(Id,1985,Target),
    await(fun()->maps:get(x,player(Id))>TopX+0.002 end),
    complete(Id,fun()->ok end),
    true=abs(maps:get(x,player(Id))-BottomX)<0.001,
    true=abs(maps:get(y,player(Id))-BottomY)<0.001,
    walking=yonder_locomotion:mode(player(Id)),
    _=begin_travel(Id,1984,Target),
    await(fun()->maps:get(x,player(Id))<BottomX-0.002 end),
    complete(Id,fun()->ok end),
    true=abs(maps:get(x,player(Id))-TopX)<0.001,
    true=abs(maps:get(y,player(Id))-TopY)<0.001,
    walking=yonder_locomotion:mode(player(Id)),
    %% This endpoint is still on the 32-degree slope. It is stable walking
    %% ground, so recovery must work here without requiring a flat plateau.
    begin_recovery(Id,Target),complete(Id,fun()->ok end),
    {ok,RecoveredPlayer}=fixture_pg:load_player(<<"gentle">>),
    [Recovered]=maps:get(inventory,RecoveredPlayer),
    rope=maps:get(type,Recovered),LineId=maps:get(id,Recovered),
    true=abs(maps:get(quality,Recovered)-55.0)<0.0001,
    true=abs(yonder_item:damage(Recovered)-9.0)<0.01,
    true=abs(yonder_item:weight(Recovered)-1.0)<0.0001,
    {_,_,AfterRecovery}=fixture_pg:load_world(),false=maps:is_key(LineId,AfterRecovery),
    {error,_}=act(Id,1986,Target),
    io:format("PASS 32 degree slope deployment at player position, both climb directions and durable recovery~n"),
    Socket.
steep_recovery()->
    {Socket,Id}=login(<<"steep">>),
    {ok,_}=act(Id,1980,{1,2,2,0,0}),complete(Id,fun seed_success/0),
    {_,_,Ground}=fixture_pg:load_world(),
    [Line]=[I||I<-maps:values(Ground),maps:get(type,I)=:=rappel_line,maps:get(tile_y,I)=:=2],
    LineId=maps:get(id,Line),Target={4,0,0,0,LineId},
    Route=maps:get(path,maps:get(rappel,Line)),
    true=abs(yonder_rappel:length(Route)-20.0)<0.00001,
    [{Ax,Ay,Az},{Bx,By,Bz}|_]=Route,
    Slope=math:atan2(Az-Bz,4*math:sqrt((Ax-Bx)*(Ax-Bx)+(Ay-By)*(Ay-By)))*180/math:pi(),
    true=Slope>42.0 andalso Slope<44.0,
    BeforeDescent=maps:get(stamina,maps:get(condition,player(Id))),
    _=begin_travel(Id,1985,Target),complete(Id,fun()->ok end),
    DescentCost=BeforeDescent-maps:get(stamina,maps:get(condition,player(Id))),
    true=DescentCost>1.98 andalso DescentCost=<2.01,
    climbing=yonder_locomotion:mode(player(Id)),none=maps:get(busy,player(Id)),
    {BottomX,BottomY,_}=lists:last(Route),
    true=abs(maps:get(x,player(Id))-BottomX)<0.001,
    true=abs(maps:get(y,player(Id))-BottomY)<0.001,
    await(fun()->not maps:is_key(LineId,maps:get(lines,sys:get_state(yonder_rappel_usage))) end),
    {ok,[{context_menu,7,Actions}]}=yonder_world:context_query(Id,7,Target),
    true=lists:keymember(1986,1,Actions),
    Before=maps:get(stamina,maps:get(condition,player(Id))),
    begin_recovery(Id,Target),
    timer:sleep(150),
    true=abs(maps:get(stamina,maps:get(condition,player(Id)))-Before)<0.00001,
    %% Stationary recovery keeps the climbing pose without draining stamina.
    climbing=yonder_locomotion:mode(player(Id)),
    #{busy:=#{job:={rappel_recover,_,LineId}}}=player(Id),
    {error,<<"Someone is recovering this rope">>}=yonder_rappel_usage:claim(LineId,Id,travel),
    complete(Id,fun()->ok end),
    climbing=yonder_locomotion:mode(player(Id)),
    assert_steep_rope_recovered(<<"steep">>,LineId),

    %% A rope can also be recovered halfway along its length after
    %% cancelling a climb, well outside the 2.5 m reach of either endpoint.
    {MiddleSocket,MiddlePlayer}=login(<<"middle">>),
    MiddleStartX=maps:get(x,player(MiddlePlayer)),
    {ok,_}=act(MiddlePlayer,1980,{1,2,3,0,0}),
    complete(MiddlePlayer,fun seed_success/0),
    {_,_,Redeployed}=fixture_pg:load_world(),
    [MiddleLine]=[I||I<-maps:values(Redeployed),maps:get(type,I)=:=rappel_line,maps:get(tile_y,I)=:=3],
    MiddleId=maps:get(id,MiddleLine),MiddleTarget={4,0,0,0,MiddleId},
    Ms=begin_travel(MiddlePlayer,1985,MiddleTarget),advance_clock(MiddlePlayer,Ms div 2),
    await(fun()->maps:get(x,player(MiddlePlayer))>MiddleStartX+1.5 end),
    {ok,_}=act(MiddlePlayer,0,MiddleTarget),
    Mid=player(MiddlePlayer),climbing=yonder_locomotion:mode(Mid),
    MidPos={maps:get(x,Mid),maps:get(y,Mid),maps:get(z,maps:get(locomotion,Mid))},
    MiddlePath=maps:get(path,maps:get(rappel,MiddleLine)),
    true=yonder_rappel:length([hd(MiddlePath),MidPos])>5.0,
    true=yonder_rappel:length([MidPos,lists:last(MiddlePath)])>5.0,
    {ok,[{context_menu,8,MidActions}]}=yonder_world:context_query(MiddlePlayer,8,MiddleTarget),
    true=lists:keymember(1986,1,MidActions),
    begin_recovery(MiddlePlayer,MiddleTarget),complete(MiddlePlayer,fun()->ok end),
    climbing=yonder_locomotion:mode(player(MiddlePlayer)),
    assert_steep_rope_recovered(<<"middle">>,MiddleId),
    io:format("PASS 43 degree full-length rope recovery immediately downhill and halfway along the line~n"),
    [Socket,MiddleSocket].
climbing_establishment()->
    {Socket,Id}=login(<<"holding">>),
    climbing=yonder_locomotion:mode(player(Id)),
    Tile={1,10,14,0,0},
    {ok,[{context_menu,9,Actions}]}=yonder_world:context_query(Id,9,Tile),
    true=lists:keymember(1980,1,Actions),
    Before=maps:get(stamina,maps:get(condition,player(Id))),
    {ok,Start}=act(Id,1980,Tile),
    {action_started,1980,10000,<<"Establish rope line">>}=lists:keyfind(action_started,1,Start),
    timer:sleep(150),
    true=abs(maps:get(stamina,maps:get(condition,player(Id)))-Before)<0.00001,
    climbing=yonder_locomotion:mode(player(Id)),
    #{busy:=#{job:={expansion,1980,{tile,10,14},_}}}=player(Id),
    complete(Id,fun seed_success/0),
    {ok,Placed}=fixture_pg:load_player(<<"holding">>),[]=maps:get(inventory,Placed),
    {_,_,Ground}=fixture_pg:load_world(),
    [Line]=[I||I<-maps:values(Ground),maps:get(type,I)=:=rappel_line,maps:get(tile_y,I)=:=14],
    [{Ax,Ay,Az},{Bx,By,Bz}|_]=maps:get(path,maps:get(rappel,Line)),
    Slope=math:atan2(Az-Bz,4*math:sqrt((Ax-Bx)*(Ax-Bx)+(Ay-By)*(Ay-By)))*180/math:pi(),
    true=Slope>75.0,
    climbing=yonder_locomotion:mode(player(Id)),
    LineId=maps:get(id,Line),begin_recovery(Id,{4,0,0,0,LineId}),complete(Id,fun()->ok end),
    assert_steep_rope_recovered(<<"holding">>,LineId),

    {ExhaustedSocket,Exhausted}=login(<<"exhausted">>),
    climbing=yonder_locomotion:mode(player(Exhausted)),
    [UnspentRope]=maps:get(inventory,player(Exhausted)),
    {ok,_}=act(Exhausted,1980,{1,10,15,0,0}),
    update_player(Exhausted,fun(P)->C=maps:get(condition,P),P#{condition=>C#{stamina=>0.0}} end),
    await(fun()->yonder_locomotion:mode(player(Exhausted))=:=falling end),
    none=maps:get(busy,player(Exhausted)),
    [UnspentRope]=maps:get(inventory,player(Exhausted)),
    {_,_,AfterLoss}=fixture_pg:load_world(),
    []=[I||I<-maps:values(AfterLoss),maps:get(type,I)=:=rappel_line,maps:get(tile_y,I)=:=15],
    io:format("PASS establishment while climbing on a 76 degree cliff, stationary stamina and grip-loss cancellation~n"),
    [Socket,ExhaustedSocket].
assert_steep_rope_recovered(User,LineId)->
    {ok,RecoveredPlayer}=fixture_pg:load_player(User),
    [Recovered]=maps:get(inventory,RecoveredPlayer),
    rope=maps:get(type,Recovered),LineId=maps:get(id,Recovered),
    true=abs(maps:get(quality,Recovered)-62.0)<0.0001,
    true=abs(yonder_item:damage(Recovered)-13.0)<0.01,
    true=abs(yonder_item:weight(Recovered)-1.0)<0.0001,
    {_,_,AfterRecovery}=fixture_pg:load_world(),false=maps:is_key(LineId,AfterRecovery),
    await(fun()->not maps:is_key(LineId,maps:get(lines,sys:get_state(yonder_rappel_usage))) end).
act(Id,A,T)->yonder_world:context_act(Id,A,T).
begin_travel(Id,A,T)->
    {ok,Messages}=act(Id,A,T),
    {action_started,A,Ms,_}=lists:keyfind(action_started,1,Messages),
    #{busy:=#{job:={rappel_travel,_}}}=player(Id),Ms.
begin_recovery(Id,T)->
    {ok,Messages}=act(Id,1986,T),
    {action_started,1986,5000,<<"Recover rope">>}=lists:keyfind(action_started,1,Messages),
    #{busy:=#{job:={rappel_recover,_,_}}}=player(Id),ok.
seed_success()->
    {value,N}=lists:search(fun(I)->rand:seed(exsplus,{I,2,3}),rand:uniform()<0.01 end,lists:seq(1,10000)),
    rand:seed(exsplus,{N,2,3}),ok.
complete(Id,F)->
    complete_now(Id,F),
    await(fun()->case gen_server:call(yonder_router:player(Id),commit_status) of
        #{pending:=0}->maps:get(busy,player(Id),none)=:=none;_->false end end).
complete_now(Id,F)->
    Seq=maps:get(action_seq,player(Id)),
    sys:replace_state(yonder_router:player(Id),fun(State)->
        F(),{noreply,Next}=yonder_world:handle_info({action_complete,Id,Seq},State),Next end).
await(F)->await_checked(F,500).
await_checked(_,0)->error(rappel_timeout);
await_checked(F,N)->case try F() catch _:_ ->false end of true->ok;false->timer:sleep(10),await_checked(F,N-1) end.
player(Id)->
    State=sys:get_state(yonder_router:player(Id)),
    [Players]=[M||M<-tl(tuple_to_list(State)),is_map(M),is_map(maps:get(Id,M,none)),maps:is_key(condition,maps:get(Id,M))],
    maps:get(Id,Players).
advance_clock(Id,Elapsed)->update_player(Id,fun(P)->B=maps:get(busy,P),
    P#{busy=>B#{rappel_started=>erlang:monotonic_time(millisecond)-Elapsed}} end).
update_player(Id,F)->sys:replace_state(yonder_router:player(Id),fun(State)->
    list_to_tuple([case M of
        V when is_map(V)->case maps:get(Id,V,none) of #{condition:=_}=P->V#{Id=>F(P)};_->V end;
        V->V end||M<-tuple_to_list(State)]) end).
invalidate_line(Id,LineId)->sys:replace_state(yonder_router:player(Id),fun(State)->
    list_to_tuple([case M of
        V when is_map(V)->case maps:get(LineId,V,none) of #{type:=rappel_line}=I->V#{LineId=>I#{damage=>100.0}};_->V end;
        V->V end||M<-tuple_to_list(State)]) end).
login(User)->
    {ok,S}=gen_tcp:connect({127,0,0,1},ranch:get_port(yonder_tcp),[binary,{active,false}],5000),
    ok=gen_tcp:send(S,[yonder_proto:encode_client({handshake,yonder_proto:protocol_version()}),yonder_proto:encode_client({login,User,<<"fixture">>})]),
    <<101:16/little,Id:64/little,_/binary>>=next_type(S,101),next_type(S,126),{S,Id}.
next_type(S,T)->
    {ok,<<N:32/little>>}=gen_tcp:recv(S,4,7000),{ok,B}=gen_tcp:recv(S,N,7000),
    case B of <<T:16/little,_/binary>>->B;_->next_type(S,T) end.

#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true=code:add_patha(P) || P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Code}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Code),
    ok=application:load(yonder),Path=filename:join(Directory,"wide.ymap"),write_map(Path),
    ok=fixture_pg:prepare(Path),
    [ok=fixture_pg:seed_player(yonder_player:new(user(Cx),{Cx*32+10.1,10.1})) || Cx<-lists:seq(1,253,4)],
    ok=fixture_pg:seed_player(yonder_player:new(<<"dense">>,{21*32+10.1,10.1})),
    [ok=fixture_pg:save_ground_item((yonder_item:new(fixture_pg:allocate(item),stick,40.0))#{
        tile_x=>672+I rem 32,tile_y=>I div 32,ox=>0.5,oy=>0.5}) || I<-lists:seq(0,63)],
    [ok=fixture_pg:save_wall({h,672+I rem 32,I div 32},wooden_wall,40.0) || I<-lists:seq(0,63)],
    Expired=fixture_pg:allocate(item),
    ok=fixture_pg:save_ground_item((yonder_item:new(Expired,blackberry,40.0))#{
        tile_x=>170,tile_y=>10,ox=>0.5,oy=>0.5,last_decay_ms=>erlang:system_time(millisecond)-172800000}),
    ok=fixture_pg:save_corner({1,1},{81,grass,20}),
    {C,W}=get(fixture_pg),
    {ok,1}=epgsql:equery(C,"UPDATE yonder_terrain_maintenance SET queued_at=clock_timestamp()-interval '31 seconds' WHERE world_id=$1",[W]),
    application:set_env(yonder,terrain_resident_pages,128),application:set_env(yonder,object_resident_bytes,94371840),
    {ok,Sup}=yonder_sup:start_link(),
    try
        #{pages:=0}=gen_server:call(yonder_world,terrain_residency_status),
        #{rows:=InitialRows}=gen_server:call(yonder_world,object_residency_status),true=InitialRows<10,
        consolidated(C,W,100),
        Parent=self(),Sink=spawn(fun()->sink(Parent) end),
        {ok,Id,_,_,deferred,_,[],_,_}=gen_server:call(yonder_world,{session_join,Sink,<<"dense">>}),
        DenseOwner=yonder_router:player(Id),
        ok=sys:suspend(DenseOwner),
        {First,Second}=try
            sys:replace_state(DenseOwner,fun(State)->
                {noreply,Ready}=yonder_world:handle_cast({stream_ready,Id,Sink},State),
                %% This 8192-by-32 fixture has 1539 distant samples. The two
                %% overview pages precede its first full-resolution chunk.
                Far=lists:foldl(fun(_,S)->{noreply,N}=yonder_world:handle_info(stream_chunk,S),N end,Ready,[1,2]),
                {noreply,One}=yonder_world:handle_info(stream_chunk,Far),
                %% A committed chunk revision change must cancel this cursor.
                put({yonder_store_pg,stream_revision,{21,0}},yonder_store_pg:stream_revision({21,0})+1),
                {noreply,Restart}=yonder_world:handle_info(stream_chunk,One),
                {noreply,Two}=yonder_world:handle_info(stream_chunk,Restart),Two
            end),
            {begin_epoch(),begin_epoch()}
        after ok=sys:resume(DenseOwner) end,
        true=Second>First,{64,64,1024}=pages(Second,0,{0,0,0}),
        {ok,[{probe_reply,77}]}=gen_server:call(yonder_world,{probe,77}),
        yonder_world:leave(Id),await_all_commits(100),exit(Sink,kill),flush(),
        DecaySink=spawn(fun()->sink(Parent) end),
        {ok,DecayId,_,_,deferred,_,[],_,_}=gen_server:call(yonder_world,{session_join,DecaySink,user(5)}),
        gen_server:cast(yonder_router:player(DecayId),{stream_ready,DecayId,DecaySink}),
        receive {stream,{push,{item_removed,Expired}}}->ok after 5000->error(stream_decay_timeout) end,
        {ok,_,[{true}]}=epgsql:equery(C,"SELECT deleted FROM yonder_entities WHERE world_id=$1 AND id=$2",[W,Expired]),
        yonder_world:leave(DecayId),await_all_commits(100),exit(DecaySink,kill),flush(),
        lists:foreach(fun(Cx)->
            {ok,P,_,_,deferred,_,[],_,_}=gen_server:call(yonder_world,{session_join,self(),user(Cx)}),
            yonder_world:leave(P),await_all_commits(100),
            #{pages:=N,pending:=PN,limit:=128}=gen_server:call(yonder_world,terrain_residency_status),true=N+PN=<128,
            #{bytes:=B,limit:=L}=gen_server:call(yonder_world,object_residency_status),true=B=<L
        end,lists:seq(1,253,4)),
        timer:sleep(2500),
        Terrain=gen_server:call(yonder_world,terrain_residency_status),Objects=gen_server:call(yonder_world,object_residency_status),
        #{rows:=FinalRows}=Objects,true=FinalRows<4096,
        io:format("PASS bounded 8192-wide travel, dense mixed object pages, visible decay, revision restart, cold startup, eviction and consolidation ~p ~p~n",[Terrain,Objects])
    after unlink(Sup),exit(Sup,shutdown),fixture_pg:close() end.
user(Cx)->iolist_to_binary(["walk",integer_to_list(Cx)]).
write_map(Path)->
    Trees=iolist_to_binary([<<(Cx*1024+Y*32+X+1):32/little,0:8,2:8,(Cx*32+X):16/little,Y:16/little,32768:16/little,32768:16/little,0:8,128:8>> ||
        Cx<-lists:seq(21,241,20),Y<-lists:seq(0,31),X<-lists:seq(0,31)]),
    Corners=binary:copy(<<80:16/little,2:8,20:16/little>>,8193*33),
    file:write_file(Path,[<<"YMAP",2:16/little,8192:16/little,32:16/little,10.1:32/little-float,10.1:32/little-float,0.0:32/little-float,2:32/little>>,
        <<1:32/little,(byte_size(Corners)):32/little>>,Corners,<<2:32/little,(byte_size(Trees)+4):32/little,(byte_size(Trees) div 16):32/little>>,Trees]).
sink(Parent)->receive M->Parent!{stream,M},sink(Parent) end.
begin_epoch()->receive {stream,{push,{chunk_begin,E,#{x:=21,y:=0,trees:=[],items:=[],walls:=[]}}}}->E after 2000->error(missing_begin) end.
pages(E,Offset,{W,I,T}=Totals)->receive
    {stream,{push,{object_page,E,Offset,Last,#{x:=21,y:=0,trees:=Trees,walls:=Walls,items:=Items}}=Msg}}->
        Count=length(Walls)+length(Items)+length(Trees),
        true=Count=<64,true=byte_size(yonder_proto:encode(Msg))=<4096,
        {ok,[_],<<>>}=yonder_proto:decode_frames(yonder_proto:encode(Msg)),
        Next={W+length(Walls),I+length(Items),T+length(Trees)},
        case Last of 1->Next; 0->pages(E,Offset+Count,Next) end;
    {stream,_}->pages(E,Offset,Totals)
    after 5000->error({missing_page,E,Offset}) end.
consolidated(_,_,0)->error(maintenance_timeout);
consolidated(C,W,N)->case epgsql:equery(C,"SELECT revision=snapshot_revision FROM yonder_chunks WHERE world_id=$1 AND x=0 AND y=0",[W]) of
    {ok,_,[{true}]}->ok; _->timer:sleep(10),consolidated(C,W,N-1) end.
flush()->receive _->flush() after 0->ok end.

await_all_commits(0)->error(commit_timeout);
await_all_commits(N)->case lists:all(fun({_,Pid,_})->maps:get(pending,gen_server:call(Pid,commit_status))=:=0 end,yonder_router:owners()) of true->ok; false->timer:sleep(20),await_all_commits(N-1) end.

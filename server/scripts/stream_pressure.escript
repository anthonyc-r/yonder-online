#!/usr/bin/env escript
%%! +S 4:4
-mode(compile).
main([Directory]) ->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [code:add_patha(P) || P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Bin}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Bin),
    ok=application:load(yonder),application:set_env(yonder,port,0),
    Path=filename:join(Directory,"dense.ymap"),ok=write_map(Path),
    ok=fixture_pg:prepare(Path),
    ok=fixture_pg:seed_player(yonder_player:new(<<"streamtest">>,{255.5,255.5})),
    {ok,_}=application:ensure_all_started(yonder),
    Parent=self(),Sink=spawn(fun Loop()->receive M->Parent!{stream,M},Loop() end end),
    try
        {ok,Id,_,_,deferred,_,[],_,_}=gen_server:call(yonder_world,{session_join,Sink,<<"streamtest">>}),
        Owner=yonder_router:player(Id),gen_server:cast(Owner,{stream_ready,Id,Sink}),
        Deadline=erlang:monotonic_time(millisecond)+10000,
        Completed=receive_stream(Owner,#{},#{},Deadline),
        81=map_size(Completed),true=lists:all(fun(N)->N=:=512 end,maps:values(Completed)),
        %% Some already-delivered objects must have been evicted to finish the
        %% window; gameplay neighbours must still be resident and usable.
        #{rows:=Rows}=gen_server:call(Owner,object_residency_status),true=Rows<41472,
        Motion=yonder_world:move(Id,0.0,1,0),ok=Motion,
        receive {stream,{push,{player_moved,Id,_,Y,_,_}}}->true=Y>255.5
        after 1000->error(movement_stalled_after_stream) end,
        io:format("PASS stream pressure: all 81 dense chunks and 41472 trees delivered with bounded residency and responsive movement~n")
    after exit(Sink,kill),application:stop(yonder),fixture_pg:close() end.

receive_stream(Owner,Pending,Done,Deadline) ->
    Remaining=Deadline-erlang:monotonic_time(millisecond),true=Remaining>0,
    receive
        {stream,{push,{chunk_begin,Epoch,#{x:=X,y:=Y}}}} ->
            Key={X,Y},false=maps:is_key(Key,Pending),false=maps:is_key(Key,Done),
            receive_stream(Owner,Pending#{Key=>{Epoch,0}},Done,Deadline);
        {stream,{push,{object_page,Epoch,Offset,Last,#{x:=X,y:=Y,trees:=Trees,walls:=[],items:=[]}}}} ->
            Key={X,Y},{Epoch,Offset}=maps:get(Key,Pending),Next=Offset+length(Trees),
            case Last of
                1->receive_stream(Owner,maps:remove(Key,Pending),Done#{Key=>Next},Deadline);
                0->receive_stream(Owner,Pending#{Key=>{Epoch,Next}},Done,Deadline)
            end;
        {stream,{push,{distant_page,_}}} ->
            0=map_size(Pending),check_budget(Owner),Done;
        {stream,_}->receive_stream(Owner,Pending,Done,Deadline)
    after min(100,Remaining)->check_budget(Owner),receive_stream(Owner,Pending,Done,Deadline)
    end.

check_budget(Owner) ->
    #{bytes:=Bytes,pending:=Pending,limit:=Limit}=gen_server:call(Owner,object_residency_status),
    true=Bytes+Pending*41943040=<Limit,
    #{residency:=#{objects:=Used},limits:=#{objects:=GlobalLimit}}=yonder_router:status(),
    true=Used=<GlobalLimit.

write_map(Path) ->
    Corners=binary:copy(<<80:16/little,2:8,20:16/little>>,513*513),
    Trees=iolist_to_binary([<<(Y*512+X+1):32/little,0:8,2:8,X:16/little,Y:16/little,
        32768:16/little,32768:16/little,0:8,128:8>> || X<-lists:seq(96,383,2),Y<-lists:seq(96,383)]),
    file:write_file(Path,[<<"YMAP",2:16/little,512:16/little,512:16/little,
        255.5:32/little-float,255.5:32/little-float,0.0:32/little-float,2:32/little>>,
        <<1:32/little,(byte_size(Corners)):32/little>>,Corners,
        <<2:32/little,(byte_size(Trees)+4):32/little,(byte_size(Trees) div 16):32/little>>,Trees]).

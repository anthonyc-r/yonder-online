#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory,Size])->main([Directory,Size,Size]);
main([Directory,Size,Height])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true=code:add_patha(P) || P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Code}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Code),
    ok=application:load(yonder),D=list_to_integer(Size),H=list_to_integer(Height),
    Path=filename:join(Directory,"large.ymap"),
    {ok,F}=file:open(Path,[read,raw,binary]),{ok,Head}=file:pread(F,0,26),ok=file:close(F),
    <<"YMAP",Version:16/little,D:16/little,H:16/little,Sx:32/little-float,Sy:32/little-float,_/binary>>=Head,
    Start=erlang:monotonic_time(millisecond),ok=fixture_pg:prepare(Path),
    Imported=erlang:monotonic_time(millisecond),
    {Connection,World}=persistent_term:get(fixture_pg),
    {ok,_,[{Chunks,Trees}]}=epgsql:equery(Connection,
        "SELECT chunks,trees FROM yonder_world_imports WHERE world_id=$1 AND complete",[World]),
    true=Chunks=:=((D+31) div 32)*((H+31) div 32),
    {ok,_,[{InitialChunks,InitialTrees}]}=epgsql:equery(Connection,
        "SELECT (SELECT count(*) FROM yonder_chunks WHERE world_id=$1),"
        " (SELECT count(*) FROM yonder_entities WHERE world_id=$1 AND kind=4)",[World]),
    case Version of 6->true=InitialChunks=:=0,true=InitialTrees=:=0;_->ok end,
    ok=fixture_pg:seed_player(yonder_player:new(<<"large">>,{Sx,Sy})),
    application:set_env(yonder,terrain_resident_pages,128),
    {ok,Sup}=yonder_sup:start_link(),Loaded=erlang:monotonic_time(millisecond),
    try
        {ok,Id,_,_,deferred,_,[],_,_}=gen_server:call(yonder_world,{session_join,self(),<<"large">>}),
        gen_server:cast(yonder_world,{stream_ready,Id,self()}),
        Stride=yonder_distant:stride(D,H),
        {Count,MaxFrame}=pages(0,0),true=Count=:=((D+Stride-1) div Stride+1)*((H+Stride-1) div Stride+1),
        true=Count=<513*513,true=MaxFrame=<8192,
        true=erlang:garbage_collect(whereis(yonder_world)),{memory,Memory}=process_info(whereis(yonder_world),memory),
        true=Memory<134217728,
        Terrain=gen_server:call(yonder_world,terrain_residency_status),#{pages:=N,limit:=128}=Terrain,true=N=<128,
        {ok,_,[{ResidentChunks,ResidentTrees}]}=epgsql:equery(Connection,
            "SELECT (SELECT count(*) FROM yonder_chunks WHERE world_id=$1),"
            " (SELECT count(*) FROM yonder_entities WHERE world_id=$1 AND kind=4)",[World]),
        case Version of 6->true=ResidentChunks=<128;_->ok end,
        {ok,_,[{DatabaseBytes}]}=epgsql:equery(Connection,"SELECT pg_database_size(current_database())",[]),
        io:format("RESULT ~s~n",[json:encode(#{extent=>D,height=>H,stride=>Stride,import_ms=>Imported-Start,startup_ms=>Loaded-Imported,
            imported_chunks=>Chunks,imported_trees=>Trees,version=>Version,
            initial_mutable_chunks=>InitialChunks,initial_tree_entities=>InitialTrees,
            resident_chunks=>ResidentChunks,resident_tree_entities=>ResidentTrees,
            compact_import_target_met=>(Version=:=6 andalso Imported-Start=<300000),database_bytes=>DatabaseBytes,
            coarse_points=>Count,max_frame_bytes=>MaxFrame,world_heap_bytes=>Memory,vm_memory_bytes=>erlang:memory(total),
            overview_ets_bytes=>ets:info(yonder_distant_shared,memory)*erlang:system_info(wordsize),
            terrain=>Terrain,passed=>true})])
    after unlink(Sup),exit(Sup,shutdown),fixture_pg:close() end.
pages(Count,Max)->receive
    {push,{distant_page,#{offset:=Count,count:=N,more:=More}}=Msg}->
        Size=byte_size(yonder_proto:encode(Msg)),case More of true->pages(Count+N,max(Max,Size)); false->{Count+N,max(Max,Size)} end;
    {push,_Msg}->pages(Count,Max)
    after 15000->error({large_stream_timeout,Count}) end.

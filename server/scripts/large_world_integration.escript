#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Directory,Size])->
    Root=filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true=code:add_patha(P) || P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok,fixture_pg,Code}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Code),
    ok=application:load(yonder),D=list_to_integer(Size),
    Start=erlang:monotonic_time(millisecond),ok=fixture_pg:prepare(filename:join(Directory,"large.ymap")),
    Imported=erlang:monotonic_time(millisecond),
    ok=fixture_pg:seed_player(yonder_player:new(<<"large">>,{D/2+0.1,D/2+0.1})),
    application:set_env(yonder,terrain_resident_pages,128),
    {ok,Sup}=yonder_sup:start_link(),Loaded=erlang:monotonic_time(millisecond),
    try
        {ok,Id,_,_,deferred,_,[],_,_}=gen_server:call(yonder_world,{session_join,self(),<<"large">>}),
        gen_server:cast(yonder_world,{stream_ready,Id,self()}),
        {Count,MaxFrame}=pages(0,0),true=Count=:=((D+15) div 16+1)*((D+15) div 16+1),
        true=MaxFrame=<4608,
        true=erlang:garbage_collect(whereis(yonder_world)),{memory,Memory}=process_info(whereis(yonder_world),memory),
        true=Memory<134217728,
        Terrain=gen_server:call(yonder_world,terrain_residency_status),#{pages:=N,limit:=128}=Terrain,true=N=<128,
        io:format("RESULT ~s~n",[json:encode(#{extent=>D,import_ms=>Imported-Start,startup_ms=>Loaded-Imported,
            coarse_points=>Count,max_frame_bytes=>MaxFrame,world_heap_bytes=>Memory,terrain=>Terrain,passed=>true})])
    after unlink(Sup),exit(Sup,shutdown),fixture_pg:close() end.
pages(Count,Max)->receive
    {push,{distant_page,#{offset:=Count,count:=N,more:=More}}=Msg}->
        Size=byte_size(yonder_proto:encode(Msg)),case More of true->pages(Count+N,max(Max,Size)); false->{Count+N,max(Max,Size)} end;
    {push,Msg}->true=byte_size(yonder_proto:encode(Msg))=<4608,pages(Count,Max)
    after 15000->error({large_stream_timeout,Count}) end.

#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).

%% Isolated CPU/memory probe; never opens a listener or uses server/data.
%% From any directory after `cd server && rebar3 compile`:
%% escript server/scripts/scalability_check.escript memory 1024
%% python3 server/scripts/scalability_check.py load spread 500 10
%% Override scheduler count with ERL_FLAGS='+S 4:4'.
%% Load mode uses the shipped map, production world callbacks and encoding,
%% but replaces TCP sessions with message sinks. It is NOT a capacity test.
main(Args) ->
    Root = filename:dirname(filename:dirname(filename:absname(escript:script_name()))),
    [true=code:add_patha(P) || P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    {ok, _} = application:ensure_all_started(crypto),
    io:format("runtime=~s schedulers=~B word_bytes=~B~n", [
        erlang:system_info(system_version), erlang:system_info(schedulers_online),
        erlang:system_info(wordsize)]),
    case Args of
        ["memory", Dim] -> memory(list_to_integer(Dim));
        ["load", Layout, Count, Seconds] ->
            load(Root, Layout, list_to_integer(Count), list_to_integer(Seconds));
        _ -> erlang:error({usage, "memory DIM | load spread|dense COUNT SECONDS"})
    end.

temp_dir() ->
    Dir = filename:join("/tmp", "yonder-scale-" ++ os:getpid() ++ "-" ++
        integer_to_list(erlang:system_time(microsecond))),
    ok = file:make_dir(Dir),
    Dir.

memory(D) when D >= 32, D =< 2048 ->
    Dir = temp_dir(),
    Path = filename:join(Dir, "terrain.ymap"),
    %% Write rows without first constructing a giant Erlang corner map.
    {ok, F} = file:open(Path, [write, raw, binary]),
    Size = 5 * (D + 1) * (D + 1),
    ok = file:write(F, <<"YMAP", 2:16/little, D:16/little, D:16/little,
        16.0:32/little-float, 16.0:32/little-float, 0.0:32/little-float,
        1:32/little, 1:32/little, Size:32/little>>),
    lists:foreach(fun(Y) ->
        Row = << <<(40 + (X+Y) rem 20):16/little-signed, 0:8,
                   (30 + (X+Y) rem 20):16/little-signed>> || X <- lists:seq(0,D) >>,
        ok = file:write(F, Row)
    end, lists:seq(0,D)),
    ok = file:close(F),
    erlang:garbage_collect(),
    {Us, {ok, Map}} = timer:tc(yonder_map, load, [Path]),
    erlang:garbage_collect(),
    Corners = maps:get(corners, Map),
    TermBytes = erts_debug:flat_size(Corners) * erlang:system_info(wordsize),
    {memory, ProcBytes} = process_info(self(), memory),
    {GridUs, Grid} = timer:tc(yonder_map, distant_grid, [Corners,D,D]),
    Wire = byte_size(yonder_proto:encode({distant_terrain, Grid})),
    io:format("memory dim=~B corners=~B load_ms=~.3f corner_term_bytes=~B bytes_per_corner=~.3f post_gc_process_bytes=~B vm_bytes=~B distant_ms=~.3f distant_frame_bytes=~B~n", [
        D, maps:size(Corners), Us/1000, TermBytes, TermBytes/maps:size(Corners),
        ProcBytes, erlang:memory(total), GridUs/1000, Wire]),
    ok = file:delete(Path),
    ok = file:del_dir(Dir).

load(Root, Layout, N, Sec) when N > 0, N =< 2000, Sec >= 2, Sec =< 60 ->
    true = lists:member(Layout, ["spread", "dense"]),
    Dir = temp_dir(),
    ok = file:set_cwd(Dir),
    io:format("temporary_data=~s~n", [Dir]),
    application:load(yonder),
    {ok, [Config]} = file:consult(filename:join(Root, "config/sys.config")),
    lists:foreach(fun({K,V}) -> application:set_env(yonder,K,V) end,
        proplists:get_value(yonder,Config)),
    application:set_env(yonder,map_file,filename:join(Root,"priv/maps/default.ymap")),
    {ok,fixture_pg,FixtureCode}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",FixtureCode),
    ok=fixture_pg:prepare(filename:join(Root,"priv/maps/default.ymap")),
    %% Current default map is 512 tiles. Keep movement away from map edges;
    %% dense players stay in one AOI; spread forms a deterministic grid.
    Side = ceil(math:sqrt(N)),
    [begin
        User = list_to_binary("scale_" ++ integer_to_list(I)),
        Pos = case Layout of
            "dense" -> {250.0 + (I rem 10)*0.1,250.0 + (I rem 7)*0.1};
            "spread" -> {16.5 + ((I-1) rem Side)*478.0/Side,
                         16.5 + ((I-1) div Side)*478.0/Side}
        end,
        ok=fixture_pg:seed_player(yonder_player:new(User,Pos))
    end || I<-lists:seq(1,N)],
    fixture_pg:close(),
    {BootUs,{ok,_Sup}}=timer:tc(yonder_sup,start_link,[]),World=whereis(yonder_world),
    {JoinUs,Pairs}=timer:tc(fun()->[begin
        User=list_to_binary("scale_"++integer_to_list(I)),
        Sink = spawn_link(fun() -> sink(0,0) end),
        {T, Reply} = timer:tc(yonder_world,join,[Sink,User]),
        {ok,Id,P,Snap,Distant,Climate,Chunks,Z} = Reply,
        Sink ! {initial,[{login_ok,Id,maps:get(x,P),maps:get(y,P),Z,0.0},
            {zone_snapshot,Snap},{distant_terrain,Distant},Climate,
            {inventory,P},{skills,P},{player_condition,P}|Chunks]},
        {Id,Sink,T}
    end || I <- lists:seq(1,N)] end),
    timer:sleep(500),
    lists:foreach(fun({_,P,_}) -> P ! reset end,Pairs),
    io:format("joined players=~B boot_ms=~.3f join_total_ms=~.3f join_p95_ms=~.3f~n",
        [N,BootUs/1000,JoinUs/1000,pct([T/1000 || {_,_,T} <- Pairs],0.95)]),
    T0 = erlang:monotonic_time(millisecond),
    End = T0 + Sec*1000,
    Parent = self(),
    Groups = min(N,50),
    Producers = [spawn_link(fun() ->
        Ids = [Id || {Id,_,_} <- Pairs, Id rem Groups =:= G],
        produce(Parent,Ids,T0+G,End,0)
    end) || G <- lists:seq(0,Groups-1)],
    {Lags,Qs,Mems} = sample(World,End,[],[],[]),
    Sent = lists:sum([receive {sent,P,C} -> C after 5000 -> erlang:error(producer_timeout) end || P <- Producers]),
    io:format("offered sent=~B target=~B probe_p95_ms=~.3f probe_max_ms=~.3f queue_max=~B samples=~B~n",
        [Sent,N*Sec*20,pct(Lags,0.95),lists:max(Lags),lists:max(Qs),length(Lags)]),
    {DrainUs,_} = timer:tc(gen_server,call,[yonder_world,probe,30000]),
    Ref = make_ref(),
    lists:foreach(fun({_,P,_}) -> P ! {stats,self(),Ref} end,Pairs),
    Stats = [receive {Ref,P,B,C,M} -> {B,C,M} after 30000 -> erlang:error(sink_timeout) end || {_,P,_} <- Pairs],
    Bytes = lists:sum([B || {B,_,_} <- Stats]),
    Moves = lists:sum([C || {_,C,_} <- Stats]),
    io:format("load layout=~s players=~B seconds=~B boot_ms=~.3f join_total_ms=~.3f join_p95_ms=~.3f sent=~B target_sent=~B probe_p50_ms=~.3f probe_p95_ms=~.3f probe_max_ms=~.3f queue_max=~B world_memory_max_bytes=~B vm_bytes=~B encoded_bytes=~B encoded_moves=~B drain_ms=~.3f samples=~B~n",[
        Layout,N,Sec,BootUs/1000,JoinUs/1000,pct([T/1000 || {_,_,T} <- Pairs],0.95),
        Sent,N*Sec*20,pct(Lags,0.5),pct(Lags,0.95),lists:max(Lags),lists:max(Qs),
        lists:max(Mems),erlang:memory(total),Bytes,Moves,DrainUs/1000,length(Lags)]),
    Before = lists:sum([M || {_,_,M} <- Stats]),
    lists:foreach(fun({_,P,_}) -> P ! {compact,self(),Ref} end,Pairs),
    After = lists:sum([receive {Ref,P,M} -> M after 30000 -> erlang:error(sink_timeout) end || {_,P,_} <- Pairs]),
    io:format("sink_memory_before_gc_bytes=~B sink_memory_after_gc_bytes=~B vm_after_sink_gc_bytes=~B~n",
        [Before,After,erlang:memory(total)]),
    %% Halting stops this isolated node; retained DB makes a failed run inspectable.
    halt(0).

sink(Bytes,Moves) ->
    receive
        {push,Msg} ->
            B = byte_size(yonder_proto:encode(Msg)),
            C = case Msg of {player_moved,_,_,_,_,_} -> 1; _ -> 0 end,
            sink(Bytes+B,Moves+C);
        {initial,Msgs} ->
            _ = [yonder_proto:encode(M) || M <- Msgs], sink(Bytes,Moves);
        reset -> sink(0,0);
        {stats,From,Ref} ->
            {memory,M} = process_info(self(),memory),
            From ! {Ref,self(),Bytes,Moves,M}, sink(Bytes,Moves);
        {compact,From,Ref} ->
            erlang:garbage_collect(),
            {memory,M} = process_info(self(),memory),
            From ! {Ref,self(),M}, sink(Bytes,Moves)
    end.

produce(Parent,Ids,Next,End,Sent) ->
    Now = erlang:monotonic_time(millisecond),
    case Next >= End orelse Now >= End of
        true -> Parent ! {sent,self(),Sent};
        false ->
            timer:sleep(max(0,Next-Now)),
            %% Alternate north/south each second, exercising real movement.
            Dir = case (Next div 1000) rem 2 of 0 -> 1; _ -> -1 end,
            [yonder_world:move(Id,0.0,Dir,0) || Id <- Ids],
            produce(Parent,Ids,max(Next+50,erlang:monotonic_time(millisecond)),
                    End,Sent+length(Ids))
    end.

sample(World,End,Lags,Qs,Mems) ->
    case erlang:monotonic_time(millisecond) >= End of
        true -> {Lags,Qs,Mems};
        false ->
            {message_queue_len,Q} = process_info(World,message_queue_len),
            {memory,M} = process_info(World,memory),
            case Q > 50000 orelse M > 1500000000 of
                true -> erlang:error({overload_guard,Q,M});
                false -> ok
            end,
            {Us,_} = timer:tc(gen_server,call,[yonder_world,probe,30000]),
            timer:sleep(50),
            sample(World,End,[Us/1000|Lags],[Q|Qs],[M|Mems])
    end.

pct(List,P) -> lists:nth(max(1,ceil(length(List)*P)),lists:sort(List)).

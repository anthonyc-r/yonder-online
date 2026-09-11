-module(yonder_metrics).
-behaviour(gen_server).
-export([start_link/0, add/1, add/2, observe/2, maximum/2, snapshot/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

start_link() -> gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).
add(Key) -> add(Key, 1).
add(Key, N) ->
    try ets:update_counter(?MODULE, Key, {2, N}, {Key, 0}), ok
    catch error:badarg -> ok end.
observe(Key, Us) ->
    add({Key, count}), add({Key, sum_us}, max(0, Us)),
    %% Fixed buckets: no per-player labels or retained sample lists.
    Bucket = bucket(Us, [100,500,1000,5000,10000,25000,50000,100000,150000,200000,500000,1000000]),
    add({Key, Bucket}).
bucket(_, []) -> infinity;
bucket(Us, [B|_]) when Us =< B -> B;
bucket(Us, [_|Rest]) -> bucket(Us, Rest).

maximum(Key, Value) ->
    try case ets:insert_new(?MODULE,{Key,Value}) of
        true -> ok;
        false ->
            ets:select_replace(?MODULE,[{{Key,'$1'},[{'<','$1',Value}],
                                         [{const,{Key,Value}}]}]), ok
    end catch error:badarg -> ok end.

snapshot() -> gen_server:call(?MODULE, snapshot, 1000).
init([]) ->
    ets:new(?MODULE, [named_table, public, set, {write_concurrency, true}]),
    erlang:system_flag(scheduler_wall_time, true),
    erlang:send_after(1000, self(), sample),
    {ok, #{last => #{}, pending => none}}.
handle_call(snapshot, _, State) -> {reply, maps:get(last, State), State};
handle_call(_, _, State) -> {reply, {error, unknown}, State}.
handle_cast(_, State) -> {noreply, State}.
handle_info(sample, State) ->
    Owners=try [P || {_,P,_}<-yonder_router:owners()] catch _:_ -> [] end,
    Stats=[proc(P) || P<-Owners],
    World=case Owners of []->undefined; _->lists:nth(erlang:system_time(second) rem length(Owners)+1,Owners) end,
    Total=maps:from_list([{K,lists:sum([maps:get(K,V,0) || V<-Stats])} || K<-[memory,queue,reductions,minor_gcs]]),
    Sessions = try ranch:procs(yonder_tcp, connections) catch _:_ -> [] end,
    Sample = #{timestamp_ms => erlang:system_time(millisecond),
        vm_memory => maps:from_list(erlang:memory()), rss_bytes => rss(),
        scheduler_wall_time => [#{id=>I, active=>A, total=>T} || {I,A,T} <- erlang:statistics(scheduler_wall_time)],
        world => Total, regions=>length(Owners),router=>proc(whereis(yonder_router)),
        region_queue_max=>lists:max([0|[maps:get(queue,V,0) || V<-Stats]]),
        sessions => length(Sessions),
        session_sample => [proc(P) || P <- lists:sublist(Sessions, 100)],
        run_queue => erlang:statistics(run_queue),
        counters => maps:from_list([{key(K), V} || {K,V} <- ets:tab2list(?MODULE)])},
    write_sample(Sample),
    Pending = case {maps:get(pending, State), World} of
        {none, P} when is_pid(P) ->
            Ref = make_ref(), Sent = erlang:monotonic_time(microsecond),
            gen_server:cast(P, {metrics_probe, self(), Ref, Sent}),
            {Ref, Sent};
        {{_, Sent} = Existing, _} ->
            add(probe_outstanding_samples),
            case erlang:monotonic_time(microsecond)-Sent > 30000000 of
                true -> none;
                false -> Existing
            end;
        _ -> none
    end,
    erlang:send_after(1000, self(), sample),
    {noreply, State#{last => Sample, pending => Pending}};
handle_info({metrics_probe, Ref, Sent}, #{pending := {Ref,Sent}}=State) ->
    observe(world_queue, erlang:monotonic_time(microsecond)-Sent),
    {noreply, State#{pending => none}};
handle_info(_, State) -> {noreply, State}.

proc(P) when is_pid(P) ->
    case process_info(P, [memory, message_queue_len, reductions, garbage_collection]) of
        undefined -> #{alive => false};
        Info -> #{memory=>proplists:get_value(memory,Info),
            queue=>proplists:get_value(message_queue_len,Info),
            reductions=>proplists:get_value(reductions,Info),
            minor_gcs=>proplists:get_value(minor_gcs,proplists:get_value(garbage_collection,Info),0)}
    end;
proc(_) -> #{alive => false}.
key(K) when is_atom(K) -> atom_to_binary(K);
key({K, B}) -> iolist_to_binary(io_lib:format("~s.~p", [K,B])).
rss() ->
    case file:read_file("/proc/self/status") of
        {ok, Bin} ->
            case re:run(Bin, <<"VmRSS:\\s+(\\d+) kB">>, [{capture,[1],binary}]) of
                {match,[N]} -> binary_to_integer(N)*1024;
                _ -> null
            end;
        _ -> null
    end.
write_sample(Sample) ->
    case application:get_env(yonder, metrics_file) of
        {ok, Path} ->
            case file:write_file(Path, [json:encode(Sample), $\n], [append]) of
                ok -> ok;
                {error, Reason} -> logger:warning("metrics write failed: ~p", [Reason])
            end;
        _ -> ok
    end.

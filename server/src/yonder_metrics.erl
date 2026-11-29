-module(yonder_metrics).
-behaviour(gen_server).
-export([start_link/0, add/1, add/2, observe/2, maximum/2, gauge/2, snapshot/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

start_link() -> gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).
add(Key) -> add(Key, 1).
add(Key, N) ->
    try ets:update_counter(?MODULE, Key, {2, N}, {Key, 0}), ok
    catch error:badarg -> ok end.
observe(Key, Us) when Key=:=input_to_simulation; Key=:=action_request; Key=:=database_queue ->
    %% Preallocated rows avoid constructing a large default tuple per movement.
    try ets:update_counter(?MODULE,{histogram,Key},
        [{2,1},{3,max(0,Us)},{bucket(Us),1},{fine_bucket(Us),1}]),ok
    catch error:badarg->ok end;
observe(Key, Us) ->
    %% One atomic update for count, sum and the selected fixed bucket. The hot
    %% movement path previously acquired the shared ETS counter lock three
    %% times per observation. No samples or player labels are retained.
    K={histogram,Key},
    try ets:update_counter(?MODULE,K,[{2,1},{3,max(0,Us)},{bucket(Us),1}],
        {K,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0}),ok
    catch error:badarg->ok end.
bucket(Us) when Us=<100->4;
bucket(Us) when Us=<500->5;
bucket(Us) when Us=<1000->6;
bucket(Us) when Us=<5000->7;
bucket(Us) when Us=<10000->8;
bucket(Us) when Us=<25000->9;
bucket(Us) when Us=<50000->10;
bucket(Us) when Us=<100000->11;
bucket(Us) when Us=<150000->12;
bucket(Us) when Us=<200000->13;
bucket(Us) when Us=<500000->14;
bucket(Us) when Us=<1000000->15;
bucket(_)->16.

fine_bucket(Us) when Us=<100000 -> 16+max(1,(Us+249) div 250);
fine_bucket(Us) when Us=<1000000 -> 416+(Us-100000+4999) div 5000;
fine_bucket(_)->597.
fine_upper(I) when I=<416 -> (I-16)*250;
fine_upper(I) when I=<596 -> 100000+(I-416)*5000;
fine_upper(_)->infinity.
fine_row(Key)->setelement(1,erlang:make_tuple(597,0),{histogram,Key}).
latency_histograms(Rows)->maps:from_list([
    {key(K),#{count=>element(2,Row),sum_us=>element(3,Row),
        buckets=>[[fine_upper(I),element(I,Row)]||I<-lists:seq(17,597),element(I,Row)>0]}}
    || Row<-Rows,tuple_size(Row)=:=597,{histogram,K}<-[element(1,Row)]]).

counter_rows(Row) when tuple_size(Row)=:=16;tuple_size(Row)=:=597 ->
    {histogram,K}=element(1,Row),
    Labels=[count,sum_us,100,500,1000,5000,10000,25000,50000,100000,150000,200000,500000,1000000,infinity],
    [{key({K,Label}),V}||{Label,V}<-lists:zip(Labels,lists:sublist(tl(tuple_to_list(Row)),15))];
counter_rows({K,V})->[{key(K),V}].

gauge(Key,Value)->try ets:insert(?MODULE,{Key,Value}),ok catch error:badarg->ok end.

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
    ets:insert(?MODULE,[fine_row(K)||K<-[input_to_simulation,action_request,database_queue]]),
    %% Explicit zeros distinguish a measured disabled worker from missing
    %% instrumentation in qualification evidence. Restarts of an individual
    %% ecology worker must not reset these server-wide cumulative counters.
    ets:insert(?MODULE,[{K,0}||K<-[region_handoffs_completed,structure_index_rebuilds,checkpoint_rows_persistence_failed,ecology_job_starts,ecology_job_input_bytes_max,
        ecology_job_changed_tiles_max,ecology_job_tree_births_max,ecology_transitions,
        ecology_tree_births,ecology_tree_deliveries,ecology_tree_maturations,
        ecology_delivery_retries,ecology_cache_charge]]),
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
    Now=erlang:system_time(millisecond),
    DeliveryAt=case ets:lookup(?MODULE,ecology_delivery_started_ms) of [{_,At}]->At;[]->0 end,
    gauge(ecology_delivery_age_ms,case DeliveryAt of 0->0;_->max(0,Now-DeliveryAt) end),
    DueAt=case ets:lookup(?MODULE,ecology_oldest_due_ms) of [{_,Due}]->Due;[]->0 end,
    gauge(ecology_backlog_age_ms,case DueAt of 0->0;_->max(0,Now-DueAt) end),
    Rows=ets:tab2list(?MODULE),
    Sample = #{timestamp_ms => Now,
        vm_memory => maps:from_list(erlang:memory()), rss_bytes => rss(),
        scheduler_wall_time => [#{id=>I, active=>A, total=>T} || {I,A,T} <- erlang:statistics(scheduler_wall_time)],
        world => Total, regions=>length(Owners),router=>proc(whereis(yonder_router)),
        region_queue_max=>lists:max([0|[maps:get(queue,V,0) || V<-Stats]]),
        sessions => length(Sessions),
        session_sample => [proc(P) || P <- lists:sublist(Sessions, 100)],
        run_queue => erlang:statistics(run_queue),
        latency_histograms=>latency_histograms(Rows),
        counters => maps:from_list(lists:flatmap(fun counter_rows/1,Rows))},
    foreground_pressure(Sample,maps:get(last,State)),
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

foreground_pressure(Sample,Previous)->
    QueueBudget=application:get_env(yonder,ecology_db_queue_p95_us,50000),
    true=is_integer(QueueBudget) andalso QueueBudget>0 andalso QueueBudget=<5000000,
    Move=recent_latency_breach(Sample,Previous,<<"input_to_simulation">>,50000),
    Database=recent_latency_breach(Sample,Previous,<<"database_queue">>,QueueBudget),
    case Move of true->add(ecology_pressure_movement);false->ok end,
    case Database of true->add(ecology_pressure_database_queue);false->ok end,
    case (Move orelse Database) andalso erlang:function_exported(yonder_db_pool,foreground_pressure,0) of
        true->yonder_db_pool:foreground_pressure();false->ok end.
%% End-to-end actions include multiple durable round trips and gameplay
%% continuations. Region mailbox length also counts cheap timer messages.
%% Neither measures contention for a background database slot. Protect actual
%% movement latency and foreground DB queue delay; the pool additionally
%% requires no queued foreground work and spare workers at dispatch.
recent_latency_breach(Sample,Previous,Name,Limit)->
    H=maps:get(Name,maps:get(latency_histograms,Sample,#{}),#{}),
    Old=maps:get(Name,maps:get(latency_histograms,Previous,#{}),#{}),
    Count=maps:get(count,H,0)-maps:get(count,Old,0),
    Before=maps:from_list([{B,N}||[B,N]<-maps:get(buckets,Old,[])]),
    Slow=lists:sum([max(0,N-maps:get(B,Before,0))||[B,N]<-maps:get(buckets,H,[]),
        B=:=infinity orelse B>Limit]),
    Count>=20 andalso Slow*20>Count.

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

-ifdef(TEST).
-include_lib("eunit/include/eunit.hrl").
pressure_breach(Sample,Previous,QueueBudget)->
    recent_latency_breach(Sample,Previous,<<"input_to_simulation">>,50000) orelse
        recent_latency_breach(Sample,Previous,<<"database_queue">>,QueueBudget).
foreground_pressure_uses_contention_and_recent_samples_test()->
    Sample=fun(MoveSlow,DbSlow)->#{region_queue_max=>500,latency_histograms=>#{
        <<"input_to_simulation">>=>#{count=>100,buckets=>[[40000,100-MoveSlow],[50250,MoveSlow]]},
        <<"database_queue">>=>#{count=>100,buckets=>[[20000,100-DbSlow],[25250,DbSlow]]},
        <<"action_request">>=>#{count=>100,buckets=>[[500000,100]]}}} end,
    Healthy=Sample(0,0),
    ?assertNot(pressure_breach(Healthy,#{},25000)),
    ?assert(pressure_breach(Sample(6,0),#{},25000)),
    ?assert(pressure_breach(Sample(0,6),#{},25000)),
    ?assertNot(pressure_breach(Sample(5,5),#{},25000)),
    ?assertNot(pressure_breach(Sample(0,100),#{},50000)),
    SlowQueue=Healthy#{latency_histograms=>#{
        <<"database_queue">>=>#{count=>100,buckets=>[[40000,94],[50250,6]]}}},
    ?assert(pressure_breach(SlowQueue,#{},50000)),
    %% Old slow samples cannot keep the worker suspended after recovery.
    Old=Sample(100,100),
    New=#{latency_histograms=>#{
        <<"input_to_simulation">>=>#{count=>200,buckets=>[[40000,100],[50250,100]]},
        <<"database_queue">>=>#{count=>200,buckets=>[[20000,100],[25250,100]]}}},
    ?assertNot(pressure_breach(New,Old,25000)).
fine_histogram_boundaries_test()->
    ets:new(?MODULE,[named_table,public,set]),
    try
        ets:insert(?MODULE,fine_row(input_to_simulation)),
        [observe(input_to_simulation,N)||N<-[-1,0,250,251,100000,100001,1000000,1000001]],
        [Row]=ets:tab2list(?MODULE),
        #{<<"input_to_simulation">>:=#{count:=8,buckets:=Buckets}}=latency_histograms([Row]),
        ?assertEqual([[250,3],[500,1],[100000,1],[105000,1],[1000000,1],[infinity,1]],Buckets),
        ?assertEqual(8,maps:get(<<"input_to_simulation.count">>,maps:from_list(counter_rows(Row)))),
        ?assertEqual(1,maps:get(<<"input_to_simulation.infinity">>,maps:from_list(counter_rows(Row))))
    after ets:delete(?MODULE) end.
histogram_concurrent_updates_test()->
    ets:new(?MODULE,[named_table,public,set,{write_concurrency,true}]),
    try
        Parent=self(),
        Workers=[spawn_monitor(fun()->
            [observe(test_latency,N)||_<-lists:seq(1,1000)],Parent!{done,self()}
        end)||N<-[100,101,500,501,1000,1001,5000,5001]],
        [begin receive {done,P}->ok after 5000->error(counter_worker_timeout) end,
            receive {'DOWN',M,process,P,normal}->ok after 5000->error(counter_worker_exit) end
        end||{P,M}<-Workers],
        [Row]=ets:lookup(?MODULE,{histogram,test_latency}),
        Values=maps:from_list(counter_rows(Row)),
        ?assertEqual(8000,maps:get(<<"test_latency.count">>,Values)),
        ?assertEqual(13204000,maps:get(<<"test_latency.sum_us">>,Values)),
        [?assertEqual(Expected,maps:get(Key,Values))||{Key,Expected}<-
            [{<<"test_latency.100">>,1000},{<<"test_latency.500">>,2000},
             {<<"test_latency.1000">>,2000},{<<"test_latency.5000">>,2000},
             {<<"test_latency.10000">>,1000},{<<"test_latency.infinity">>,0}]],
        observe(test_latency,-1),observe(test_latency,1000001),
        [Final]=ets:lookup(?MODULE,{histogram,test_latency}),
        Result=maps:from_list(counter_rows(Final)),
        ?assertEqual(8002,maps:get(<<"test_latency.count">>,Result)),
        ?assertEqual(14204001,maps:get(<<"test_latency.sum_us">>,Result)),
        ?assertEqual(1,maps:get(<<"test_latency.infinity">>,Result))
    after ets:delete(?MODULE) end.
-endif.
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

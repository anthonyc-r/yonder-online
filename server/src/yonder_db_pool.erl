-module(yonder_db_pool).
-behaviour(gen_server).
-export([start_link/1, submit/1, submit/2, submit_ecology/1, submit_environment/1, request/1, status/0, foreground_pressure/0, ecology_interval_ms/0]).
-export([ecology_evaluate/1]).
-export([await_ecology_capacity/1,cancel_ecology_capacity/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

%% Admission occurs BEFORE a message reaches the pool mailbox. A busy worker
%% receives exactly one job. The driver never receives an unbounded pipeline.
start_link(Options) -> gen_server:start_link({local,?MODULE},?MODULE,Options,[]).
%% Pace successful background starts below the four-per-second hard ceiling.
%% Short transactions still contend with the next foreground burst. One start
%% per second leaves recovery bounded by the separate useful-progress gate.
ecology_interval_ms()->1000.
%% One background producer may wait for a safe capacity gap without retaining
%% its request in the pool or reserving a foreground connection.
await_ecology_capacity(Ref) when is_reference(Ref)->
    try [{handle,Pid,_,_}]=ets:lookup(?MODULE,handle),
        Pid!{await_ecology_capacity,self(),Ref},{ok,Pid}
    catch error:_-> {error,unavailable} end.
cancel_ecology_capacity({Pool,Ref})->Pool!{cancel_ecology_capacity,self(),Ref},ok;
cancel_ecology_capacity(none)->ok.
%% Ecology has no waiting lane. Reserve its single slot before sending anything
%% to the pool, then recheck foreground pressure at dispatch. A rejected job
%% remains in the durable due-work index; it must never enter the FIFO queue.
submit_ecology(Request) ->
    case yonder_pg:ecology_request(Request) andalso erlang:external_size(Request) =< 131072 of
        false -> {error,invalid_request};
        true ->
            try
                [{handle,Pid,A,_}] = ets:lookup(?MODULE,handle),
                [{ecology,E}] = ets:lookup(?MODULE,ecology),
                Now = erlang:monotonic_time(millisecond),
                Connected=atomics:get(A,2),
                case Connected>=2 andalso atomics:get(A,1)<Connected-ecology_headroom(Connected)
                     andalso Now>=atomics:get(E,2) andalso atomics:compare_exchange(E,1,0,1)=:=ok of
                    false -> {error,busy};
                    true ->
                        Ref=make_ref(), Pid!{submit_ecology,self(),Ref,Request}, {ok,Pid,Ref}
                end
            catch error:badarg -> {error,unavailable}; error:{badmatch,_} -> {error,unavailable} end
    end.
%% Environmental settlement has a single producer and one outstanding page.
%% Leave foreground headroom; a rejected page remains in the bounded cache queue.
%% Player-triggered ice breaks use the ordinary foreground path.
submit_environment({runtime,_,{environment,_,_,_,_,_,_,[]}}=Request)->
    try
        [{handle,_,A,_}]=ets:lookup(?MODULE,handle),
        [{ecology,E}]=ets:lookup(?MODULE,ecology),
        [{foreground_pressure,P}]=ets:lookup(?MODULE,foreground_pressure),
        Connected=atomics:get(A,2),Now=erlang:monotonic_time(millisecond),
        %% Ecology reservations are separate from foreground admission. Count
        %% both now that these background lanes may run concurrently.
        Busy=atomics:get(A,1)+atomics:get(E,1),
        case Connected>=2 andalso Busy<Connected-max(1,Connected div 2)
             andalso Now>=atomics:get(P,1) of
            true->submit(Request);false->{error,busy} end
    catch error:_-> {error,unavailable} end;
submit_environment(_)->{error,invalid_request}.
submit(Request) -> submit(Request,erlang:monotonic_time(millisecond)+3000).
%% Deferred owners pass the original deadline: admission waiting must not buy
%% another full database timeout after the request finally enters the pool.
submit(Request,Deadline) when is_integer(Deadline) ->
    case yonder_pg:valid_request(Request) andalso not yonder_pg:ecology_request(Request)
         andalso erlang:external_size(Request) =< 131072 of
        false -> {error,invalid_request};
        true ->
            Now=erlang:monotonic_time(millisecond),
            case Deadline>Now of
                true->admit(Request,min(Deadline,Now+3000));false->{error,busy}
            end
    end.
admit(Request,Deadline) ->
    try
        [{handle,Pid,A,Limit}] = ets:lookup(?MODULE,handle),
        case atomics:get(A,2) of
            0 -> {error,unavailable};
            _ ->
                case atomics:add_get(A,1,1) > Limit of
                    true -> atomics:sub(A,1,1), yonder_metrics:add(db_admission_busy), yonder_metrics:add({db_rejected,request_class(Request)}), {error,busy};
                    false ->
                        Ref = make_ref(),
                        Pid ! {submit,self(),Ref,Request,Deadline},
                        {ok,Pid,Ref}
                end
        end
    catch error:badarg -> {error,unavailable}; error:{badmatch,_} -> {error,unavailable} end.

%% CLI/tests only. Simulation owners use submit/1 and handle completion messages.
request(Request) ->
    case submit(Request) of
        {ok,Pool,Ref} ->
            Monitor = monitor(process,Pool),
            Result = receive
                {yonder_db,Ref,Reply} -> Reply;
                {'DOWN',Monitor,process,Pool,_} -> {error,outcome_unknown}
            after 5000 -> {error,outcome_unknown}
            end,
            demonitor(Monitor,[flush]), Result;
        Error -> Error
    end.
status() -> gen_server:call(?MODULE,status,1000).
init(Options) ->
    %% A bounded storage lane must progress even when thousands of normal
    %% session/region processes are runnable. No worker pipelines SQL jobs.
    process_flag(priority,high),
    process_flag(trap_exit,true),
    ok=yonder_db_log:install(),
    Size = maps:get(size,Options,4), Queue = maps:get(queue_limit,Options,32),
    true = Size > 0 andalso Size =< 32 andalso Queue >= 0 andalso Queue =< 1024,
    A = atomics:new(2,[]),
    ets:new(?MODULE,[named_table,protected,set]),
    ets:insert(?MODULE,[{handle,self(),A,Size+Queue},{capacity,Size}]),
    Now=erlang:monotonic_time(millisecond),
    E=atomics:new(2,[]),atomics:put(E,2,Now),
    %% Ecology's per-job pacing must not hold environmental pages behind an
    %% almost continuous cooldown. Only foreground latency pauses both lanes.
    P=atomics:new(1,[]),atomics:put(P,1,Now),
    ets:insert(?MODULE,[{ecology,E},{foreground_pressure,P}]),
    Workers = maps:from_list([{spawn_worker(Options),false} || _ <- lists:seq(1,Size)]),
    {ok,#{options=>Options,workers=>Workers,idle=>[],busy=>#{},queue=>queue:new(),admission=>A,ecology=>E,
          ecology_worker=>none,ecology_waiter=>none,ecology_wake_timer=>none}}.
handle_call(status,_,State) ->
    {reply,#{connected=>atomics:get(maps:get(admission,State),2),
        admitted=>atomics:get(maps:get(admission,State),1),
        busy=>map_size(maps:get(busy,State)),waiting=>queue:len(maps:get(queue,State)),
        ecology_admitted=>atomics:get(maps:get(ecology,State),1)},State};
handle_call(_,_,State) -> {reply,{error,unknown},State}.
handle_cast(_,State) -> {noreply,State}.
handle_info({await_ecology_capacity,Pid,Ref},State) when is_pid(Pid),is_reference(Ref)->
    {noreply,notify_ecology_capacity(register_ecology_waiter(Pid,Ref,State))};
handle_info({cancel_ecology_capacity,Pid,Ref},State)->
    case maps:get(ecology_waiter,State,none) of
        {Pid,Ref,_}->{noreply,clear_ecology_waiter(State)};
        _->{noreply,State} end;
handle_info({ecology_capacity_due,Ref},State)->
    case maps:get(ecology_waiter,State,none) of
        {_,Ref,_}->{noreply,notify_ecology_capacity(State#{ecology_wake_timer=>none})};
        _->{noreply,State} end;
handle_info({'DOWN',Monitor,process,Pid,_},State)->
    case maps:get(ecology_waiter,State,none) of
        {Pid,_,Monitor}->{noreply,clear_ecology_waiter(State)};
        _->{noreply,State} end;
handle_info({submit_ecology,Pid,Ref,Request},State) ->
    Now=erlang:monotonic_time(millisecond), E=maps:get(ecology,State),
    Job=#{recipient=>Pid,ref=>Ref,request=>Request,class=>ecology},
    EcologyWorker=ecology_worker(maps:get(idle,State),maps:get(ecology_worker,State,none)),
    case ecology_capacity(State,Now) of
        false -> complete(Job,{error,busy},State),yonder_metrics:add(ecology_admission_busy),{noreply,State};
        true ->
            Worker=EcologyWorker,Idle=lists:delete(Worker,maps:get(idle,State)),
            defer_until(E,Now+ecology_interval_ms()),
            %% PostgreSQL enforces the 50 ms transaction deadline. This outer
            %% watchdog also bounds a lost connection or a stuck driver.
            Timer=erlang:send_after(100,self(),{timeout,Worker,Ref}),
            Worker!{run,Ref,Request},yonder_metrics:add(ecology_job_starts),
            {noreply,State#{idle=>Idle,ecology_worker=>Worker,busy=>(maps:get(busy,State))#{Worker=>Job#{timer=>Timer,
                started=>erlang:monotonic_time(microsecond)}}}}
    end;
handle_info({submit,Pid,Ref,Request,Deadline},State) ->
    yonder_metrics:maximum(db_admitted_max,atomics:get(maps:get(admission,State),1)),
    Job = #{recipient=>Pid,ref=>Ref,request=>Request,deadline=>Deadline},
    case atomics:get(maps:get(admission,State),2) of
        0 -> complete(Job,{error,unavailable},State), {noreply,State};
        _ -> {noreply,dispatch(State#{queue=>queue:in(Job,maps:get(queue,State))})}
    end;
handle_info({ready,Worker},State) ->
    Workers = maps:get(workers,State),
    case maps:get(Worker,Workers,missing) of
        false ->
            atomics:add(maps:get(admission,State),2,1),
            {noreply,dispatch(State#{workers=>Workers#{Worker=>true},idle=>[Worker|maps:get(idle,State)]})};
        _ -> {noreply,State}
    end;
handle_info({completed,Worker,Ref,Result,Micros},State) ->
    case maps:get(Worker,maps:get(busy,State),none) of
        #{ref:=Ref}=Job ->
            erlang:cancel_timer(maps:get(timer,Job)),
            complete(Job,Result,State),
            observe_job(Job,Micros),
            {noreply,dispatch(State#{busy=>maps:remove(Worker,maps:get(busy,State)),
                                    idle=>[Worker|maps:get(idle,State)]})};
        _ -> {noreply,State}
    end;
handle_info({timeout,Worker,Ref},State) ->
    case maps:get(Worker,maps:get(busy,State),none) of
        #{ref:=Ref} ->
            exit(Worker,kill),
            {noreply,worker_exit(Worker,killed,State)};
        _ -> {noreply,State}
    end;
handle_info({'EXIT',Worker,Reason},State) ->
    {noreply,worker_exit(Worker,Reason,State)};
handle_info({replace_worker,Ecology},State) ->
    Worker = spawn_worker(maps:get(options,State)),
    {noreply,State#{workers=>(maps:get(workers,State))#{Worker=>false},
        ecology_worker=>case Ecology of true->Worker;false->maps:get(ecology_worker,State,none) end}};
handle_info(_,State) -> {noreply,State}.

worker_exit(Worker,Reason,State) ->
    case maps:take(Worker,maps:get(workers,State)) of
        error -> State;
        {Connected,Workers} ->
            case Connected of true -> atomics:sub(maps:get(admission,State),2,1); false -> ok end,
            Job=maps:get(Worker,maps:get(busy,State),none),
            case Job of
                none -> ok;
                _ ->
                    erlang:cancel_timer(maps:get(timer,Job)),
                    Result=case Reason of
                        {connection_retired,Reply,Micros}->observe_job(Job,Micros),Reply;
                        _->
                            case Job of
                                #{class:=ecology,started:=Started}->
                                    observe_job(Job,erlang:monotonic_time(microsecond)-Started);
                                _->ok
                            end,
                            {error,outcome_unknown}
                    end,
                    complete(Job,Result,State)
            end,
            %% PostgreSQL terminates the connection at a transaction deadline.
            %% Restore foreground capacity promptly after a background job;
            %% a failed reconnect has no active job and retains outage backoff.
            Delay=case Job of
                #{class:=ecology}->yonder_metrics:add(ecology_connection_replacements),0;
                _->1000
            end,
            Ecology=maps:get(ecology_worker,State,none)=:=Worker,
            erlang:send_after(Delay,self(),{replace_worker,Ecology}),
            State1 = State#{workers=>Workers,busy=>maps:remove(Worker,maps:get(busy,State)),
                            idle=>lists:delete(Worker,maps:get(idle,State)),
                            ecology_worker=>case Ecology of true->replacing;false->maps:get(ecology_worker,State,none) end},
            fail_waiting_if_offline(State1)
    end.

observe_job(Job,Micros)->
    case maps:get(class,Job,foreground) of
        ecology -> yonder_metrics:observe(ecology_database,Micros);
        foreground ->
            yonder_metrics:observe(database,Micros),
            yonder_metrics:observe(request_class(maps:get(request,Job)),Micros),
            case Micros>=50000 of true->yonder_metrics:add(ecology_slow_foreground_requests);false->ok end
    end.

dispatch(#{idle:=[]}=State) -> State;
dispatch(#{idle:=Available,queue:=Queue}=State) ->
    case queue:out(Queue) of
        {empty,_} -> notify_ecology_capacity(State);
        {{value,Job},Rest} ->
            Remaining = maps:get(deadline,Job)-erlang:monotonic_time(millisecond),
            case Remaining > 0 of
                false -> yonder_metrics:add(db_queue_expired),complete(Job,{error,busy},State), dispatch(State#{queue=>Rest});
                true ->
                    {Worker,Idle}=foreground_worker(Available,maps:get(ecology_worker,State,none)),
                    yonder_metrics:observe(database_queue,3000000-Remaining*1000),
                    case Remaining=<2975 of true->yonder_metrics:add(ecology_delayed_foreground_requests);false->ok end,
                    Ref = maps:get(ref,Job),
                    Timer = erlang:send_after(Remaining,self(),{timeout,Worker,Ref}),
                    Worker ! {run,Ref,maps:get(request,Job)},
                    dispatch(State#{idle=>Idle,queue=>Rest,busy=>(maps:get(busy,State))#{Worker=>Job#{timer=>Timer}}})
            end
    end.
ecology_capacity(State,Now)->
    %% Count foreground requests still in the mailbox as well as dispatched
    %% jobs. A notification is only a hint; submission repeats every check.
    ForegroundBusy=length([ok||J<-maps:values(maps:get(busy,State)),maps:get(class,J,foreground)=:=foreground]),
    Connected=atomics:get(maps:get(admission,State),2),
    queue:is_empty(maps:get(queue,State)) andalso length(maps:get(idle,State))>ecology_headroom(Connected)
        andalso atomics:get(maps:get(admission,State),1)=:=ForegroundBusy
        andalso Now>=atomics:get(maps:get(ecology,State),2)
        andalso ecology_worker(maps:get(idle,State),maps:get(ecology_worker,State,none))=/=none.
register_ecology_waiter(Pid,Ref,State)->
    case {is_process_alive(Pid),maps:get(ecology_waiter,State,none)} of
        {false,_}->State;
        {true,{Pid,Ref,_}}->State;
        {true,{Other,_,_}} when Other=/=Pid->
            case is_process_alive(Other) of true->State;
                false->register_ecology_waiter(Pid,Ref,clear_ecology_waiter(State)) end;
        {true,_}->Clean=clear_ecology_waiter(State),
            Clean#{ecology_waiter=>{Pid,Ref,monitor(process,Pid)}}
    end.
clear_ecology_waiter(State)->
    case maps:get(ecology_waiter,State,none) of none->ok;{_,_,Monitor}->demonitor(Monitor,[flush]) end,
    case maps:get(ecology_wake_timer,State,none) of none->ok;Timer->erlang:cancel_timer(Timer) end,
    State#{ecology_waiter=>none,ecology_wake_timer=>none}.
notify_ecology_capacity(#{ecology_waiter:={Pid,Ref,_}}=State)->
    Now=erlang:monotonic_time(millisecond),E=maps:get(ecology,State),
    case is_process_alive(Pid) of
        false->clear_ecology_waiter(State);
        true->case atomics:get(E,1)=:=0 andalso ecology_capacity(State,Now) of
            true->Pid!{ecology_capacity,Ref},yonder_metrics:add(ecology_capacity_wakes),clear_ecology_waiter(State);
            false->case {maps:get(ecology_wake_timer,State,none),atomics:get(E,2)-Now} of
                {none,Delay} when Delay>0->State#{ecology_wake_timer=>erlang:send_after(Delay,self(),{ecology_capacity_due,Ref})};
                _->State end
        end
    end;
notify_ecology_capacity(State)->State.
%% Keep background timeout/reconnect churn on one existing connection. Other
%% workers retain their foreground prepared statements. This is a preference,
%% not a reservation: foreground work can still use every pool worker.
ecology_worker([Worker|_],none)->Worker;
ecology_worker(Idle,Preferred)->case lists:member(Preferred,Idle) of true->Preferred;false->none end.
foreground_worker([Preferred,Worker|Rest],Preferred)->{Worker,[Preferred|Rest]};
foreground_worker([Worker|Rest],_)->{Worker,Rest}.
complete(#{recipient:=Pid,ref:=Ref,class:=ecology},Result,State) ->
    atomics:put(maps:get(ecology,State),1,0),
    Pid ! {yonder_db,Ref,Result};
complete(#{recipient:=Pid,ref:=Ref},Result,State) ->
    atomics:sub(maps:get(admission,State),1,1),
    Pid ! {yonder_db,Ref,Result}.
%% Current queued/admitted foreground work blocks ecology at both admission
%% checks. Historical individual waits must not renew an extra one-second ban
%% forever after that queue drains. Aggregate latency breaches are handled by
%% the sampled circuit breaker below.
foreground_pressure()->
    try [{ecology,E}]=ets:lookup(?MODULE,ecology),
        [{foreground_pressure,P}]=ets:lookup(?MODULE,foreground_pressure),
        Until=erlang:monotonic_time(millisecond)+1000,
        defer_until(E,Until),defer_until(P,1,Until),
        yonder_metrics:add(ecology_foreground_latency_pressure)
    catch error:_->ok end.
%% An empty queue can still sit at the crest of a foreground burst. Leaving
%% just one idle connection admitted ecology while six of eight workers were
%% occupied, increasing the next burst's queue wait. Keep half available after
%% starting the single background job; smaller pools still reserve at least one.
ecology_headroom(Connected)->max(1,Connected div 2).
defer_until(E,Until)->defer_until(E,2,Until).
defer_until(A,Index,Until)->
    Old=atomics:get(A,Index),case Old>=Until of true->ok;
        false->case atomics:compare_exchange(A,Index,Old,Until) of
            ok->ok;_->defer_until(A,Index,Until) end end.

fail_waiting_if_offline(State) ->
    case atomics:get(maps:get(admission,State),2) of
        0 ->
            [complete(Job,{error,unavailable},State) || Job <- queue:to_list(maps:get(queue,State))],
            State#{queue=>queue:new()};
        _ -> dispatch(State)
    end.
spawn_worker(Options) ->
    Pool = self(),
    spawn_link(fun() ->
        process_flag(priority,high),
        ok=yonder_ecology_query:enable(),
        Connection = maps:get(connection,Options),
        case epgsql:connect(Connection#{timeout=>1000,socket_active=>16,application_name=>"yonder-storage"}) of
            {ok,C} ->
                Worker=self(),Activity=atomics:new(1,[]),
                _=sys:replace_state(C,fun(S)->process_flag(priority,high),
                    yonder_db_log:tag_connection(Worker,Activity),S end),
                {ok,_,_} = epgsql:squery(C,"SET statement_timeout = '2s'"),
                {ok,_,_} = epgsql:squery(C,"SET lock_timeout = '1s'"),
                {ok,_,_} = epgsql:squery(C,"SET synchronous_commit = on"),
                case yonder_pg:ready(C) of
                    ok -> Pool ! {ready,self()}, worker(Pool,C,yonder_pg_stats:socket(C),Activity);
                    {error,_} -> epgsql:close(C), exit(schema_not_ready)
                end;
            {error,_} -> exit(database_unavailable)
        end
    end).
worker(Pool,C,Socket,Activity) ->
    receive
        {run,Ref,Request} ->
            Start = erlang:monotonic_time(microsecond),
            Ecology=yonder_pg:ecology_request(Request),
            atomics:put(Activity,1,case Ecology of true->2;false->1 end),
            Before=case Ecology of true->yonder_pg_stats:read(Socket);false->none end,
            %% An admitted transaction must release its locks promptly. Lowering
            %% this worker's priority while it owns locks lets foreground SQL
            %% wait behind a worker competing with every player simulation.
            %% Only the bounded pure ecological calculation lowers priority.
            Result = yonder_pg:execute(C,Request),
            case Ecology of true->yonder_pg_stats:record(Before,yonder_pg_stats:read(Socket));false->ok end,
            Micros=erlang:monotonic_time(microsecond)-Start,
            case is_process_alive(C) andalso Result=/={error,outcome_unknown}
                 andalso Result=/={error,transaction_timeout} of
                true->atomics:put(Activity,1,0),
                    Pool ! {completed,self(),Ref,Result,Micros},worker(Pool,C,Socket,Activity);
                false->
                    %% Never advertise a dead or uncertain connection as idle:
                    %% the pool could assign a player request before its EXIT.
                    unlink(C),exit(C,kill),exit({connection_retired,Result,Micros})
            end
    end.
ecology_evaluate(Fun)->
    Previous=process_flag(priority,normal),
    try Fun() after process_flag(priority,Previous) end.
terminate(_,State) ->
    [exit(Pid,shutdown) || Pid <- maps:keys(maps:get(workers,State))], ok.

%% A fixed request vocabulary keeps telemetry cardinality bounded.
request_class({combat_owner,_,_,Q})->request_class(Q);
request_class({runtime,_,Q})->request_class(Q);
request_class({region_owner,_,Q})->request_class(Q);
request_class(Q) when is_tuple(Q)->case element(1,Q) of
    claim_command->db_command;
    finish_command->db_command;
    checkpoint->db_checkpoint;
    load_player->db_player_load;
    get_player_identity->db_identity;
    get_player_location->db_player_state;
    get_entity_state->db_player_state;
    get_account->db_auth;
    create_account->db_auth;
    live_mutate->db_mutation;
    mutate->db_mutation;
    get_chunk->db_terrain;
    object_bundle->db_objects;
    chunk_overview->db_overview;
    _->db_other
end;
request_class(_)->db_other.

-ifdef(TEST).
-include_lib("eunit/include/eunit.hrl").
with_background_admission(Fun)->
    ets:new(?MODULE,[named_table,public,set]),
    A=atomics:new(2,[]),E=atomics:new(2,[]),P=atomics:new(1,[]),
    Now=erlang:monotonic_time(millisecond),
    atomics:put(A,2,4),atomics:put(E,2,Now-1),atomics:put(P,1,Now-1),
    ets:insert(?MODULE,[{handle,self(),A,36},{ecology,E},{foreground_pressure,P}]),
    Environment={runtime,1,{environment,<<"test">>,1,0,0,erlang:system_time(millisecond),#{},[]}},
    Ecology={runtime,1,{ecology_work,<<"test">>,1,1}},
    try Fun(A,E,P,Environment,Ecology) after ets:delete(?MODULE) end.

take_environment_submission(Ref,A)->
    receive {submit,_,Ref,_,_}->atomics:sub(A,1,1),ok
    after 1000->error(missing_environment_submission) end.

completed_ecology_pacing_does_not_block_environment_test()->
    with_background_admission(fun(A,E,_P,Environment,Ecology)->
        {ok,_,Ref}=submit_ecology(Ecology),
        Request=receive {submit_ecology,_,Ref,_}=Message->Message
            after 1000->error(missing_ecology_submission) end,
        S0=#{admission=>A,ecology=>E,idle=>[self(),a,b,c],busy=>#{},queue=>queue:new(),ecology_worker=>none},
        {noreply,S1}=handle_info(Request,S0),
        receive {run,Ref,Ecology}->ok after 1000->error(missing_ecology_dispatch) end,
        {noreply,_}=handle_info({completed,self(),Ref,{ok,idle},1000},S1),
        receive {yonder_db,Ref,{ok,idle}}->ok after 1000->error(missing_ecology_completion) end,
        ?assert(atomics:get(E,2)>erlang:monotonic_time(millisecond)),
        ?assertEqual({error,busy},submit_ecology(Ecology)),
        {ok,_,EnvironmentRef}=submit_environment(Environment),
        take_environment_submission(EnvironmentRef,A)
    end).

foreground_pressure_pauses_both_background_lanes_test()->
    with_background_admission(fun(A,E,P,Environment,Ecology)->
        ok=foreground_pressure(),
        Now=erlang:monotonic_time(millisecond),
        ?assert(atomics:get(E,2)>Now),?assert(atomics:get(P,1)>Now),
        ?assertEqual({error,busy},submit_ecology(Ecology)),
        ?assertEqual({error,busy},submit_environment(Environment)),
        %% A later pressure report cannot shorten a longer existing pause.
        Until=Now+5000,atomics:put(E,2,Until),atomics:put(P,1,Until),
        ok=foreground_pressure(),
        ?assertEqual(Until,atomics:get(E,2)),?assertEqual(Until,atomics:get(P,1)),
        atomics:put(P,1,Now-1),
        {ok,_,Ref}=submit_environment(Environment),take_environment_submission(Ref,A),
        ?assertEqual({error,busy},submit_ecology(Ecology))
    end).

environment_admission_preserves_foreground_headroom_test()->
    with_background_admission(fun(A,_E,_P,Environment,_Ecology)->
        lists:foreach(fun({Connected,Admitted,Allowed})->
            atomics:put(A,2,Connected),atomics:put(A,1,Admitted),
            case Allowed of
                true->{ok,_,Ref}=submit_environment(Environment),take_environment_submission(Ref,A);
                false->?assertEqual({error,busy},submit_environment(Environment))
            end,
            ?assertEqual(Admitted,atomics:get(A,1))
        end,[{0,0,false},{1,0,false},{2,0,true},{2,1,false},{4,1,true},{4,2,false},{8,3,true},{8,4,false}])
    end).

environment_admission_counts_active_ecology_test()->
    with_background_admission(fun(A,E,_P,Environment,_Ecology)->
        atomics:put(E,1,1),
        %% A two-worker pool cannot run both background lanes and still leave
        %% foreground capacity. A four-worker pool must retain two workers.
        atomics:put(A,2,2),
        ?assertEqual({error,busy},submit_environment(Environment)),
        atomics:put(A,2,4),atomics:put(A,1,1),
        ?assertEqual({error,busy},submit_environment(Environment)),
        atomics:put(A,1,0),
        {ok,_,Ref}=submit_environment(Environment),
        ?assertEqual(2,atomics:get(A,2)-atomics:get(A,1)-atomics:get(E,1)),
        take_environment_submission(Ref,A),
        ?assertEqual(1,atomics:get(E,1))
    end).

capacity_completion_wakes_one_waiter_and_rechecks_races_test()->
    A=atomics:new(2,[]),E=atomics:new(2,[]),atomics:put(A,2,4),atomics:put(A,1,2),
    atomics:put(E,2,erlang:monotonic_time(millisecond)-1),
    Ref=make_ref(),JobRef=make_ref(),Timer=erlang:send_after(60000,self(),unused_timeout),
    Job=#{recipient=>self(),ref=>JobRef,request=>health,timer=>Timer},
    S0=#{admission=>A,ecology=>E,idle=>[a,b],busy=>#{working=>Job,other=>#{}},
        queue=>queue:new(),ecology_worker=>a},
    {noreply,S1}=handle_info({await_ecology_capacity,self(),Ref},S0),
    ?assertMatch({_,Ref,_},maps:get(ecology_waiter,S1)),
    receive {ecology_capacity,Ref}->error(premature_capacity) after 0->ok end,
    %% This short gap ends before a250ms poll, but completion wakes the waiter.
    {noreply,S2}=handle_info({completed,working,JobRef,ok,1000},S1),
    receive {ecology_capacity,Ref}->ok after 0->error(missed_capacity_gap) end,
    ?assertEqual(none,maps:get(ecology_waiter,S2)),
    _=dispatch(S2),
    receive {ecology_capacity,_}->error(duplicate_capacity_wake) after 0->ok end,
    %% Foreground arrival after the hint still wins both admission checks.
    atomics:put(A,1,2),atomics:put(E,1,1),RequestRef=make_ref(),
    {noreply,S2}=handle_info({submit_ecology,self(),RequestRef,unused_request},S2),
    receive {yonder_db,RequestRef,{error,busy}}->ok after 0->error(pressure_not_rechecked) end,
    ?assertEqual(0,atomics:get(E,1)),
    receive {yonder_db,JobRef,ok}->ok after 0->error(missing_foreground_reply) end.

capacity_waiter_coalesces_and_discards_dead_callers_test()->
    A=atomics:new(2,[]),E=atomics:new(2,[]),atomics:put(A,2,4),atomics:put(A,1,4),
    S0=#{admission=>A,ecology=>E,idle=>[],busy=>#{},queue=>queue:new(),ecology_worker=>none},
    Ref=make_ref(),S1=register_ecology_waiter(self(),Ref,S0),
    ?assertEqual(S1,register_ecology_waiter(self(),Ref,S1)),
    Other=spawn(fun()->receive stop->ok end end),OtherRef=make_ref(),
    ?assertEqual(S1,register_ecology_waiter(Other,OtherRef,S1)),
    {noreply,S1}=handle_info({cancel_ecology_capacity,self(),make_ref()},S1),
    {noreply,S2}=handle_info({cancel_ecology_capacity,self(),Ref},S1),
    ?assertEqual(none,maps:get(ecology_waiter,S2)),
    S3=register_ecology_waiter(Other,OtherRef,S2),
    {Other,OtherRef,Monitor}=maps:get(ecology_waiter,S3),Other!stop,
    receive {'DOWN',Monitor,process,Other,normal}=Down->
        {noreply,S4}=handle_info(Down,S3),
        ?assertEqual(none,maps:get(ecology_waiter,S4)),
        ?assertEqual(S4,register_ecology_waiter(Other,make_ref(),S4))
    after 1000->error(missing_waiter_down) end.

capacity_notification_respects_extended_cooldown_test()->
    A=atomics:new(2,[]),E=atomics:new(2,[]),atomics:put(A,2,4),
    Now=erlang:monotonic_time(millisecond),atomics:put(E,2,Now+500),Ref=make_ref(),
    S0=#{admission=>A,ecology=>E,idle=>[a,b,c,d],busy=>#{},queue=>queue:new(),ecology_worker=>a},
    {noreply,S1}=handle_info({await_ecology_capacity,self(),Ref},S0),
    ?assert(is_reference(maps:get(ecology_wake_timer,S1))),
    atomics:put(E,2,Now+1000),erlang:cancel_timer(maps:get(ecology_wake_timer,S1)),
    {noreply,S2}=handle_info({ecology_capacity_due,Ref},S1),
    ?assert(is_reference(maps:get(ecology_wake_timer,S2))),
    receive {ecology_capacity,_}->error(cooldown_ignored) after 0->ok end,
    {noreply,S2}=handle_info({ecology_capacity_due,make_ref()},S2),
    atomics:put(E,2,Now-1),erlang:cancel_timer(maps:get(ecology_wake_timer,S2)),
    {noreply,S3}=handle_info({ecology_capacity_due,Ref},S2),
    receive {ecology_capacity,Ref}->ok after 0->error(missed_cooldown_end) end,
    ?assertEqual(none,maps:get(ecology_waiter,S3)),
    %% Registration after the completion is just as safe as registering
    %% before it: no future foreground completion is needed for the wake.
    LateRef=make_ref(),{noreply,S4}=handle_info({await_ecology_capacity,self(),LateRef},S3),
    receive {ecology_capacity,LateRef}->ok after 0->error(lost_registration_race) end,
    ?assertEqual(none,maps:get(ecology_waiter,S4)).

background_connection_affinity_preserves_foreground_capacity_test()->
    ?assertEqual(a,ecology_worker([a,b,c],none)),
    ?assertEqual(b,ecology_worker([a,b,c],b)),
    ?assertEqual(none,ecology_worker([a,c],b)),
    ?assertEqual(none,ecology_worker([a,c],replacing)),
    ?assertEqual({a,[b,c]},foreground_worker([b,a,c],b)),
    ?assertEqual({a,[b,c]},foreground_worker([a,b,c],b)),
    ?assertEqual({b,[]},foreground_worker([b],b)).
shared_admission_deadline_test()->
    ?assertEqual({error,busy},submit(health,erlang:monotonic_time(millisecond)-1)),
    ets:new(?MODULE,[named_table,public,set]),
    A=atomics:new(2,[]),atomics:put(A,2,1),
    ets:insert(?MODULE,{handle,self(),A,1}),
    try
        Before=erlang:monotonic_time(millisecond),
        {ok,_,Ref}=submit(health,Before+60000),
        After=erlang:monotonic_time(millisecond),
        receive {submit,_,Ref,health,Deadline}->
            ?assert(Deadline>=Before+3000),?assert(Deadline=<After+3000)
        after 1000->error(missing_submit) end
    after ets:delete(?MODULE) end.
ecological_calculation_restores_lock_holder_priority_test()->
    {P,M}=spawn_monitor(fun()->
        process_flag(priority,high),
        ecology_evaluate(fun()->?assertEqual({priority,normal},process_info(self(),priority)) end),
        ?assertEqual({priority,high},process_info(self(),priority)),
        ?assertException(error,failed_job,ecology_evaluate(fun()->error(failed_job) end)),
        ?assertEqual({priority,high},process_info(self(),priority)),
        process_flag(priority,normal),ecology_evaluate(fun()->ok end),
        ?assertEqual({priority,normal},process_info(self(),priority))
    end),
    receive {'DOWN',M,process,P,Reason}->?assertEqual(normal,Reason)
    after 1000->error(priority_test_timeout) end.
-endif.

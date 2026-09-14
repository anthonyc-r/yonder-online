-module(yonder_db_pool).
-behaviour(gen_server).
-export([start_link/1, submit/1, request/1, status/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

%% Admission occurs BEFORE a message reaches the pool mailbox. A busy worker
%% receives exactly one job. The driver never receives an unbounded pipeline.
start_link(Options) -> gen_server:start_link({local,?MODULE},?MODULE,Options,[]).
submit(Request) ->
    case yonder_pg:valid_request(Request) andalso erlang:external_size(Request) =< 131072 of
        false -> {error,invalid_request};
        true -> admit(Request)
    end.
admit(Request) ->
    try
        [{handle,Pid,A,Limit}] = ets:lookup(?MODULE,handle),
        case atomics:get(A,2) of
            0 -> {error,unavailable};
            _ ->
                case atomics:add_get(A,1,1) > Limit of
                    true -> atomics:sub(A,1,1), yonder_metrics:add(db_admission_busy), yonder_metrics:add({db_rejected,request_class(Request)}), {error,busy};
                    false ->
                        Ref = make_ref(),
                        Deadline = erlang:monotonic_time(millisecond)+3000,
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
    Size = maps:get(size,Options,4), Queue = maps:get(queue_limit,Options,32),
    true = Size > 0 andalso Size =< 32 andalso Queue >= 0 andalso Queue =< 1024,
    A = atomics:new(2,[]),
    ets:new(?MODULE,[named_table,protected,set]),
    ets:insert(?MODULE,{handle,self(),A,Size+Queue}),
    Workers = maps:from_list([{spawn_worker(Options),false} || _ <- lists:seq(1,Size)]),
    {ok,#{options=>Options,workers=>Workers,idle=>[],busy=>#{},queue=>queue:new(),admission=>A}}.
handle_call(status,_,State) ->
    {reply,#{connected=>atomics:get(maps:get(admission,State),2),
        admitted=>atomics:get(maps:get(admission,State),1),
        busy=>map_size(maps:get(busy,State)),waiting=>queue:len(maps:get(queue,State))},State};
handle_call(_,_,State) -> {reply,{error,unknown},State}.
handle_cast(_,State) -> {noreply,State}.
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
            yonder_metrics:observe(database,Micros),
            yonder_metrics:observe(request_class(maps:get(request,Job)),Micros),
            {noreply,dispatch(State#{busy=>maps:remove(Worker,maps:get(busy,State)),
                                    idle=>[Worker|maps:get(idle,State)]})};
        _ -> {noreply,State}
    end;
handle_info({timeout,Worker,Ref},State) ->
    case maps:get(Worker,maps:get(busy,State),none) of
        #{ref:=Ref}=Job ->
            complete(Job,{error,outcome_unknown},State),
            exit(Worker,kill),
            {noreply,State#{busy=>maps:remove(Worker,maps:get(busy,State))}};
        _ -> {noreply,State}
    end;
handle_info({'EXIT',Worker,_},State) ->
    case maps:take(Worker,maps:get(workers,State)) of
        error -> {noreply,State};
        {Connected,Workers} ->
            case Connected of true -> atomics:sub(maps:get(admission,State),2,1); false -> ok end,
            case maps:get(Worker,maps:get(busy,State),none) of
                none -> ok;
                Job -> erlang:cancel_timer(maps:get(timer,Job)), complete(Job,{error,outcome_unknown},State)
            end,
            erlang:send_after(1000,self(),replace_worker),
            State1 = State#{workers=>Workers,busy=>maps:remove(Worker,maps:get(busy,State)),
                            idle=>lists:delete(Worker,maps:get(idle,State))},
            {noreply,fail_waiting_if_offline(State1)}
    end;
handle_info(replace_worker,State) ->
    Worker = spawn_worker(maps:get(options,State)),
    {noreply,State#{workers=>(maps:get(workers,State))#{Worker=>false}}};
handle_info(_,State) -> {noreply,State}.

dispatch(#{idle:=[]}=State) -> State;
dispatch(#{idle:=[Worker|Idle],queue:=Queue}=State) ->
    case queue:out(Queue) of
        {empty,_} -> State;
        {{value,Job},Rest} ->
            Remaining = maps:get(deadline,Job)-erlang:monotonic_time(millisecond),
            case Remaining > 0 of
                false -> yonder_metrics:add(db_queue_expired),complete(Job,{error,busy},State), dispatch(State#{queue=>Rest});
                true ->
                    yonder_metrics:observe(database_queue,3000000-Remaining*1000),
                    Ref = maps:get(ref,Job),
                    Timer = erlang:send_after(Remaining,self(),{timeout,Worker,Ref}),
                    Worker ! {run,Ref,maps:get(request,Job)},
                    dispatch(State#{idle=>Idle,queue=>Rest,busy=>(maps:get(busy,State))#{Worker=>Job#{timer=>Timer}}})
            end
    end.
complete(#{recipient:=Pid,ref:=Ref},Result,State) ->
    atomics:sub(maps:get(admission,State),1,1),
    Pid ! {yonder_db,Ref,Result}.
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
        Connection = maps:get(connection,Options),
        case epgsql:connect(Connection#{timeout=>1000,socket_active=>16,application_name=>"yonder-storage"}) of
            {ok,C} ->
                _=sys:replace_state(C,fun(S)->process_flag(priority,high),S end),
                {ok,_,_} = epgsql:squery(C,"SET statement_timeout = '2s'"),
                {ok,_,_} = epgsql:squery(C,"SET lock_timeout = '1s'"),
                {ok,_,_} = epgsql:squery(C,"SET synchronous_commit = on"),
                case yonder_pg:ready(C) of
                    ok -> Pool ! {ready,self()}, worker(Pool,C);
                    {error,_} -> epgsql:close(C), exit(schema_not_ready)
                end;
            {error,_} -> exit(database_unavailable)
        end
    end).
worker(Pool,C) ->
    receive
        {run,Ref,Request} ->
            Start = erlang:monotonic_time(microsecond),
            Result = yonder_pg:execute(C,Request),
            Pool ! {completed,self(),Ref,Result,erlang:monotonic_time(microsecond)-Start},
            worker(Pool,C)
    end.
terminate(_,State) ->
    [exit(Pid,shutdown) || Pid <- maps:keys(maps:get(workers,State))], ok.

%% A fixed request vocabulary keeps telemetry cardinality bounded.
request_class({combat_owner,_,_,Q})->request_class(Q);
request_class({runtime,_,Q})->request_class(Q);
request_class({region_owner,_,Q})->request_class(Q);
request_class(Q) when is_tuple(Q)->case element(1,Q) of
    checkpoint->db_checkpoint;
    load_player->db_player_load;
    get_player_identity->db_identity;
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

-module(yonder_outbox).
-behaviour(gen_server).
-export([start_link/0, register/0, push/2, push_many/2, push_poses/2, drain/2, ready/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

%% Producers reserve space before retaining a frame. Poses use CAS replacement,
%% reliable events use ordered unique keys. One wakeup per nonempty outbox.
-define(LIMIT, 2097152).
start_link() -> gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).
init([]) ->
    ets:new(?MODULE, [named_table, protected, set]),
    {ok, #{}}.
register() ->
    Table = ets:new(?MODULE, [public, ordered_set, {write_concurrency, true}]),
    Counters = atomics:new(2, []),
    ok = gen_server:call(?MODULE, {register, self(), Table, Counters}),
    {Table, Counters}.
handle_call({register, Pid, Table, Counters}, _, State) ->
    Ref = monitor(process, Pid),
    ets:insert(?MODULE, {Pid, Table, Counters}),
    {reply, ok, State#{Ref => Pid}};
handle_call(_, _, State) -> {reply, {error, unknown}, State}.
handle_cast(_, State) -> {noreply, State}.
handle_info({'DOWN', Ref, process, _, _}, State) ->
    case maps:take(Ref, State) of
        {Pid, Next} -> ets:delete(?MODULE, Pid), {noreply, Next};
        error -> {noreply, State}
    end;
handle_info(_, State) -> {noreply, State}.

push(Pid, Msg) ->
    case ets:whereis(?MODULE) of
        undefined -> Pid ! {push, Msg}; %% Standalone callback microbenchmark.
        _ -> enqueue(Pid, Msg, yonder_proto:encode(Msg))
    end.

push_many(Pids, Msg) ->
    case ets:whereis(?MODULE) of
        undefined -> lists:foreach(fun(Pid) -> Pid ! {push,Msg} end,Pids);
        _ ->
            Bin = yonder_proto:encode(Msg),
            lists:foreach(fun(Pid) -> enqueue(Pid,Msg,Bin) end,Pids)
    end.

%% Prepared rows are shared across observers. Wake the session after this
%% bounded publication slice is inserted so it can form useful wire batches.
push_poses(Pid,Rows) when length(Rows) =< 256 ->
    case ets:whereis(?MODULE) of
        undefined -> lists:foreach(fun({Msg,_}) -> Pid ! {push,Msg} end,Rows);
        _ ->
            lists:foreach(fun({Msg,Bin}) -> enqueue(Pid,Msg,Bin,false) end,Rows),
            try case ets:lookup(?MODULE,Pid) of
                [{Pid,_,Counters}] -> wake(Pid,Counters);
                [] -> ok
            end catch error:badarg -> ok end
    end.

enqueue(Pid, Msg, Bin) -> enqueue(Pid,Msg,Bin,true).
enqueue(Pid, Msg, Bin, Wake) ->
    try case ets:lookup(?MODULE, Pid) of
        [{Pid, Table, Counters}] ->
            lifecycle_barrier(Table,Counters,Msg),
            Cost = byte_size(Bin)+1024,
            case atomics:add_get(Counters, 1, Cost) > ?LIMIT of
                true ->
                    atomics:sub(Counters, 1, Cost),
                    yonder_metrics:add(slow_consumer_disconnects),
                    exit(Pid, shutdown);
                false ->
                    Key = key(Msg),
                    replace(Table, Counters, Key, Bin, Cost, tag(Msg)),
                    case Wake of true -> wake(Pid,Counters); false -> ok end
            end;
        [] -> Pid ! {push, Msg} %% Diagnostic callback probe sinks, never TCP sessions.
    end catch error:badarg -> ok end.

key({item_spawned,#{id:=Id}}) when Id bsr 56=:=5 -> {2,Id};
key({vessel_state,#{id:=Id}}) -> {3,Id};
key({player_moved, Id, _, _, _, _}) -> {1, Id};
key({input_ack, _, _, _, _, _}) -> {1, -1};
key(_) -> {0, erlang:unique_integer([monotonic, positive])}.
tag({item_spawned,#{id:=Id,tile_x:=X,tile_y:=Y}}) when Id bsr 56=:=5 -> {chunk,X div 32,Y div 32};
tag({vessel_state,#{tile_x:=X,tile_y:=Y}}) -> {chunk,X div 32,Y div 32};
tag({chunk_begin,_,#{x:=X,y:=Y}})->{chunk,X,Y};
tag({object_page,_,_,_,#{x:=X,y:=Y}})->{chunk,X,Y};
tag({chunk_data,#{x := X,y := Y}}) -> {chunk,X,Y};
tag(_) -> none.

%% A queued pose must not cross a removal/respawn and undo reliable state.
%% Current gameplay has one world producer; regional owners must retain that
%% single-writer guarantee (fenced ownership) when they replace the world.
lifecycle_barrier(Table,Counters,{item_removed,Id}) -> discard(Table,Counters,{2,Id}),discard(Table,Counters,{3,Id});
lifecycle_barrier(Table,Counters,{player_left,Id}) -> discard(Table,Counters,{1,Id});
lifecycle_barrier(Table,Counters,{player_joined,Id,_,_,_,_,_}) -> discard(Table,Counters,{1,Id});
lifecycle_barrier(Table,Counters,{player_respawned,_,_,_,_}) ->
    [discard(Table,Counters,Key) || Key <- ets:select(Table,[{{{1,'$1'},'_','_','_'},[],[{{1,'$1'}}]}])], ok;
lifecycle_barrier(Table,Counters,{chunk_begin,_,#{x:=X,y:=Y}})->cancel_chunk(Table,Counters,X,Y);
lifecycle_barrier(Table,Counters,{chunk_unload,{X,Y}}) -> cancel_chunk(Table,Counters,X,Y);
lifecycle_barrier(Table,Counters,{chunk_unload,X,Y}) -> cancel_chunk(Table,Counters,X,Y);
lifecycle_barrier(_,_,_) -> ok.
cancel_chunk(Table,Counters,X,Y) ->
    %% Scan only this explicitly bounded outbox, never world data. Keep chunk
    %% frames in reliable FIFO order until terrain revisions permit a separate
    %% stream lane without applying an old snapshot after a newer edit.
    Keys = ets:select(Table,[{{'$1','_','_',{chunk,X,Y}},[],['$1']}]),
    lists:foreach(fun(Key) -> discard(Table,Counters,Key) end,Keys),
    yonder_metrics:add(terrain_frames_cancelled,length(Keys)).
discard(Table,Counters,Key) ->
    case ets:take(Table,Key) of
        [{_,_,Cost,_}] -> atomics:sub(Counters,1,Cost);
        [] -> ok
    end.

replace(Table, Counters, Key, Bin, Cost, Tag) ->
    New = {Key, Bin, Cost, Tag},
    case ets:lookup(Table, Key) of
        [] ->
            case ets:insert_new(Table, New) of
                true -> ok;
                false -> replace(Table, Counters, Key, Bin, Cost, Tag)
            end;
        [Old] ->
            case ets:select_replace(Table, [{Old, [], [{const, New}]}]) of
                1 -> atomics:sub(Counters, 1, element(3, Old)),
                     yonder_metrics:add(poses_coalesced);
                0 -> replace(Table, Counters, Key, Bin, Cost, Tag)
            end
    end.
wake(Pid, Counters) ->
    case atomics:exchange(Counters, 2, 1) of
        0 -> Pid ! flush_outbox;
        1 -> ok
    end.
drain({Table, Counters}, Limit) -> batch_poses(drain(Table, Counters, Limit, []),[],0,[]).
drain(_, _, 0, Acc) -> lists:reverse(Acc);
drain(Table, Counters, Limit, Acc) ->
    case ets:first(Table) of
        '$end_of_table' -> lists:reverse(Acc);
        Key ->
            case ets:take(Table, Key) of
                [{_, Bin, Cost, _}] ->
                    atomics:sub(Counters, 1, Cost),
                    drain(Table, Counters, Limit-1, [Bin|Acc]);
                [] -> drain(Table, Counters, Limit, Acc)
            end
    end.
ready({Table, Counters}) ->
    atomics:put(Counters, 2, 0),
    case ets:first(Table) of
        '$end_of_table' -> ok;
        _ -> wake(self(), Counters)
    end.

%% Combine only consecutive pose frames, preserving every lifecycle boundary.
%% Pending state remains per entity until drain, so replacement/cancellation is
%% still possible and a prepared stale batch never sits behind a respawn.
batch_poses([<<26:32/little,106:16/little,Row:24/binary>>|Rest],Rows,N,Acc) when N < 256 ->
    batch_poses(Rest,[Row|Rows],N+1,Acc);
batch_poses(Rest,[_|_]=Rows,N,Acc) ->
    yonder_metrics:add(pose_batches), yonder_metrics:add(poses_batched,N),
    Bin = yonder_proto:encode({packed_poses,iolist_to_binary(lists:reverse(Rows))}),
    batch_poses(Rest,[],0,[Bin|Acc]);
batch_poses([Bin|Rest],[],0,Acc) -> batch_poses(Rest,[],0,[Bin|Acc]);
batch_poses([],[],0,Acc) -> lists:reverse(Acc).

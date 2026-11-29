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
            try case ets:lookup(?MODULE,Pid) of
                [{Pid,Table,Counters}] -> enqueue_poses(Pid,Rows,Table,Counters);
                [] -> lists:foreach(fun({Msg,_}) -> Pid ! {push,Msg} end,Rows)
            end catch error:badarg -> ok end
    end.

enqueue_poses(Pid,Rows,Table,Counters) ->
    %% A publication slice belongs to one registration. Wake those same
    %% counters even if the session re-registers while rows are inserted; the
    %% next slice will resolve the replacement. A deleted table stays a caught
    %% no-op rather than bypassing the TCP outbox with direct push messages.
    lists:foreach(fun({Msg,Bin}) ->
        enqueue_registered(Pid,Msg,Bin,false,Table,Counters)
    end,Rows),
    wake(Pid,Counters),
    ok.

enqueue(Pid, Msg, Bin) -> enqueue(Pid,Msg,Bin,true).
enqueue(Pid, Msg, Bin, Wake) ->
    try case ets:lookup(?MODULE, Pid) of
        [{Pid, Table, Counters}] ->
            enqueue_registered(Pid,Msg,Bin,Wake,Table,Counters);
        [] -> Pid ! {push, Msg} %% Diagnostic callback probe sinks, never TCP sessions.
    end catch error:badarg -> ok end.

enqueue_registered(Pid,Msg,Bin,Wake,Table,Counters) ->
    try
        lifecycle_barrier(Table,Counters,Msg),
        %% Ecology may coalesce a short delta into a 1 KiB snapshot. Charge
        %% that maximum before retaining either form; never grow an entry
        %% after admission without accounting for the extra bytes.
        Cost = case Msg of {environment,_,_,_,_}->8192;{environment_delta,_,_,_,_,_}->8192;{ecology,_,_,_}->2198;_->byte_size(Bin)+1024 end,
        case atomics:add_get(Counters, 1, Cost) > ?LIMIT of
            true ->
                atomics:sub(Counters, 1, Cost),
                disconnect_overflow(Pid,Table,Counters);
            false ->
                Key = key(Msg),
                try
                    replace(Table, Counters, Key, Bin, Cost, tag(Msg)),
                    case Wake of true -> wake(Pid,Counters); false -> ok end
                catch error:badarg ->
                    %% Session deletion can win after reservation. No entry
                    %% was retained, so do not leave charges on an old box.
                    atomics:sub(Counters,1,Cost),ok
                end
        end
    catch error:badarg -> ok end.

disconnect_overflow(Pid,Table,Counters) ->
    %% This exceptional path may recheck registration: an abandoned batch
    %% must not disconnect a same-PID replacement for the old box's backlog.
    case ets:lookup(?MODULE,Pid) of
        [{Pid,Table,Counters}] ->
            case ets:info(Table,owner) of
                undefined -> ok;
                _ -> yonder_metrics:add(slow_consumer_disconnects),exit(Pid,shutdown)
            end;
        _ -> ok
    end.

key({item_spawned,#{id:=Id}}) when Id bsr 56=:=5 -> {2,Id};
key({vessel_state,#{id:=Id}}) -> {3,Id};
key({player_moved, Id, _, _, _, _}) -> {1, Id};
key({input_ack, _, _, _, _, _}) -> {1, -1};
key({environment_delta,X,Y,_,_,_})->{5,X,Y};
key({environment,X,Y,_,_})->{5,X,Y};
key({ecology,X,Y,_}) -> {4,X,Y};
key(_) -> {0, erlang:unique_integer([monotonic, positive])}.
tag({item_spawned,#{id:=Id,tile_x:=X,tile_y:=Y}}) when Id bsr 56=:=5 -> {chunk,X div 32,Y div 32};
tag({vessel_state,#{tile_x:=X,tile_y:=Y}}) -> {chunk,X div 32,Y div 32};
tag({environment_delta,X,Y,_,_,_})->{chunk,X,Y};
tag({environment,X,Y,_,_})->{chunk,X,Y};
tag({ecology,X,Y,_})->{chunk,X,Y};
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
    %% Sessions normally drain between publication slices, so an empty key
    %% needs only one ETS operation. A conflicting row can still be drained
    %% or replaced before the lookup/CAS; retry with the same reservation.
    case ets:insert_new(Table, New) of
        true -> ok;
        false ->
            case ets:lookup(Table, Key) of
                [] -> replace(Table, Counters, Key, Bin, Cost, Tag);
                [Old] ->
                    Merged=case Key of {5,X,Y}->{Key,merge_environment(X,Y,element(2,Old),Bin),Cost,Tag};{4,X,Y}->{Key,merge_ecology(X,Y,element(2,Old),Bin),Cost,Tag};_->New end,
                    case ets:select_replace(Table, [{Old, [], [{const, Merged}]}]) of
                        1 -> atomics:sub(Counters, 1, element(3, Old)),
                             yonder_metrics:add(case Key of {4,_,_}->ecology_updates_coalesced;_->poses_coalesced end);
                        0 -> replace(Table, Counters, Key, Bin, Cost, Tag)
                    end
            end
    end.

%% Each chunk has one queued surface update. Publications from the cache and
%% an initial stream can race: retain the higher revision. When two deltas
%% accumulate, use the resident snapshot instead of dropping their base state.
%% No storage read, ecological advancement or height data is involved.
merge_ecology(X,Y,<<_:32,158:16/little,X:16/little,Y:16/little,Old/binary>>=OldBin,
                    <<_:32,158:16/little,X:16/little,Y:16/little,New/binary>>=NewBin)->
    Merged=merge_ecology_packets(X,Y,Old,New,OldBin,NewBin),
    Spring=fun(<<1,0,_:64,_:1024/binary,"SP",Mask:128/binary>>)->Mask;(_)->none end,
    Mask=case Spring(New) of none->Spring(Old);Found->Found end,
    case {Merged,Mask} of
        {<<_:32,158:16/little,X:16/little,Y:16/little,1,0,R:64/little,S:1024/binary>>,M} when is_binary(M)->
            yonder_proto:encode({ecology,X,Y,<<1,0,R:64/little,S/binary,"SP",M/binary>>});
        _->Merged end.
merge_ecology_packets(X,Y,Old,New,OldBin,NewBin)->
    OR=ecology_revision(Old),NR=ecology_revision(New),
    case NR<OR orelse (NR=:=OR andalso binary:at(New,1)=/=0) of
        true->OldBin;
        false->case New of
            <<1,0,_/binary>>->NewBin;
            _->Current=case Old of <<1,0,R:64/little,S:1024/binary,_/binary>>->{R,S};_->none end,
                case yonder_ecology:apply_packet(Current,New) of
                    {ok,{R1,S1}}->yonder_proto:encode({ecology,X,Y,<<1,0,R1:64/little,S1/binary>>});
                    _->case yonder_ecology_cache:peek({X,Y}) of
                        {R2,S2} when R2>=NR->yonder_proto:encode({ecology,X,Y,<<1,0,R2:64/little,S2/binary>>});
                        %% An eviction can overtake publication. The exact-base
                        %% wire check then requests a bounded snapshot recovery.
                        _->NewBin end
                end
        end
    end.
ecology_revision(<<1,0,R:64/little,_/binary>>)->R;
ecology_revision(<<1,1,_:64,R:64/little,_/binary>>)->R.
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
                    case Bin of <<_:32,158:16/little,_/binary>>->yonder_metrics:add(ecology_emitted_bytes,byte_size(Bin));_->ok end,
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

merge_environment(X,Y,Old,New)->
    case yonder_environment_cache:peek({X,Y}) of
        {R,B}->yonder_proto:encode({environment,X,Y,R,B});
        none->case environment_revision(Old)>environment_revision(New) of true->Old;false->New end
    end.
environment_revision(<<_:32,159:16/little,_:32,R:64/little,_/binary>>)->R;
environment_revision(<<_:32,160:16/little,_:32,_:64,R:64/little,_/binary>>)->R.

-ifdef(TEST).
-include_lib("eunit/include/eunit.hrl").

pose_batch_registration_race_test() ->
    {ok,Registry}=start_link(),
    {OldTable,OldCounters}=OldBox=register(),
    {NewTable,NewCounters}=NewBox=register(),
    Msg={player_moved,7,8.0,9.0,10.0,0.0},Rows=[{Msg,yonder_proto:encode(Msg)}],
    try
        %% Pause conceptually just after the batch's lookup: re-registration
        %% has already published the new box, but this slice captured OldBox.
        %% Rows and wakeup must use one generation, never half of each.
        enqueue_poses(self(),Rows,OldTable,OldCounters),
        ?assertEqual(1,ets:info(OldTable,size)),
        ?assertEqual(0,ets:info(NewTable,size)),
        ?assertEqual(1,atomics:get(OldCounters,2)),
        ?assertEqual(0,atomics:get(NewCounters,2)),
        receive flush_outbox->ok after 1000->error(missing_captured_wakeup) end,
        ?assertEqual([yonder_proto:encode({pose_batch,[{7,8.0,9.0,10.0,0.0}]})],drain(OldBox,64)),
        ?assertEqual(0,atomics:get(OldCounters,1)),
        %% A retired registration's backlog must not disconnect the current
        %% one. Model a full captured box without allocating 2 MiB of frames.
        atomics:put(OldCounters,1,?LIMIT),
        ?assertEqual(ok,enqueue_poses(self(),Rows,OldTable,OldCounters)),
        ?assertEqual(?LIMIT,atomics:get(OldCounters,1)),
        atomics:put(OldCounters,1,0),
        %% A captured table can disappear before insertion. It must never
        %% switch to direct delivery or write into the replacement box.
        ets:delete(OldTable),
        ?assertEqual(ok,enqueue_poses(self(),lists:duplicate(256,hd(Rows)),OldTable,OldCounters)),
        ?assertEqual(0,atomics:get(OldCounters,1)),
        ?assertEqual(0,ets:info(NewTable,size)),
        receive {push,_}->error(deleted_registration_fallback) after 0->ok end,
        push_poses(self(),Rows),
        ?assertEqual(1,ets:info(NewTable,size)),
        receive flush_outbox->ok after 1000->error(missing_replacement_wakeup) end,
        ?assertEqual([yonder_proto:encode({pose_batch,[{7,8.0,9.0,10.0,0.0}]})],drain(NewBox,64)),
        ?assertEqual(0,atomics:get(NewCounters,1)),
        receive flush_outbox->error(duplicate_wakeup) after 0->ok end
    after
        case ets:info(OldTable) of undefined->ok;_->ets:delete(OldTable) end,
        ets:delete(NewTable),gen_server:stop(Registry),
        receive flush_outbox->ok after 0->ok end
    end.
-endif.

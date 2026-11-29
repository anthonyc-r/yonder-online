-module(yonder_live_checkpoints).
-export([new/0,register/2,remove/2,tick/3,handle/3,status/2]).

new() -> #{schedule=>yonder_checkpoints:new(),pending=>#{},monitors=>#{}}.
register(State,Player) ->
    {Id,Epoch,Sequence}=yonder_store_pg:checkpoint_identity(Player),
    case yonder_checkpoints:register(maps:get(schedule,State),Id,Epoch,Sequence,
            erlang:monotonic_time(millisecond)) of
        {ok,Schedule} -> State#{schedule=>Schedule};
        {error,already_registered,_} -> State;
        {error,Reason,_} -> error({checkpoint_registration,Reason})
    end.
remove(State,Id) -> State#{schedule=>yonder_checkpoints:remove(maps:get(schedule,State),Id)}.
tick(State,Players,Now) ->
    {Due,Schedule}=yonder_checkpoints:due(maps:get(schedule,State),Now,128),
    {Rows,Next}=lists:foldl(fun(#{id:=Id}=Entry,{Acc,S}) ->
        case maps:find(Id,Players) of
            error -> {Acc,remove(S,Id)};
            {ok,Player} ->
                %% Never snapshot a revision whose mutation is still in flight.
                %% Handoff/logout first drain existing checkpoint reservations.
                case maps:get(leaving,Player,false) orelse maps:is_key(handoff,Player) orelse yonder_store_pg:pending_player(Id) of
                    true -> yonder_metrics:add(checkpoint_rows_deferred),
                        {Acc,S#{schedule=>yonder_checkpoints:complete(maps:get(schedule,S),Entry,{error,busy},Now)}};
                    false -> {[{Entry,yonder_store_pg:checkpoint_row(Player,Entry)}|Acc],S}
                end
        end
    end,{[],State#{schedule=>Schedule}},Due),
    submit_batches(lists:reverse(Rows),[],0,Next,Now).
submit_batches([{_,Row}=Pair|Rest],Batch,Bytes,State,Now) ->
    Cost=erlang:external_size(Row)+64,
    case Bytes+Cost>65536 andalso Batch=/=[] of
        true -> submit_batches([Pair|Rest],[],0,submit(lists:reverse(Batch),State,Now),Now);
        false -> submit_batches(Rest,[Pair|Batch],Bytes+Cost,State,Now)
    end;
submit_batches([],[],_,State,_) -> State;
submit_batches([],Batch,_,State,Now) -> submit(lists:reverse(Batch),State,Now).
submit(Pairs,State,Now) ->
    {World,Generation}=yonder_store_pg:world_identity(),
    Entries=[E || {E,_}<-Pairs],Rows=[R || {_,R}<-Pairs],
    case yonder_db_pool:submit(yonder_store_pg:fenced({checkpoint,World,Generation,Rows})) of
        {ok,Pool,Ref} ->
            yonder_store_pg:hold_checkpoints([maps:get(id,E) || E<-Entries]),
            Monitor=monitor(process,Pool),
            State#{pending=>(maps:get(pending,State))#{Ref=>{Entries,Monitor}},
                monitors=>(maps:get(monitors,State))#{Monitor=>Ref}};
        {error,Reason} -> complete(Entries,{error,Reason},State,Now)
    end.
handle({yonder_db,_,{error,stale_runtime}},_State,_Now) -> exit(storage_owner_replaced);
handle({yonder_db,Ref,Reply},State,Now) ->
    case maps:take(Ref,maps:get(pending,State)) of
        error -> State;
        {{Entries,Monitor},Pending} ->
            demonitor(Monitor,[flush]),
            complete(Entries,Reply,State#{pending=>Pending,
                monitors=>maps:remove(Monitor,maps:get(monitors,State))},Now)
    end;
handle({'DOWN',Monitor,process,_,_},State,Now) ->
    case maps:find(Monitor,maps:get(monitors,State)) of
        error -> State;
        {ok,Ref} -> handle({yonder_db,Ref,{error,outcome_unknown}},State,Now)
    end;
handle(_,State,_) -> State.
complete(Entries,Reply,State,Now) ->
    yonder_store_pg:release_checkpoints([maps:get(id,E) || E<-Entries]),
    case Reply of ok->yonder_metrics:add(checkpoint_rows_saved,length(Entries));
        _->yonder_metrics:add(checkpoint_rows_failed,length(Entries)),
           %% A refused admission retains the checkpoint for retry. Keep the
           %% historical aggregate, but distinguish it from a persistence error.
           case Reply of {error,busy}->ok;
               _->yonder_metrics:add(checkpoint_rows_persistence_failed,length(Entries)) end,
           yonder_metrics:add(failure_metric(Reply),length(Entries)) end,
    Schedule=lists:foldl(fun(E,S)->yonder_checkpoints:complete(S,E,Reply,Now) end,
        maps:get(schedule,State),Entries),
    State#{schedule=>Schedule}.
%% Fixed labels only: never turn arbitrary storage errors into metric atoms.
failure_metric({error,revision_conflict}) -> checkpoint_rows_revision_conflict;
failure_metric({error,stale_owner}) -> checkpoint_rows_stale_owner;
failure_metric({error,busy}) -> checkpoint_rows_busy;
failure_metric({error,unavailable}) -> checkpoint_rows_unavailable;
failure_metric({error,outcome_unknown}) -> checkpoint_rows_outcome_unknown;
failure_metric(_) -> checkpoint_rows_other_error.
status(State,Now) -> (yonder_checkpoints:status(maps:get(schedule,State),Now))#{
    batches=>map_size(maps:get(pending,State))}.

-module(yonder_commits).
-export([new/0, new/1, submit/4, handle/2, retry/2, refreshed/2, status/1, conflicts/2, holds/2,replica_pending/2]).

%% Owned by the simulation process, not a central server. No worker callbacks
%% or timers mutate gameplay state. The owner handles returned effects inline
%% before admitting another conflicting command.
new() -> new(#{}).
new(Options) ->
    Limit = maps:get(limit,Options,64), Budget = maps:get(bytes,Options,8388608),
    true = is_integer(Limit) andalso Limit > 0 andalso Limit =< 1024,
    true = is_integer(Budget) andalso Budget > 0,
    #{limit=>Limit,budget=>Budget,bytes=>0,entries=>#{},resources=>#{},refs=>#{},monitors=>#{}}.

submit(State,Request,Plan,Context) ->
    case yonder_pg:valid_request(Request) andalso erlang:external_size(Request) =< 131072
        andalso resources(Request) =/= invalid of
        false -> {error,invalid_request,State};
        true ->
            Resources = resources(Request),
            %% Conservative term-retention charge, including a maximum-sized
            %% saved receipt that a replay may return instead of our result.
            Cost = erlang:external_size({Request,Plan,Context})*8+65536+1024,
            case admissible(State,Resources,Cost) of
                ok ->
                    Token = make_ref(),
                    Entry = #{request=>Request,plan=>Plan,context=>Context,resources=>Resources,cost=>Cost,
                        admitted_ms=>erlang:monotonic_time(millisecond)},
                    Reserved = lists:foldl(fun(K,A) -> A#{K=>Token} end,maps:get(resources,State),Resources),
                    State1 = State#{resources=>Reserved,bytes=>maps:get(bytes,State)+Cost},
                    CanDefer=(is_map(Plan) andalso maps:is_key(command,Plan)) orelse
                        case Context of {_,#{command:=_}}->true;_->false end,
                    case yonder_db_pool:submit(Request) of
                        {ok,Pool,Ref} -> {ok,Token,bind(Token,Entry,Pool,Ref,State1)};
                        {error,busy} when CanDefer ->
                            Waiting=Entry#{phase=>retry,admission_deadline=>erlang:monotonic_time(millisecond)+3000},
                            {deferred,Token,put(Token,Waiting,State1)};
                        {error,Reason} -> {error,Reason,State}
                    end;
                {error,Reason} -> {error,Reason,State}
            end
    end.

%% Use the same footprint for asynchronous admission and transitional
%% synchronous writers. Runtime fencing wraps, but never changes, that footprint.
resources({runtime,_,Q}) -> resources(Q);
resources({region_owner,_,Q}) -> resources(Q);
resources({combat_owner,_,_,Q}) -> resources(Q);
resources({live_mutate,Q}) -> resources(Q);
resources({command_mutate,_,Q}) -> resources(Q);
resources({interrupt_mutate,Q}) -> resources(Q);
resources({mutate,W,Actor,_,_,_,Expected,Changes,_}) ->
    lists:usort([{entity,W,Actor}|[{entity,W,Id} || {Id,_,_} <- Expected]]++
        [{ecology,W,X,Y} || {ecology,X,Y,_,_,_,_} <- Changes]++
        [{chunk,W,X,Y} || {terrain,X,Y,_,_} <- Changes]++
        [{cooldown,W,K,X,Y} || {cooldown,K,X,Y,_,_} <- Changes]++
        [{spatial,W,Key} || {put,#{spatial_key:=Key}} <- Changes,Key =/= null]);
resources(_) -> invalid.
conflicts(State,Request) ->
    case resources(Request) of
        invalid -> false;
        Keys -> lists:any(fun(K)->holds(State,K) end,Keys)
    end.
holds(State,Key) -> maps:is_key(Key,maps:get(resources,State)).

%% The footprint is retained and charged with the existing bounded commit.
%% Unknown callers remain conservative; retries and uncertain outcomes keep
%% their footprint until the ordinary commit release path runs.
replica_pending(State,Key)->
    {Field,Chunk}=case Key of {terrain,X,Y}->{replica_terrain,{X,Y}};_->{replica_chunks,Key} end,
    maps:fold(fun
        (_,_,true)->true;
        (_,#{context:={_,Context}},false) when is_map(Context)->
            case maps:find(Field,Context) of {ok,Keys}->maps:is_key(Chunk,Keys);error->true end;
        (_,_,false)->true
    end,false,maps:get(entries,State)).

handle({commit_admission_expired,Token},State) ->
    case maps:find(Token,maps:get(entries,State)) of
        {ok,#{phase:=retry,admission_deadline:=Deadline}} ->
            case Deadline=<erlang:monotonic_time(millisecond) of
                true->finish(Token,{error,admission_timeout},State);
                false->{[],State}
            end;
        _->{[],State}
    end;
handle({yonder_db,Ref,Reply},State) ->
    case maps:find(Ref,maps:get(refs,State)) of
        error -> {[],State};
        {ok,Token} -> finish(Token,Reply,unbind(Token,State))
    end;
handle({'DOWN',Monitor,process,_,_},State) ->
    case maps:find(Monitor,maps:get(monitors,State)) of
        error -> {[],State};
        {ok,Token} -> finish(Token,{error,outcome_unknown},unbind(Token,State))
    end;
handle(_,State) -> {[],State}.

retry(Token,State) ->
    case maps:find(Token,maps:get(entries,State)) of
        {ok,#{phase:=retry,request:=Request}=Entry} ->
            case maps:get(admission_deadline,Entry,infinity)=<erlang:monotonic_time(millisecond) of
                true->{error,admission_timeout,State};
                false->
                    Submitted=case maps:find(admission_deadline,Entry) of
                        {ok,Deadline}->yonder_db_pool:submit(Request,Deadline);
                        error->yonder_db_pool:submit(Request)
                    end,
                    case Submitted of
                    {ok,Pool,Ref} -> {ok,bind(Token,Entry,Pool,Ref,State)};
                    {error,Reason} -> case maps:is_key(admission_deadline,Entry) of
                        true->{deferred,25,State};false->{error,Reason,State} end
                end
            end;
        _ -> {error,not_retryable,State}
    end.
refreshed(Token,State) ->
    case maps:find(Token,maps:get(entries,State)) of
        {ok,#{phase:=refresh,result:=Result,context:=Context}} ->
            {ok,Result,Context,release(Token,State)};
        _ -> {error,refresh_not_pending,State}
    end.
status(State) ->
    #{pending=>map_size(maps:get(entries,State)),bytes=>maps:get(bytes,State),
      resources=>map_size(maps:get(resources,State)),in_flight=>map_size(maps:get(refs,State))}.

admissible(#{entries:=Entries,limit:=Limit,bytes:=Bytes,budget:=Budget,resources:=Held},Resources,Cost) ->
    case map_size(Entries) < Limit andalso Bytes+Cost =< Budget of
        false -> {error,busy};
        true -> case lists:any(fun(K)->maps:is_key(K,Held) end,Resources) of
            true -> {error,conflict_in_flight}; false -> ok
        end
    end.
bind(Token,Entry,Pool,Ref,State) ->
    Monitor = monitor(process,Pool),
    State#{entries=>(maps:get(entries,State))#{Token=>(maps:remove(admission_deadline,Entry))#{pool=>Pool,ref=>Ref,monitor=>Monitor,phase=>pending}},
        refs=>(maps:get(refs,State))#{Ref=>Token},monitors=>(maps:get(monitors,State))#{Monitor=>Token}}.
unbind(Token,State) ->
    #{ref:=Ref,monitor:=Monitor}=Entry = maps:get(Token,maps:get(entries,State)),
    demonitor(Monitor,[flush]),
    State#{refs=>maps:remove(Ref,maps:get(refs,State)),monitors=>maps:remove(Monitor,maps:get(monitors,State)),
        entries=>(maps:get(entries,State))#{Token=>maps:without([pool,ref,monitor],Entry)}}.
finish(Token,{ok,Result,committed},State) ->
    #{plan:=Plan,context:=Context} = maps:get(Token,maps:get(entries,State)),
    {[{apply,Token,Plan,Result,Context}],release(Token,State)};
finish(Token,{ok,Result,replayed},State) ->
    Entry = maps:get(Token,maps:get(entries,State)),
    %% Throw away tentative state. A saved receipt describes the old operation,
    %% and may predate subsequent operations on these same entities.
    Next = (maps:remove(plan,Entry))#{phase=>refresh,result=>Result},
    {[{refresh,Token,maps:get(resources,Entry)}],put(Token,Next,State)};
finish(Token,{error,Reason},State) when Reason =:= outcome_unknown; Reason =:= database_error; Reason =:= busy; Reason =:= unavailable ->
    Entry = maps:get(Token,maps:get(entries,State)),
    {[{uncertain,Token,maps:get(context,Entry)}],put(Token,Entry#{phase=>retry},State)};
finish(Token,{error,Reason},State) ->
    Entry = maps:get(Token,maps:get(entries,State)),
    {[{failed,Token,Reason,maps:get(context,Entry)}],release(Token,State)};
finish(Token,_,State) -> finish(Token,{error,outcome_unknown},State).
put(Token,Entry,State) -> State#{entries=>(maps:get(entries,State))#{Token=>Entry}}.
release(Token,State) ->
    {#{resources:=Keys,cost:=Cost},Entries} = maps:take(Token,maps:get(entries,State)),
    State#{entries=>Entries,resources=>maps:without(Keys,maps:get(resources,State)),bytes=>maps:get(bytes,State)-Cost}.

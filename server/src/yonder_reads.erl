-module(yonder_reads).
-export([new/0,new/1,request/3,handle/2,invalidate/2,invalidate_resource/2,invalidate_committed/3,invalidate_mutation/3,status/1]).

%% Owner-local coordinator for asynchronous committed reads. Duplicate requests
%% share one database job. Contexts are bounded tokens, never whole player/world
%% records. The shared yonder_read_cache process also bounds its producer mailbox.
new() -> new(#{}).
new(Opts) ->
    Jobs = maps:get(jobs,Opts,64), Waiters = maps:get(waiters,Opts,512),
    ReplyBytes = maps:get(reply_bytes,Opts,131072),
    true = is_integer(ReplyBytes) andalso ReplyBytes>0 andalso ReplyBytes=<4194304,
    true = is_integer(Jobs) andalso Jobs>0 andalso Jobs=<256,
    true = is_integer(Waiters) andalso Waiters>0 andalso Waiters=<4096,
    #{cache=>yonder_cache:new(maps:get(bytes,Opts,67108864)),jobs=>Jobs,limit=>Waiters,reply_bytes=>ReplyBytes,
      pending=>#{},refs=>#{},monitors=>#{},waiters=>0}.
request(S,Query,Context) ->
    case readable(Query) andalso yonder_pg:valid_request(Query) andalso erlang:external_size(Context)=<2048 of
        false -> {error,invalid_request,S};
        true ->
            case yonder_cache:get(maps:get(cache,S),Query) of
                {hit,Value,Cache} -> {ready,Value,S#{cache=>Cache}};
                {miss,Cache} -> miss(S#{cache=>Cache},Query,Context)
            end
    end.
miss(#{waiters:=N,limit:=Limit}=S,_,_) when N>=Limit -> {error,busy,S};
miss(S,Q,Context) ->
    Pending = maps:get(pending,S),
    case maps:find(Q,Pending) of
        {ok,#{invalid:=true}} -> {error,busy,S};
        {ok,#{contexts:=Contexts}=E} ->
            {waiting,S#{pending=>Pending#{Q=>E#{contexts=>[Context|Contexts]}},waiters=>maps:get(waiters,S)+1}};
        error ->
            case map_size(Pending)<maps:get(jobs,S) of
                false -> {error,busy,S};
                true ->
                    case yonder_db_pool:submit(Q) of
                        {ok,Pool,Ref} ->
                            Monitor = monitor(process,Pool),
                            E = #{ref=>Ref,monitor=>Monitor,contexts=>[Context],invalid=>false},
                            {waiting,S#{pending=>Pending#{Q=>E},refs=>(maps:get(refs,S))#{Ref=>Q},
                                monitors=>(maps:get(monitors,S))#{Monitor=>Q},waiters=>maps:get(waiters,S)+1}};
                        {error,Reason} -> {error,Reason,S}
                    end
            end
    end.
handle({yonder_db,Ref,Reply},S) ->
    case maps:find(Ref,maps:get(refs,S)) of error->{[],S}; {ok,Q}->finish(S,Q,Reply) end;
handle({'DOWN',Monitor,process,_,_},S) ->
    case maps:find(Monitor,maps:get(monitors,S)) of error->{[],S}; {ok,Q}->finish(S,Q,{error,unavailable}) end;
handle(_,S) -> {[],S}.
finish(S,Q,Reply) ->
    #{ref:=Ref,monitor:=Monitor,contexts:=Contexts,invalid:=Invalid} = maps:get(Q,maps:get(pending,S)),
    demonitor(Monitor,[flush]),
    Value = case Invalid of
        true -> case yonder_cache:get(maps:get(cache,S),Q) of
            %% A committed publication may already have supplied a newer,
            %% validated page. Complete the existing waiter from that page.
            {hit,Current,_}->Current;
            {miss,_}->{error,invalidated}
        end;
        false -> case erlang:external_size(Reply)=<maps:get(reply_bytes,S) of
            true->Reply; false->{error,read_size_budget}
        end
    end,
    Cache = case Value of
        {ok,_} -> {_,C}=yonder_cache:put(maps:get(cache,S),Q,Value,resource(Q)),C;
        not_found -> {_,C}=yonder_cache:put(maps:get(cache,S),Q,Value,resource(Q)),C;
        _ -> maps:get(cache,S)
    end,
    Next = S#{cache=>Cache,pending=>maps:remove(Q,maps:get(pending,S)),refs=>maps:remove(Ref,maps:get(refs,S)),
        monitors=>maps:remove(Monitor,maps:get(monitors,S)),waiters=>maps:get(waiters,S)-length(Contexts)},
    {[{ready,Context,Value} || Context<-lists:reverse(Contexts)],Next}.
invalidate(S,Q) ->
    P = maps:get(pending,S),
    Pending = case maps:find(Q,P) of error->P; {ok,E}->P#{Q=>E#{invalid=>true}} end,
    S#{cache=>yonder_cache:invalidate(maps:get(cache,S),Q),pending=>Pending}.

invalidate_resource(S,Resource) -> invalidate_resources(S,[Resource]).
invalidate_resources(S,Resources) ->
    Keys = maps:from_list([{R,true} || R<-Resources]),
    %% Visit the bounded in-flight set once, irrespective of cache population.
    Pending = maps:map(fun(Q,E) -> case maps:is_key(resource(Q),Keys) of true->E#{invalid=>true}; false->E end end,maps:get(pending,S)),
    Cache = lists:foldl(fun(R,C)->yonder_cache:invalidate_tag(C,R) end,maps:get(cache,S),maps:keys(Keys)),
    S#{cache=>Cache,pending=>Pending}.
%% Only advance an existing, valid cache entry. A cold/missed entry provides
%% no revision floor, so a delayed publication must use normal database recovery.
invalidate_committed(S,Resources,Proposals)->
    {Keep,Cache}=lists:foldl(fun({Q,#{revision:=Incoming}=Value},{Acc,C0})->
        case yonder_cache:get(C0,Q) of
            {hit,{ok,#{revision:=Have}=Previous},C1}->
                Chosen=case Have>Incoming of true->Previous;false->Value end,
                {[{Q,Chosen}|Acc],C1};
            {hit,_,C1}->{Acc,C1};
            {miss,C1}->{Acc,C1}
        end
    end,{[],maps:get(cache,S)},Proposals),
    Invalidated=invalidate_resources(S#{cache=>Cache},Resources),
    lists:foldl(fun({Q,Value},Acc)->
        {_,Next}=yonder_cache:put(maps:get(cache,Acc),Q,{ok,Value},resource(Q)),Acc#{cache=>Next}
    end,Invalidated,Keep).

invalidate_mutation(S,{mutate,W,_,_,_,_,Expected,Changes,_},Rows) ->
    Missing = [Id || {Id,Rev,_}<-Expected,Rev>0,not is_map(maps:get(Id,Rows,absent))],
    case Missing of
        [_|_] ->
            %% An uncertain completion/replay may lack the former location.
            %% Discard the bounded cache instead of retaining possibly stale pages.
            #{budget:=Budget} = yonder_cache:status(maps:get(cache,S)),
            S#{cache=>yonder_cache:new(Budget),pending=>maps:map(fun(_,E)->E#{invalid=>true} end,maps:get(pending,S))};
        [] ->
            Old = [maps:get(Id,Rows) || {Id,Rev,_}<-Expected,Rev>0],
            New = [R || {put,R}<-Changes],
            ObjectChunks = lists:usort([{maps:get(chunk_x,R),maps:get(chunk_y,R)} || R<-Old++New,
                maps:get(kind,R)=/=player,maps:get(container_id,R,null)=:=null]),
            EntityKeys = lists:append([[{entity,W,Id},{container,W,Id}] || {Id,_,_}<-Expected]),
            ChunkKeys = lists:append([[{objects,W,X,Y},{buried,W,X,Y}] || {X,Y}<-ObjectChunks]),
            TerrainKeys = [{chunk,W,X,Y} || {terrain,X,Y,_,_}<-Changes],
            invalidate_resources(S,EntityKeys++ChunkKeys++TerrainKeys)
    end.

resource({object_bundle,W,_,X,Y})->{objects,W,X,Y};
resource({runtime,_,Q}) -> resource(Q);
resource({object_page,W,_,X,Y,_,_,_,_,_}) -> {objects,W,X,Y};
resource({container_slice,W,_,Id,_,_,_,_}) -> {container,W,Id};
resource({get_chunk,W,X,Y}) -> {chunk,W,X,Y};
resource({get_entity,W,Id}) -> {entity,W,Id};
resource({entity_page,W,X,Y,_,_}) -> {objects,W,X,Y};
resource({buried_page,W,X,Y,_,_}) -> {buried,W,X,Y};
resource({container_page,W,Id,_,_,_}) -> {container,W,Id}.

status(S) -> (yonder_cache:status(maps:get(cache,S)))#{pending=>map_size(maps:get(pending,S)),waiters=>maps:get(waiters,S)}.
readable({object_bundle,_,_,_,_})->true;
readable({runtime,_,Q}) -> readable(Q);
readable({object_page,_,_,_,_,_,_,_,_,_}) -> true;
readable({container_slice,_,_,_,_,_,_,_}) -> true;
readable({get_chunk,_,_,_}) -> true;
readable({get_entity,_,_}) -> true;
readable({entity_page,_,_,_,_,_}) -> true;
readable({buried_page,_,_,_,_,_}) -> true;
readable({container_page,_,_,_,_,_}) -> true;
readable(_) -> false.

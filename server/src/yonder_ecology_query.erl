-module(yonder_ecology_query).
-export([enable/0,charge/0,cached/4]).

%% Eight fixed descriptors, one connection per pool worker. This is a permanent
%% reservation in the ecology ledger, not an uncharged process-dictionary cache.
%% Foreground/CLI callers outside the pool retain no ecological descriptors.
-define(SLOTS,8).
-define(BYTES,8192).
enable()->put(?MODULE,true),ok.
charge()->
    try case ets:lookup(yonder_db_pool,capacity) of
        [{capacity,N}] when N>0,N=<32->512+N*?SLOTS*?BYTES;
        _->0
    end catch error:badarg->0 end.

cached(C,Key,Sql,Parameters) when Key=:=due_head;Key=:=due_fence;Key=:=page_locks;
    Key=:=due_update;Key=:=wake;Key=:=tree_notices;Key=:=surface_notices;Key=:=oldest_due ->
    case get(?MODULE)=:=true andalso whereis(yonder_ecology_cache)=/=undefined of
        false->epgsql:equery(C,Sql,Parameters);
        true->
            CacheKey={?MODULE,Key},
            Text=iolist_to_binary(Sql),
            case get(CacheKey) of
                {C,Text,Statement}->
                    yonder_metrics:add(ecology_sql_cache_hits),epgsql:prepared_query(C,Statement,Parameters);
                {C,disabled}->epgsql:equery(C,Sql,Parameters);
                Old->
                    Name="yonder_ecology_"++atom_to_list(Key),
                    case Old of {C,_,_}->ok=epgsql:close(C,statement,Name);_->ok end,
                    case epgsql:parse(C,Name,Text,[]) of
                        {ok,Raw}->
                            Statement=detach(Raw),Cost=512+retained(Text)+retained(Statement),
                            case Cost=< ?BYTES of
                                true->put(CacheKey,{C,Text,Statement}),
                                    yonder_metrics:add(ecology_sql_cache_prepares),
                                    yonder_metrics:maximum(ecology_sql_descriptor_bytes_max,Cost),
                                    epgsql:prepared_query(C,Statement,Parameters);
                                false->
                                    %% Unexpected driver/schema growth cannot
                                    %% silently consume the reserved cache budget.
                                    ok=epgsql:close(C,statement,Name),put(CacheKey,{C,disabled}),
                                    yonder_metrics:add(ecology_sql_cache_budget_rejections),
                                    epgsql:equery(C,Sql,Parameters)
                            end;
                        Error->erase(CacheKey),Error
                    end
            end
    end.

%% Public epgsql descriptors contain tuples, lists, atoms and scalar values.
%% Copy binary fields before retaining them: a small column name must not pin
%% a larger driver receive buffer. The charge deliberately counts sharing twice.
detach(B) when is_binary(B)->binary:copy(B);
detach(T) when is_tuple(T)->list_to_tuple([detach(V)||V<-tuple_to_list(T)]);
detach([H|T])->[detach(H)|detach(T)];
detach(T)->T.
retained(B) when is_binary(B)->48+binary:referenced_byte_size(B);
retained(T) when is_tuple(T)->8*(tuple_size(T)+1)+lists:sum([retained(V)||V<-tuple_to_list(T)]);
retained([H|T])->16+retained(H)+retained(T);
retained([])->0;
retained(N) when is_integer(N);is_float(N)->16;
retained(A) when is_atom(A)->8;
retained(_)->?BYTES+1. %% An unsupported nested type forces an uncached query.

-ifdef(TEST).
-include_lib("eunit/include/eunit.hrl").
descriptor_detaches_receive_buffers_test()->
    Parent=binary:copy(<<1>>,65536),Small=binary:part(Parent,0,100),
    ?assertEqual(65536,binary:referenced_byte_size(Small)),
    Raw={statement,"fixed",[{column,Small,int4,23}],[]},
    Copy={statement,_,[{column,Name,_,_}],[]}=detach(Raw),
    ?assertEqual(100,binary:referenced_byte_size(Name)),
    ?assert(retained(Copy)<1024),?assert(retained(#{unknown=>driver_type})>?BYTES).
configured_pool_charge_test()->
    ets:new(yonder_db_pool,[named_table,public,set]),
    try
        ?assertEqual(0,charge()),ets:insert(yonder_db_pool,{capacity,8}),
        ?assertEqual(524800,charge()),ets:insert(yonder_db_pool,{capacity,32}),
        ?assertEqual(2097664,charge())
    after ets:delete(yonder_db_pool) end.
-endif.

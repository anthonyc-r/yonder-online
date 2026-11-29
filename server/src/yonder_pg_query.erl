-module(yonder_pg_query).
-export([cached/4]).

%% Twenty-one fixed foreground statements per connection. Keep the driver's parsed
%% descriptor as well as its name: prepared_query(Name, ...) otherwise performs
%% another Describe round trip. No rows, parameters or world identities survive
%% a call. A replacement connection must prepare its own statements.
cached(C,Key,Sql,Parameters) when Key=:=checkpoint_owners;Key=:=checkpoint_upsert;
    Key=:=generation;Key=:=generation_snapshot;Key=:=region_dimensions;Key=:=region_guard;Key=:=entity_regions;
    Key=:=operation_insert;Key=:=operation_lock;Key=:=operation_finish;Key=:=entity_locks;Key=:=entity_delete;Key=:=entity_insert;Key=:=entity_upsert;Key=:=command_actor;Key=:=command_existing;Key=:=command_insert;Key=:=command_finish;Key=:=command_apply;Key=:=expansion_cleanup;Key=:=entity_projection_cleanup ->
    CacheKey={?MODULE,Key},Cached=case get(CacheKey) of undefined->#{};M->M end,
    case maps:get(C,Cached,none) of
        {Sql,Statement}->epgsql:prepared_query(C,Statement,Parameters);
        Old->
            %% Pool workers use one connection. Bound references even for CLI
            %% callers using several live connections in the same process.
            Live=maps:filter(fun(Pid,_)->is_process_alive(Pid) end,Cached),
            %% The fixed names belong to the connection's owning process.
            %% A serial CLI/test callback may borrow that connection without
            %% sharing its process dictionary; preparing those names again
            %% would fail with duplicate_prepared_statement. Pool cache hits
            %% never inspect links, and borrowed connections retain no cache.
            Owner=lists:member(C,element(2,process_info(self(),links))),
            case not Owner orelse (Old=:=none andalso map_size(Live)>=8) of
                true->epgsql:equery(C,Sql,Parameters);
                false->
                    Name="yonder_cached_"++atom_to_list(Key),
                    case Old of none->ok;_->ok=epgsql:close(C,statement,Name) end,
                    case epgsql:parse(C,Name,Sql,[]) of
                        {ok,Statement}->put(CacheKey,Live#{C=>{Sql,Statement}}),
                            epgsql:prepared_query(C,Statement,Parameters);
                        Error->put(CacheKey,maps:remove(C,Live)),Error
                    end
            end
    end.

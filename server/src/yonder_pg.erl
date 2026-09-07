-module(yonder_pg).
-include_lib("epgsql/include/epgsql.hrl").
-export([valid_request/1, execute/2, migrate/1, ready/1, schema_path/0]).

%% This module deliberately exposes named, bounded queries, not arbitrary SQL
%% callbacks. The asynchronous pool is the runtime entry point.
valid_request(health) -> true;
valid_request({probe,Ms}) -> is_integer(Ms) andalso Ms >= 0 andalso Ms =< 1000;
valid_request({allocate,Kind,Count}) -> lists:member(Kind,[player,item,wall,tree,animal])
    andalso is_integer(Count) andalso Count > 0 andalso Count =< 128;
valid_request({create_world,Name,W,H,Hash}) -> is_binary(Name) andalso byte_size(Name) =< 256
    andalso is_integer(W) andalso W > 0 andalso W =< 65535
    andalso is_integer(H) andalso H > 0 andalso H =< 65535
    andalso is_binary(Hash) andalso byte_size(Hash) =:= 32;
valid_request({get_cooldown,W,forage,X,Y}) -> is_binary(W) andalso is_integer(X) andalso X >= 0 andalso is_integer(Y) andalso Y >= 0;
valid_request({expire_cooldowns,W,G,Now,Limit}) -> is_binary(W) andalso is_integer(G) andalso G > 0
    andalso is_integer(Now) andalso Now >= 0 andalso is_integer(Limit) andalso Limit > 0 andalso Limit =< 128;
valid_request({get_entity_state,W,G,Id}) -> is_binary(W) andalso is_integer(G) andalso G>0 andalso is_integer(Id);
valid_request({get_entity,W,Id}) -> is_binary(W) andalso is_integer(Id);
valid_request({get_chunk,W,X,Y}) -> is_binary(W) andalso is_integer(X) andalso is_integer(Y);
valid_request({consolidate_chunk,W,G,X,Y,R}) -> is_binary(W) andalso is_integer(G)
    andalso is_integer(X) andalso is_integer(Y) andalso is_integer(R);
valid_request({buried_page,W,X,Y,After,Limit}) -> valid_request({entity_page,W,X,Y,After,Limit});
valid_request({entity_page,W,X,Y,After,Limit}) -> is_binary(W) andalso is_integer(X)
    andalso is_integer(Y) andalso is_integer(After) andalso page_limit(Limit);
valid_request({container_page,W,Id,Revision,After,Limit}) -> is_binary(W) andalso is_integer(Id)
    andalso is_integer(Revision) andalso is_integer(After) andalso page_limit(Limit);
valid_request({checkpoint,W,Generation,Rows}) -> is_binary(W) andalso is_integer(Generation)
    andalso is_list(Rows) andalso length(Rows) > 0 andalso length(Rows) =< 128;
valid_request({get_checkpoint,W,Id}) -> is_binary(W) andalso is_integer(Id);
valid_request({mutate,W,Actor,Operation,Generation,Hash,Expected,Changes,Result}) ->
    is_binary(W) andalso is_integer(Actor) andalso is_binary(Operation)
    andalso is_integer(Generation) andalso Generation > 0
    andalso is_binary(Hash) andalso byte_size(Hash) =:= 32
    andalso is_list(Expected) andalso length(Expected) =< 64
    andalso is_list(Changes) andalso length(Changes) =< 64
    andalso is_binary(Result) andalso byte_size(Result) =< 65536;
valid_request(_) -> false.
page_limit(N) -> is_integer(N) andalso N > 0 andalso N =< 256.

execute(C,Request) ->
    case valid_request(Request) andalso erlang:external_size(Request) =< 131072 of
        true -> execute_valid(C,Request);
        false -> {error,invalid_request}
    end.
execute_valid(C,Request) ->
    try run(C,Request) catch
        throw:Reason -> {error,Reason};
        error:{badmatch,{error,closed}} -> {error,outcome_unknown};
        error:{badmatch,{error,timeout}} -> {error,outcome_unknown};
        error:{badmatch,{error,#error{code= <<"23505">>,extra=Extra}}} ->
            case proplists:get_value(constraint_name,Extra) of
                <<"yonder_entity_spatial_key">> -> {error,edge_occupied};
                _ -> {error,database_error}
            end;
        error:{badmatch,{error,_}} -> {error,database_error};
        error:Reason -> {error,{invalid_operation,Reason}};
        exit:_ -> {error,outcome_unknown}
    end.
run(C,health) ->
    {ok,_,[{1}]} = epgsql:equery(C,"SELECT 1",[]), ok;
run(C,{probe,Ms}) ->
    {ok,_,_} = epgsql:equery(C,"SELECT pg_sleep($1::double precision / 1000)",[Ms]), ok;
run(C,{allocate,Kind,Count}) ->
    {ok,_,Rows} = epgsql:equery(C,"SELECT nextval('yonder_entity_sequence') FROM generate_series(1,$1::integer)",[Count]),
    {ok,[yonder_identity:entity(Kind,N) || {N} <- Rows]};
run(C,{create_world,Name,W,H,Hash}) ->
    {ok,1,_,[{Id}]} = epgsql:equery(C,
        "INSERT INTO yonder_worlds(name,width,height,map_sha256) VALUES($1,$2,$3,$4) RETURNING id::text",
        [Name,W,H,Hash]), {ok,Id};
run(C,{get_cooldown,W,K,X,Y}) -> yonder_pg_cooldown:get(C,W,K,X,Y);
run(C,{expire_cooldowns,W,G,Now,Limit}) ->
    transaction(C,fun() -> check_generation(C,W,G),yonder_pg_cooldown:expire(C,W,Now,Limit) end);
run(C,{get_entity_state,W,G,Id}) ->
    transaction(C,fun() ->
        check_generation(C,W,G),
        {ok,_,Rows} = epgsql:equery(C,entity_select()++" WHERE world_id=$1 AND id=$2 AND NOT deleted FOR SHARE",[W,Id]),
        case Rows of
            [] -> not_found;
            [Row] ->
                E = entity(Row), Epoch = maps:get(owner_epoch,E),
                CP = case run(C,{get_checkpoint,W,Id}) of
                    {ok,#{generation:=G,owner_epoch:=Epoch}=Current} -> Current;
                    _ -> none
                end,
                {ok,#{entity=>E,checkpoint=>CP}}
        end
    end);
run(C,{get_entity,W,Id}) ->
    {ok,_,Rows} = epgsql:equery(C,entity_select()++" WHERE world_id=$1 AND id=$2",[W,Id]),
    case Rows of [] -> not_found; [Row] -> {ok,entity(Row)} end;
run(C,{get_chunk,W,X,Y}) ->
    transaction(C,fun() -> yonder_pg_terrain:get(C,W,X,Y) end);
run(C,{consolidate_chunk,W,G,X,Y,R}) ->
    transaction(C,fun() ->
        check_generation(C,W,G), yonder_pg_terrain:consolidate(C,W,G,X,Y,R)
    end);
run(C,{buried_page,W,X,Y,After,Limit}) ->
    {ok,_,Rows} = epgsql:equery(C,entity_select()++
        " WHERE world_id=$1 AND chunk_x=$2 AND chunk_y=$3 AND id>$4"
        " AND buried AND NOT deleted ORDER BY id LIMIT $5",[W,X,Y,After,Limit]),
    {ok,[entity(Row) || Row <- Rows]};
run(C,{entity_page,W,X,Y,After,Limit}) ->
    {ok,_,Rows} = epgsql:equery(C,entity_select()++
        " WHERE world_id=$1 AND chunk_x=$2 AND chunk_y=$3 AND id>$4"
        " AND container_id IS NULL AND NOT deleted AND NOT buried ORDER BY id LIMIT $5",[W,X,Y,After,Limit]),
    {ok,[entity(Row) || Row <- Rows]};
run(C,{container_page,W,Id,Revision,After,Limit}) ->
    transaction(C,fun() ->
        {ok,_,Parents} = epgsql:equery(C,
            "SELECT revision FROM yonder_entities WHERE world_id=$1 AND id=$2 AND NOT deleted FOR SHARE",[W,Id]),
        case Parents of [{Revision}] -> ok; _ -> throw(revision_conflict) end,
        {ok,_,Rows} = epgsql:equery(C,entity_select()++
            " WHERE world_id=$1 AND container_id=$2 AND id>$3 AND NOT deleted ORDER BY id LIMIT $4",
            [W,Id,After,Limit]), {ok,[entity(Row) || Row <- Rows]}
    end);
run(C,{get_checkpoint,W,Id}) ->
    {ok,_,Rows} = epgsql:equery(C,
        "SELECT generation,owner_epoch,sequence,payload FROM yonder_checkpoints WHERE world_id=$1 AND entity_id=$2",[W,Id]),
    case Rows of [] -> not_found; [{G,E,S,P}] -> {ok,#{generation=>G,owner_epoch=>E,sequence=>S,payload=>P}} end;
run(C,{checkpoint,W,Generation,Rows}) ->
    transaction(C,fun() ->
        check_generation(C,W,Generation),
        Sorted = lists:sort(fun(A,B) -> maps:get(id,A) < maps:get(id,B) end,Rows),
        lists:foreach(fun(#{id:=Id,owner_epoch:=Epoch,sequence:=Sequence,payload:=Payload}) ->
            true = is_binary(Payload) andalso byte_size(Payload) =< 8192,
            {ok,_,Owners} = epgsql:equery(C,
                "SELECT owner_epoch FROM yonder_entities WHERE world_id=$1 AND id=$2 AND NOT deleted FOR SHARE",[W,Id]),
            case Owners of [{Epoch}] -> ok; _ -> throw(stale_owner) end,
            {ok,_} = epgsql:equery(C,
                "INSERT INTO yonder_checkpoints(world_id,entity_id,generation,owner_epoch,sequence,recorded_at,payload)"
                " VALUES($1,$2,$3,$4,$5,clock_timestamp(),$6) ON CONFLICT(world_id,entity_id) DO UPDATE SET"
                " generation=EXCLUDED.generation,owner_epoch=EXCLUDED.owner_epoch,sequence=EXCLUDED.sequence,"
                " recorded_at=EXCLUDED.recorded_at,payload=EXCLUDED.payload"
                " WHERE (yonder_checkpoints.generation,yonder_checkpoints.owner_epoch,yonder_checkpoints.sequence)"
                " < (EXCLUDED.generation,EXCLUDED.owner_epoch,EXCLUDED.sequence)",[W,Id,Generation,Epoch,Sequence,Payload])
        end,Sorted), ok
    end);
run(C,{mutate,W,Actor,Operation,Generation,Hash,Expected,Changes,Result}) ->
    transaction(C,fun() ->
        %% World generation is a fence, not the player's connection number.
        check_generation(C,W,Generation),
        {ok,_} = epgsql:equery(C,
            "INSERT INTO yonder_operations(world_id,actor_id,operation_id,request_hash)"
            " VALUES($1,$2,$3,$4) ON CONFLICT DO NOTHING",[W,Actor,Operation,Hash]),
        {ok,_,[{SavedHash,SavedResult}]} = epgsql:equery(C,
            "SELECT request_hash,result FROM yonder_operations"
            " WHERE world_id=$1 AND actor_id=$2 AND operation_id=$3 FOR UPDATE",[W,Actor,Operation]),
        case SavedHash =:= Hash of true -> ok; false -> throw(operation_id_reused) end,
        case SavedResult of
            null ->
                Locks = lock_entities(C,W,Expected),
                {Cooldowns,OtherChanges} = lists:partition(fun yonder_pg_cooldown:change/1,Changes),
                {Terrain,Entities} = lists:partition(fun yonder_pg_terrain:terrain_change/1,OtherChanges),
                _ = yonder_pg_terrain:lock(C,W,Terrain),
                ok = yonder_pg_cooldown:apply(C,W,Cooldowns),
                ChangedIds = [change_id(Change) || Change <- Entities],
                case length(ChangedIds) =:= length(lists:usort(ChangedIds)) of
                    true -> ok; false -> throw(duplicate_change)
                end,
                lists:foreach(fun(Change) -> apply_change(C,W,Change,Locks) end,Entities),
                bump_containers(C,W,Entities,Locks),
                lists:foreach(fun(Change) -> validate_containment(C,W,Change,Locks) end,Entities),
                yonder_pg_terrain:apply(C,W,Terrain),
                {ok,1} = epgsql:equery(C,
                    "UPDATE yonder_operations SET result=$4,committed_at=clock_timestamp()"
                    " WHERE world_id=$1 AND actor_id=$2 AND operation_id=$3",[W,Actor,Operation,Result]),
                {ok,Result,committed};
            _ -> {ok,SavedResult,replayed}
        end
    end).

transaction(C,Fun) ->
    epgsql:with_transaction(C,fun(_C) -> Fun() end,#{ensure_committed=>true,reraise=>true}).

check_generation(C,W,Generation) ->
    {ok,_,Worlds} = epgsql:equery(C,
        "SELECT generation FROM yonder_worlds WHERE id=$1 AND active FOR SHARE",[W]),
    case Worlds of [{Generation}] -> ok; _ -> throw(stale_generation) end.

bump_containers(C,W,Changes,Locks) ->
    ChangedIds = [change_id(Change) || Change <- Changes],
    Parents = lists:usort(lists:append([begin
        {_,_,Old} = require_lock(change_id(Change),Locks),
        New = case Change of {put,V} -> maps:get(container_id,V,null); _ -> null end,
        [Id || Id <- [Old,New], Id =/= null]
    end || Change <- Changes])),
    lists:foreach(fun(Id) ->
        {ok,1} = epgsql:equery(C,"UPDATE yonder_entities SET revision=revision+1 WHERE world_id=$1 AND id=$2",[W,Id])
    end,Parents--ChangedIds).
change_id({put,#{id:=Id}}) -> Id;
change_id({delete,Id}) -> Id.

lock_entities(C,W,Expected) ->
    Sorted = lists:sort(Expected),
    Ids = [Id || {Id,_,_} <- Sorted],
    case length(Ids) =:= length(Expected) andalso length(lists:usort(Ids)) =:= length(Ids) of
        true -> ok;
        false -> throw(invalid_lock_set)
    end,
    maps:from_list([begin
        {ok,_,Rows} = epgsql:equery(C,
            "SELECT revision,owner_epoch,container_id,deleted FROM yonder_entities WHERE world_id=$1 AND id=$2 FOR UPDATE",[W,Id]),
        case Rows of
            [] when Revision =:= 0, Epoch =:= 0 -> {Id,{0,0,null}};
            [{_,_,_,true}] -> throw(entity_deleted);
            [{Revision,Epoch,Parent,false}] -> {Id,{Revision,Epoch,Parent}};
            [{Revision,_,_,false}] -> throw(stale_owner);
            _ -> throw(revision_conflict)
        end
    end || {Id,Revision,Epoch} <- Sorted]).

apply_change(C,W,{put,#{id:=Id,kind:=Kind,owner_epoch:=Epoch,region_x:=Rx,region_y:=Ry,
                      chunk_x:=Cx,chunk_y:=Cy,payload:=Payload}=Value},Locks) ->
    {Revision,OldEpoch,OldParent} = require_lock(Id,Locks),
    Parent = maps:get(container_id,Value,null),
    require_parent_lock(OldParent,Locks), require_parent_lock(Parent,Locks),
    true = is_binary(Payload) andalso byte_size(Payload) =< 65536,
    true = yonder_identity:kind(Id) =:= Kind,
    %% Handoff increments the fence exactly once; ordinary mutation retains it.
    case (Revision =:= 0 andalso Epoch =:= 1) orelse Epoch =:= OldEpoch orelse Epoch =:= OldEpoch+1 of
        true -> ok; false -> throw(stale_owner)
    end,
    KindTag = Id bsr 56,
    %% Missing rows cannot be FOR UPDATE locked. A competing creation must hit
    %% the unique constraint, never overwrite the winner via an upsert.
    Conflict = case Revision of
        0 -> "";
        _ -> " ON CONFLICT(world_id,id) DO UPDATE SET revision=EXCLUDED.revision,owner_epoch=EXCLUDED.owner_epoch,"
        " region_x=EXCLUDED.region_x,region_y=EXCLUDED.region_y,chunk_x=EXCLUDED.chunk_x,chunk_y=EXCLUDED.chunk_y,"
        " container_id=EXCLUDED.container_id,payload_version=EXCLUDED.payload_version,payload=EXCLUDED.payload,spatial_key=EXCLUDED.spatial_key,buried=EXCLUDED.buried"
    end,
    {ok,1} = epgsql:equery(C,
        "INSERT INTO yonder_entities(world_id,id,kind,revision,owner_epoch,region_x,region_y,chunk_x,chunk_y,container_id,payload_version,payload,spatial_key,buried)"
        " VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14)"++Conflict,
        [W,Id,KindTag,Revision+1,Epoch,Rx,Ry,Cx,Cy,Parent,maps:get(payload_version,Value,1),Payload,
         maps:get(spatial_key,Value,null),maps:get(buried,Value,false)]);
apply_change(C,W,{delete,Id},Locks) ->
    {Revision,_,Parent} = require_lock(Id,Locks),
    require_parent_lock(Parent,Locks),
    case Revision > 0 of true -> ok; false -> throw(not_found) end,
    {ok,1} = epgsql:equery(C,
        "UPDATE yonder_entities SET revision=revision+1,deleted=true,container_id=NULL WHERE world_id=$1 AND id=$2",[W,Id]);
apply_change(_,_,_,_) -> throw(invalid_change).
require_lock(Id,Locks) ->
    case maps:find(Id,Locks) of {ok,Value} -> Value; error -> throw(incomplete_lock_set) end.
require_parent_lock(null,_) -> ok;
require_parent_lock(Id,Locks) -> require_lock(Id,Locks), ok.

validate_containment(C,W,{put,#{id:=Id}=Value},Locks) ->
    ancestors(C,W,maps:get(container_id,Value,null),#{Id=>true},Locks,64);
validate_containment(C,W,{delete,Id},_) ->
    {ok,_,Children} = epgsql:equery(C,
        "SELECT id FROM yonder_entities WHERE world_id=$1 AND container_id=$2 AND NOT deleted LIMIT 1",[W,Id]),
    case Children of [] -> ok; _ -> throw(container_not_empty) end.
ancestors(_,_,null,_,_,_) -> ok;
ancestors(_,_,_,_,_,0) -> throw(container_depth_budget);
ancestors(C,W,Id,Seen,Locks,Budget) ->
    case maps:is_key(Id,Seen) of true -> throw(container_cycle); false -> ok end,
    require_lock(Id,Locks),
    {ok,_,Rows} = epgsql:equery(C,"SELECT container_id FROM yonder_entities WHERE world_id=$1 AND id=$2 AND NOT deleted",[W,Id]),
    case Rows of
        [{Parent}] -> ancestors(C,W,Parent,Seen#{Id=>true},Locks,Budget-1);
        [] -> throw(container_not_found)
    end.

entity_select() -> "SELECT id,kind,revision,owner_epoch,region_x,region_y,chunk_x,chunk_y,container_id,payload_version,payload,deleted,spatial_key,buried FROM yonder_entities".
entity({Id,_Kind,Revision,Epoch,Rx,Ry,Cx,Cy,Parent,Version,Payload,Deleted,SpatialKey,Buried}) ->
    #{id=>Id,kind=>yonder_identity:kind(Id),revision=>Revision,owner_epoch=>Epoch,
      region_x=>Rx,region_y=>Ry,chunk_x=>Cx,chunk_y=>Cy,container_id=>Parent,
      payload_version=>Version,payload=>Payload,deleted=>Deleted,spatial_key=>SpatialKey,buried=>Buried}.

schema_path() -> filename:join([code:priv_dir(yonder),"sql","001_world_storage.sql"]).
ready(C) ->
    Expected = [{V,Hash} || {V,Hash,_} <- migrations()],
    {ok,_,[{Existing}]} = epgsql:equery(C,"SELECT to_regclass('public.yonder_schema')::text",[]),
    case Existing of
        null -> {error,schema_missing};
        _ ->
            {ok,_,Versions} = epgsql:equery(C,"SELECT version,checksum FROM yonder_schema ORDER BY version",[]),
            {ok,_,Settings} = epgsql:equery(C,
                "SELECT current_setting('fsync'),current_setting('full_page_writes'),current_setting('transaction_read_only')",[]),
            case {Versions,Settings} of
                {Expected,[{<<"on">>,<<"on">>,<<"off">>}]} -> ok;
                {Expected,_} -> {error,durability_settings};
                _ -> {error,schema_incompatible}
            end
    end.
migrate(C) ->
    Migrations = migrations(),
    transaction(C,fun() ->
        {ok,_,_} = epgsql:equery(C,"SELECT pg_advisory_xact_lock(894032718)",[]),
        {ok,_,[{Existing}]} = epgsql:equery(C,"SELECT to_regclass('public.yonder_schema')::text",[]),
        Versions = case Existing of
            null -> [];
            _ -> {ok,_,Rows} = epgsql:equery(C,"SELECT version,checksum FROM yonder_schema ORDER BY version",[]), Rows
        end,
        Expected = [{V,Hash} || {V,Hash,_} <- Migrations],
        case lists:prefix(Versions,Expected) of true -> ok; false -> throw(schema_incompatible) end,
        lists:foreach(fun({V,Hash,Sql}) ->
            Results = epgsql:squery(C,Sql),
            ResultList = case is_list(Results) of true -> Results; false -> [Results] end,
            case lists:any(fun({error,_}) -> true; (_) -> false end,ResultList) of
                true -> throw(schema_migration_failed); false -> ok
            end,
            {ok,1} = epgsql:equery(C,"INSERT INTO yonder_schema(version,checksum) VALUES($1,$2)",[V,Hash])
        end,lists:nthtail(length(Versions),Migrations)), ok
    end).

migrations() ->
    [begin
        {ok,Sql} = file:read_file(filename:join([code:priv_dir(yonder),"sql",Name])),
        {Version,crypto:hash(sha256,Sql),Sql}
    end || {Version,Name} <- [{1,"001_world_storage.sql"},{2,"002_world_preparation.sql"},
        {3,"003_spatial_identity.sql"},{4,"004_tile_cooldowns.sql"},{5,"005_buried_objects.sql"}]].

-module(yonder_world_admin).
-export([prepare/3, publish/2, list/2, begin_reset/4, commit_reset/4, abort_reset/1]).

%% This API is administrative, synchronous, and deliberately absent from the
%% runtime pool's named requests. It never deletes world records.
prepare(C,Name,Path) when is_binary(Name), byte_size(Name) > 0, byte_size(Name) =< 256 ->
    try
        %% PostgreSQL, not the importer heap, checks duplicates across batches.
        {ok,_,_} = epgsql:squery(C,"CREATE TEMP TABLE yonder_import_tree_seen"
            " (source_id bigint PRIMARY KEY, tile_x integer, tile_y integer, UNIQUE(tile_x,tile_y))"),
        try
            case yonder_ymap_stream:fold(Path,fun(Event,Acc) -> ingest(C,Name,Event,Acc) end,#{}) of
                {ok,_,Acc} ->
                    #{world:=World,chunks:=Chunks,trees:=Trees} = flush(C,Acc),
                    ok=yonder_animal_pg:prepare_habitat(C,World),
                    ok=case maps:get(has_habitat,Acc,false) of true->yonder_fishing_habitat:import(C,World,Path);false->yonder_fishing_habitat:backfill(C,World) end,
                    {ok,1} = epgsql:equery(C,"UPDATE yonder_world_imports SET complete=true,"
                        "chunks=$2,trees=$3,finished_at=clock_timestamp() WHERE world_id=$1",
                        [World,Chunks,Trees]),
                    {ok,World,#{chunks=>Chunks,trees=>Trees}};
                Error -> Error
            end
        after epgsql:squery(C,"DROP TABLE yonder_import_tree_seen") end
    catch
        throw:Reason -> {error,Reason};
        error:{badmatch,{error,_}} -> {error,import_database_error}
    end.

ingest(C,Name,{manifest,#{width:=W,height:=H,checksum:=Hash,spawn:={X,Y,Yaw}}},_) ->
    World = transaction(C,fun() ->
        {ok,1,_,[{Id}]} = epgsql:equery(C,"INSERT INTO yonder_worlds(name,width,height,map_sha256,active)"
            " VALUES($1,$2,$3,$4,false) RETURNING id::text",[Name,W,H,Hash]),
        {ok,1} = epgsql:equery(C,"INSERT INTO yonder_world_imports(world_id,spawn_x,spawn_y,spawn_yaw)"
            " VALUES($1,$2,$3,$4)",[Id,X,Y,Yaw]), Id
    end),
    #{world=>World,chunks=>0,trees=>0,pending=>[],pending_count=>0};
ingest(C,_,{chunk,X,Y,Bin},#{pending:=Pending,pending_count:=N}=Acc) ->
    New = Acc#{pending=>[{X,Y,Bin}|Pending],pending_count=>N+1},
    case N+1 of 32 -> flush(C,New); _ -> New end;
ingest(_C,_,{habitat_rows,_,_},Acc)->Acc#{has_habitat=>true};
ingest(C,_,{trees,Records},Acc0) ->
    #{world:=W,trees:=Count}=Acc = flush(C,Acc0),
    transaction(C,fun() ->
        {ok,Ids} = yonder_pg:execute(C,{allocate,tree,length(Records)}),
        lists:foreach(fun({Id,#{source_id:=Source,tile_x:=X,tile_y:=Y}=Tree}) ->
            {ok,1} = epgsql:equery(C,"INSERT INTO yonder_import_tree_seen VALUES($1,$2,$3)",[Source,X,Y]),
            Payload = term_to_binary((yonder_wood:ensure_stats(Tree#{id=>Source}))#{id=>Id},[deterministic]),
            {ok,1} = epgsql:equery(C,"INSERT INTO yonder_entities(world_id,id,kind,region_x,region_y,chunk_x,chunk_y,payload)"
                " VALUES($1,$2,4,$3,$4,$5,$6,$7)",[W,Id,X div 256,Y div 256,X div 32,Y div 32,Payload])
        end,lists:zip(Ids,Records))
    end), Acc#{trees=>Count+length(Records)}.
flush(_,#{pending:=[]}=Acc) -> Acc;
flush(C,#{world:=W,pending:=Pending,chunks:=Count,pending_count:=N}=Acc) ->
    transaction(C,fun() ->
        lists:foreach(fun({X,Y,Bin}) ->
            {ok,1} = epgsql:equery(C,"INSERT INTO yonder_chunks(world_id,x,y,snapshot) VALUES($1,$2,$3,$4)",[W,X,Y,Bin])
        end,Pending)
    end), Acc#{pending=>[],pending_count=>0,chunks=>Count+N}.

publish(C,W) -> safe(fun() -> transaction(C,fun() ->
    lock_replacement(C,W),
    {ok,1} = epgsql:equery(C,"UPDATE yonder_worlds SET active=true WHERE id=$1",[W]), ok
end) end).

list(C,After) ->
    {ok,_,Rows} = epgsql:equery(C,"SELECT w.id::text,w.name,w.generation,w.active,w.width,w.height,"
        "COALESCE(i.complete,false),COALESCE(i.chunks,0),COALESCE(i.trees,0)"
        " FROM yonder_worlds w LEFT JOIN yonder_world_imports i ON i.world_id=w.id"
        " WHERE w.id::text>$1 ORDER BY w.id::text LIMIT 64",[After]),
    [#{id=>Id,name=>Name,generation=>G,active=>Active,width=>Width,height=>Height,
       imported=>Complete,chunks=>Chunks,trees=>Trees}
     || {Id,Name,G,Active,Width,Height,Complete,Chunks,Trees} <- Rows].

%% Holds the world fence until the caller has fsynced its pg_dump archive.
%% pg_dump imports the exported MVCC snapshot on a separate connection.
begin_reset(C,Old,Generation,Replacement) -> safe(fun() ->
    {ok,_,_} = epgsql:squery(C,"BEGIN ISOLATION LEVEL REPEATABLE READ"),
    try
        {ok,_,Rows} = epgsql:equery(C,"SELECT name,generation,active FROM yonder_worlds WHERE id=$1 FOR UPDATE",[Old]),
        Name = case Rows of [{N,Generation,true}] -> N; _ -> throw(stale_world) end,
        ReplacementName = lock_replacement(C,Replacement),
        case Name =:= ReplacementName of true -> ok; false -> throw(world_name_mismatch) end,
        {ok,_,[{Snapshot}]} = epgsql:equery(C,"SELECT pg_export_snapshot()",[]),
        {ok,Snapshot}
    catch Class:Reason:Stack -> abort_reset(C),erlang:raise(Class,Reason,Stack) end
end).
commit_reset(C,Old,Generation,Replacement) -> safe(fun() ->
    {ok,1} = epgsql:equery(C,"UPDATE yonder_worlds SET active=false,generation=generation+1"
        " WHERE id=$1 AND active AND generation=$2",[Old,Generation]),
    {ok,1} = epgsql:equery(C,"UPDATE yonder_worlds SET active=true WHERE id=$1 AND NOT active",[Replacement]),
    %% A COMMIT returning ROLLBACK is not success.
    {ok,[],[]} = epgsql:squery(C,"COMMIT"),
    {ok,commit} = epgsql:get_cmd_status(C), ok
end).
abort_reset(C) -> epgsql:squery(C,"ROLLBACK"), ok.
lock_replacement(C,W) ->
    {ok,_,Rows} = epgsql:equery(C,"SELECT w.name,w.active,i.complete FROM yonder_worlds w"
        " JOIN yonder_world_imports i ON i.world_id=w.id WHERE w.id=$1 FOR UPDATE OF w,i",[W]),
    case Rows of [{Name,false,true}] -> Name; _ -> throw(replacement_not_ready) end.
transaction(C,Fun) -> epgsql:with_transaction(C,fun(_) -> Fun() end,#{ensure_committed=>true,reraise=>true}).
safe(Fun) ->
    try Fun() catch
        throw:Reason -> {error,Reason};
        error:{badmatch,{error,_}} -> {error,database_error}
    end.

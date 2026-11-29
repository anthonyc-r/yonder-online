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
                    %% Large worlds prepare nearby animal habitat in the bounded
                    %% maintenance worker; import need not scan every tile.
                    case not maps:get(compact,Acc,false) andalso maps:get(width,Acc)*maps:get(height,Acc)=<1048576 of
                        true->ok=yonder_animal_pg:prepare_habitat(C,World);false->ok end,
                    ok=case maps:get(has_habitat,Acc,false) of true->ok;false->yonder_fishing_habitat:backfill(C,World) end,
                    {ok,1} = epgsql:equery(C,"UPDATE yonder_world_imports SET complete=true,"
                        "chunks=$2,trees=$3,finished_at=clock_timestamp() WHERE world_id=$1",
                        [World,Chunks,Trees]),
                    {ok,World,#{chunks=>Chunks,trees=>Trees,history=>maps:get(history,Acc,none)}};
                Error -> Error
            end
        after epgsql:squery(C,"DROP TABLE yonder_import_tree_seen") end
    catch
        throw:Reason -> {error,Reason};
        error:{badmatch,{error,Why}} -> logger:error("Map import database error: ~p",[Why]),{error,import_database_error}
    end.

ingest(C,Name,{manifest,#{width:=W,height:=H,checksum:=Hash,spawn:={X,Y,Yaw}}=Meta},_) ->
    Compact=maps:get(version,Meta)=:=6,
    HasHabitat=Compact orelse lists:keymember(3,1,maps:get(sections,Meta)),
    case W*H>16777216 andalso not HasHabitat of
        true->throw(large_map_requires_fishing_habitat);false->ok end,
    World = transaction(C,fun() ->
        {ok,1,_,[{Id}]} = epgsql:equery(C,"INSERT INTO yonder_worlds(name,width,height,map_sha256,active)"
            " VALUES($1,$2,$3,$4,false) RETURNING id::text",[Name,W,H,Hash]),
        {ok,1} = epgsql:equery(C,"INSERT INTO yonder_world_imports(world_id,spawn_x,spawn_y,spawn_yaw)"
            " VALUES($1,$2,$3,$4)",[Id,X,Y,Yaw]),
        case maps:get(ecology,Meta,none) of
            none->ok;
            #{generation_seed:=Seed,generation_version:=Generator}->
                {ok,1}=epgsql:equery(C,"INSERT INTO yonder_ecology_worlds(world_id,format_version,generation_seed,generation_version)"
                    " VALUES($1,1,$2,$3)",[Id,Seed,Generator])
        end,Id
    end),
    #{world=>World,width=>W,height=>H,has_habitat=>HasHabitat,compact=>Compact,
      pending_compact=>[],pending_compact_count=>0,
      chunks=>0,trees=>0,pending=>[],pending_count=>0,pending_ecology=>[],
      ecology=>maps:get(ecology,Meta,none)=/=none,established=>erlang:system_time(second) div 60};
ingest(C,_,{compact_baseline,Overview},#{world:=World}=Acc) ->
    {ok,1}=epgsql:equery(C,"INSERT INTO yonder_world_baselines(world_id,overview) VALUES($1,$2)",[World,Overview]),Acc;
ingest(C,_,{compact_chunk,X,Y,Raw,Bin,TreeCount},#{pending_compact:=Rows,pending_compact_count:=N,trees:=Trees}=Acc) ->
    Next=Acc#{pending_compact=>[{X,Y,Raw,Bin}|Rows],pending_compact_count=>N+1,trees=>Trees+TreeCount},
    case N+1>=1024 of true->flush_compact(C,Next);false->Next end;
ingest(C,_,{chunk,X,Y,Bin},#{pending:=Pending,pending_count:=N}=Acc) ->
    New = Acc#{pending=>[{X,Y,Bin}|Pending],pending_count=>N+1},
    case N+1 of 32 -> flush(C,New); _ -> New end;
ingest(C,_,{habitat_rows,Y,B},#{width:=W,height:=H}=Acc0)->
    Acc=flush(C,Acc0),
    Band=case maps:get(habitat_pending,Acc,none) of none->B;Previous-> <<Previous/binary,B/binary>> end,
    case Y rem 32=:=16 orelse Y+byte_size(B) div W=:=H of
        false->Acc#{habitat_pending=>Band};
        true->
            ChunkY=Y div 32,
            transaction(C,fun()->batch(C,"UPDATE yonder_chunks SET fishing_habitat=$4 WHERE world_id=$1 AND x=$2 AND y=$3",
                [[maps:get(world,Acc),X,ChunkY,yonder_fishing_habitat:pack(Band,W,{X,0})]
                    ||X<-lists:seq(0,(W-1) div 32)]) end),
            maps:remove(habitat_pending,Acc)
    end;
ingest(C,_,{ecology_page,X,Y,#{baseline:=Baseline,surface:=Surface,borders:=Borders,
    tree_capacity:=Capacity,tiles_w:=Tw,tiles_h:=Th}},Acc0)->
    %% Keep a bounded batch of independent initial pages. No live writes or
    %% cache notices exist until the prepared world is published.
    #{established:=Now}=Acc=flush_chunks(C,Acc0),
    State= << <<(S band 31),(S bsr 5),0:16,Now:32/little,0:32,Now:32/little,0:64>> || <<S>> <= Surface >>,
    {Protected,Candidates}=case {Tw,Th} of
        {32,32}->{<<0:1024>>,binary:copy(<<255>>,128)};
        _->{yonder_ecology:candidates([I||I<-lists:seq(0,1023),I rem 32>=Tw orelse I div 32>=Th]),
            yonder_ecology:candidates([J*32+I||J<-lists:seq(0,Th-1),I<-lists:seq(0,Tw-1)])}
    end,
    Page={X,Y,Baseline,State,Surface,Protected,Borders,Capacity,Candidates},
    Pending=[Page|maps:get(pending_ecology,Acc)],Next=Acc#{pending_ecology=>Pending},
    case length(Pending)>=32 of true->flush(C,Next);false->Next end;
ingest(C,_,{history,Bin,History},Acc0)->
    Acc=flush(C,Acc0),
    Stats=yonder_history_pg:install(C,maps:get(world,Acc),Bin,History,maps:get(width,Acc),maps:get(height,Acc)),
    Acc#{history=>Stats};
ingest(C,_,{trees,Records},Acc0) ->
    #{world:=W,trees:=Count}=Acc = flush(C,Acc0),
    transaction(C,fun() ->
        {ok,_,Numbers}=epgsql:equery(C,"SELECT nextval('yonder_entity_sequence') FROM generate_series(1,$1::integer)",[length(Records)]),
        Ids=[yonder_identity:entity(tree,N)||{N}<-Numbers],
        Rows=lists:map(fun({Id,#{source_id:=Source,tile_x:=X,tile_y:=Y}=Tree}) ->
            Initial=case maps:get(ecology,Acc,false) of
                false->Tree;
                true->Tree#{natural=>true,planted_ms=>case maps:get(stage,Tree,3)<3 of
                    true->maps:get(established,Acc)*60000;false->0 end}
            end,
            Payload=term_to_binary((yonder_wood:ensure_stats(Initial#{id=>Source}))#{id=>Id},[deterministic]),
            #{id=>Id,source=>Source,x=>X,y=>Y,payload=>Payload}
        end,lists:zip(Ids,Records)),
        batch(C,"INSERT INTO yonder_import_tree_seen VALUES($1,$2,$3)",
            [[Source,X,Y]||#{source:=Source,x:=X,y:=Y}<-Rows]),
        batch(C,"INSERT INTO yonder_entities(world_id,id,kind,region_x,region_y,chunk_x,chunk_y,payload)"
            " VALUES($1,$2,4,$3,$4,$5,$6,$7)",
            [[W,Id,X div 256,Y div 256,X div 32,Y div 32,Payload]||#{id:=Id,x:=X,y:=Y,payload:=Payload}<-Rows]),
        case maps:get(ecology,Acc,false) of
            true->ok=yonder_ecology_pg:import_trees(C,W,Rows,maps:get(established,Acc));false->ok end
    end), Acc#{trees=>Count+length(Records)}.
flush(C,Acc)->flush_ecology(C,flush_chunks(C,flush_compact(C,Acc))).
flush_compact(_,#{pending_compact:=[]}=Acc)->Acc;
flush_compact(C,#{world:=World,pending_compact:=Rows,pending_compact_count:=N,chunks:=Count}=Acc)->
    %% PostgreSQL stores the validated compressed baseline directly. Activating
    %% a visited chunk creates its mutable terrain, ecology and natural trees.
    transaction(C,fun()->
        {ok,_}=epgsql:copy_from_stdin(C,
            "COPY yonder_baseline_chunks(world_id,x,y,raw_size,payload) FROM STDIN WITH (FORMAT binary)",
            {binary,[uuid,int4,int4,int4,bytea]}),
        ok=epgsql:copy_send_rows(C,[[World,X,Y,Raw,Bin]||{X,Y,Raw,Bin}<-lists:reverse(Rows)],60000),
        %% epgsql reports server-side COPY rejection asynchronously after the
        %% connection has returned to normal query mode. Do not issue CopyDone
        %% in that state; the surrounding transaction will roll back this batch.
        receive
            {epgsql,C,{error,Why}}->error({badmatch,{error,Why}})
        after 0->{ok,N}=epgsql:copy_done(C)
        end
    end),
    Acc#{pending_compact=>[],pending_compact_count=>0,chunks=>Count+N}.
flush_chunks(_,#{pending:=[]}=Acc) -> Acc;
flush_chunks(C,#{world:=W,pending:=Pending,chunks:=Count,pending_count:=N}=Acc) ->
    transaction(C,fun() ->
        batch(C,"INSERT INTO yonder_chunks(world_id,x,y,snapshot) VALUES($1,$2,$3,$4)",
            [[W,X,Y,Bin]||{X,Y,Bin}<-Pending])
    end), Acc#{pending=>[],pending_count=>0,chunks=>Count+N}.
flush_ecology(_,#{pending_ecology:=[]}=Acc)->Acc;
flush_ecology(C,#{world:=W,pending_ecology:=Pending,established:=Now}=Acc)->
    transaction(C,fun()->
        batch(C,"INSERT INTO yonder_ecology_pages(world_id,x,y,baseline,state,surface,protected,borders,tree_capacity)"
            " VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9)",
            [[W,X,Y,Baseline,State,Surface,Protected,Borders,Capacity]
                ||{X,Y,Baseline,State,Surface,Protected,Borders,Capacity,_}<-Pending]),
        batch(C,"INSERT INTO yonder_ecology_due(world_id,x,y,due_minute,oldest_minute,candidates)"
            " VALUES($1,$2,$3,$4,$4,$5)",[[W,X,Y,Now,Candidates]||{X,Y,_,_,_,_,_,_,Candidates}<-Pending])
    end),Acc#{pending_ecology=>[]}.
batch(C,Sql,Rows)->
    {_,Results}=epgsql:execute_batch(C,Sql,Rows),
    lists:foreach(fun({ok,1})->ok;(Error)->logger:error("Map import batch error: ~p",[Error]),throw(import_database_error) end,Results),ok.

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

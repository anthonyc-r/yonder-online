-module(yonder_pg_terrain).
-export([get/4, lock/3, apply/3, consolidate/6, terrain_change/1,overview/4,maintain/2]).

terrain_change({terrain,_,_,_,_}) -> true;
terrain_change(_) -> false.

get(C,W,X,Y) ->
    %% Caller holds a transaction: share lock prevents mixing snapshot and overlay
    %% from different revisions. One chunk is at most 1089 unique corners.
    Row = chunk(C,W,X,Y,"FOR SHARE OF c"),
    case Row of
        not_found -> yonder_world_baseline:terrain(C,W,X,Y);
        #{revision:=Revision,snapshot:=Snapshot}=Value ->
            Overlay = overlays(C,W,X,Y),
            {ok,Value#{overlays=>Overlay,needs_consolidation=>
                length(Overlay) >= 128 orelse length(Overlay)*19 > byte_size(Snapshot)/4,
                revision=>Revision}}
    end.
lock(C,W,Changes) ->
    Keys = [{X,Y} || {terrain,X,Y,_,_} <- Changes],
    case length(Keys) =:= length(lists:usort(Keys)) of true -> ok; false -> throw(duplicate_chunk_change) end,
    maps:from_list([begin
        case is_integer(X) andalso is_integer(Y) andalso is_integer(Revision)
            andalso is_list(Edits) andalso length(Edits) > 0 andalso length(Edits) =< 128 of
            true -> ok; false -> throw(invalid_terrain_change)
        end,
        Value = case chunk(C,W,X,Y,"FOR UPDATE OF c") of
            #{revision:=Revision}=V -> V;
            not_found -> throw(chunk_not_found);
            _ -> throw(terrain_revision_conflict)
        end,
        #{width:=Width,height:=Height} = Value,
        Indices = [begin
            case is_integer(I) andalso I >= 0 andalso I < Width*Height
                 andalso is_binary(Bin) andalso byte_size(Bin) =:= 9
                 andalso yonder_ymap_stream:validate_snapshot(Bin) of
                true -> I; false -> throw(invalid_corner)
            end
        end || {I,Bin} <- Edits],
        case length(Indices) =:= length(Edits) andalso length(Indices) =:= length(lists:usort(Indices)) of
            true -> ok; false -> throw(duplicate_or_invalid_corner)
        end,
        {{X,Y},Revision}
    end || {terrain,X,Y,Revision,Edits} <- lists:sort(Changes)]).

apply(C,W,Changes) ->
    lists:foreach(fun({terrain,X,Y,Revision,Edits}) ->
        Next = Revision+1,
        lists:foreach(fun({Index,Bin}) ->
            {ok,1} = epgsql:equery(C,"INSERT INTO yonder_corner_overlays(world_id,chunk_x,chunk_y,corner_index,revision,value)"
                " VALUES($1,$2,$3,$4,$5,$6) ON CONFLICT(world_id,chunk_x,chunk_y,corner_index)"
                " DO UPDATE SET revision=EXCLUDED.revision,value=EXCLUDED.value",[W,X,Y,Index,Next,Bin])
        end,Edits),
        {ok,1} = epgsql:equery(C,"UPDATE yonder_chunks SET revision=$4 WHERE world_id=$1 AND x=$2 AND y=$3",[W,X,Y,Next]),
        {ok,1}=epgsql:equery(C,"INSERT INTO yonder_terrain_maintenance(world_id,x,y,revision) VALUES($1,$2,$3,$4)"
            " ON CONFLICT(world_id,x,y) DO UPDATE SET revision=EXCLUDED.revision",[W,X,Y,Next])
    end,Changes),
    yonder_animal_pg:terrain_events(C,W,Changes).

consolidate(C,W,_Generation,X,Y,Expected) ->
    case chunk(C,W,X,Y,"FOR UPDATE OF c") of
        #{revision:=Expected,snapshot:=Snapshot} ->
            Edits = maps:from_list([{I,Bin} || {I,_Rev,Bin} <- overlays(C,W,X,Y)]),
            Packed = iolist_to_binary([maps:get(I,Edits,binary:part(Snapshot,I*9,9))
                || I <- lists:seq(0,byte_size(Snapshot) div 9-1)]),
            {ok,1} = epgsql:equery(C,"UPDATE yonder_chunks SET snapshot=$4,snapshot_revision=revision"
                " WHERE world_id=$1 AND x=$2 AND y=$3",[W,X,Y,Packed]),
            {ok,_} = epgsql:equery(C,"DELETE FROM yonder_corner_overlays WHERE world_id=$1 AND chunk_x=$2"
                " AND chunk_y=$3 AND revision<=$4",[W,X,Y,Expected]),
            {ok,_}=epgsql:equery(C,"DELETE FROM yonder_terrain_maintenance WHERE world_id=$1 AND x=$2 AND y=$3 AND revision<=$4",[W,X,Y,Expected]), {ok,Expected};
        not_found -> throw(chunk_not_found);
        _ -> throw(revision_conflict)
    end.
chunk(C,W,X,Y,Lock) ->
    {ok,_,Rows} = epgsql:equery(C,"SELECT c.revision,c.snapshot_revision,c.snapshot,w.width,w.height,c.fishing_habitat"
        " FROM yonder_chunks c JOIN yonder_worlds w ON w.id=c.world_id"
        " WHERE c.world_id=$1 AND c.x=$2 AND c.y=$3 "++Lock,[W,X,Y]),
    case Rows of
        [] -> not_found;
        [{Revision,SnapshotRevision,Snapshot,Width,Height,Habitat}] ->
            {Cw,Ch} = yonder_ymap_stream:extent(Width,Height,{X,Y}),
            case byte_size(Snapshot) =:= Cw*Ch*9 of true -> ok; false -> throw(invalid_snapshot) end,
            #{habitat=>Habitat,width=>Cw,height=>Ch,revision=>Revision,snapshot_revision=>SnapshotRevision,snapshot=>Snapshot}
    end.
overlays(C,W,X,Y) ->
    {ok,_,Rows} = epgsql:equery(C,"SELECT corner_index,revision,value FROM yonder_corner_overlays"
        " WHERE world_id=$1 AND chunk_x=$2 AND chunk_y=$3 ORDER BY corner_index LIMIT 1089",[W,X,Y]), Rows.

overview(C,W,Y,X) ->
    case yonder_world_baseline:overview(C,W,Y,X) of
        not_found->legacy_overview(C,W,Y,X);
        Reply->Reply
    end.
legacy_overview(C,W,Y,X) ->
    {ok,_,[{Width,Height}]}=epgsql:equery(C,"SELECT width,height FROM yonder_worlds WHERE id=$1",[W]),
    Stride=yonder_distant:stride(Width,Height),
    %% Fetch only chunks containing a sampled corner, including the clamped
    %% outer edge. Traverse the existing (world_id,x,y) primary key; sorting
    %% every remaining chunk for each page makes large-world boot quadratic.
    %% Compact indexed tree cells avoid scanning entity payloads.
    {ok,_,Rows}=epgsql:equery(C,
        "WITH p AS (SELECT c.x,c.y,c.snapshot,w.width,w.height,"
        " least(32,w.width-c.x*32)+CASE WHEN c.x=(w.width-1)/32 THEN 1 ELSE 0 END cw,"
        " least(32,w.height-c.y*32)+CASE WHEN c.y=(w.height-1)/32 THEN 1 ELSE 0 END ch"
        " FROM yonder_chunks c JOIN yonder_worlds w ON w.id=c.world_id"
        " WHERE c.world_id=$1 AND (c.x,c.y)>($3,$2)"
        " AND (c.x%greatest(1,$4::integer/32)=0 OR c.x=(w.width-1)/32)"
        " AND (c.y%greatest(1,$4::integer/32)=0 OR c.y=(w.height-1)/32)"
        " ORDER BY c.x,c.y LIMIT 128)"
        " SELECT p.x,p.y,sx.v,sy.v,coalesce(o.value,substring(p.snapshot from (sy.v*p.cw+sx.v)*9+1 for 9)),"
        " (SELECT count(*) FROM yonder_ecology_tree_cells t WHERE t.world_id=$1 AND t.x=p.x AND t.y=p.y"
        " AND t.cell%32 BETWEEN sx.v AND sx.v+15 AND t.cell/32 BETWEEN sy.v AND sy.v+15)"
        " FROM p CROSS JOIN LATERAL (SELECT v FROM generate_series(0,p.cw-1) v WHERE (p.x*32+v)%$4=0"
        " UNION SELECT p.cw-1 WHERE p.x*32+p.cw-1=p.width) sx"
        " CROSS JOIN LATERAL (SELECT v FROM generate_series(0,p.ch-1) v WHERE (p.y*32+v)%$4=0"
        " UNION SELECT p.ch-1 WHERE p.y*32+p.ch-1=p.height) sy"
        " LEFT JOIN yonder_corner_overlays o ON o.world_id=$1 AND o.chunk_x=p.x AND o.chunk_y=p.y AND o.corner_index=sy.v*p.cw+sx.v"
        " ORDER BY p.x,p.y,sy.v,sx.v",[W,Y,X,Stride]),
    Points=[{{Cx*32+I,Cy*32+J},{Height0,yonder:material_from_id(M),Rock}} ||
        {Cx,Cy,I,J,<<Height0:32/little-signed,M:8,Rock:32/little-signed>>,_}<-Rows],
    Trees=[{{Cx*32+I,Cy*32+J},N}||{Cx,Cy,I,J,_,N}<-Rows],
    {ok,#{points=>Points,occupancy=>Trees,next=>case Rows of []->done; _->{Nx,Ny,_,_,_,_}=lists:last(Rows),{Ny,Nx} end}}.

maintain(C,Name)->
    {ok,_,Candidates}=epgsql:equery(C,"SELECT q.world_id,q.x,q.y FROM yonder_terrain_maintenance q"
        " JOIN yonder_worlds w ON w.id=q.world_id WHERE w.active AND w.name=$1"
        " AND q.queued_at<clock_timestamp()-interval '30 seconds' ORDER BY q.queued_at LIMIT 1",[Name]),
    case Candidates of
        []->{ok,idle};
        [{W,X,Y}]->
            %% Lock terrain before its queue entry, matching mutation lock order.
            #{revision:=R}=chunk(C,W,X,Y,"FOR UPDATE OF c"),
            consolidate(C,W,unused,X,Y,R)
    end.

-module(yonder_pg_terrain).
-export([get/4, lock/3, apply/3, consolidate/6, terrain_change/1]).

terrain_change({terrain,_,_,_,_}) -> true;
terrain_change(_) -> false.

get(C,W,X,Y) ->
    %% Caller holds a transaction: share lock prevents mixing snapshot and overlay
    %% from different revisions. One chunk is at most 1089 unique corners.
    Row = chunk(C,W,X,Y,"FOR SHARE OF c"),
    case Row of
        not_found -> not_found;
        #{revision:=Revision,snapshot:=Snapshot}=Value ->
            Overlay = overlays(C,W,X,Y),
            {ok,Value#{overlays=>Overlay,needs_consolidation=>
                length(Overlay) >= 128 orelse length(Overlay)*15 > byte_size(Snapshot)/4,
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
            _ -> throw(revision_conflict)
        end,
        #{width:=Width,height:=Height} = Value,
        Indices = [begin
            case is_integer(I) andalso I >= 0 andalso I < Width*Height
                 andalso is_binary(Bin) andalso byte_size(Bin) =:= 5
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
        {ok,1} = epgsql:equery(C,"UPDATE yonder_chunks SET revision=$4 WHERE world_id=$1 AND x=$2 AND y=$3",[W,X,Y,Next])
    end,Changes).

consolidate(C,W,_Generation,X,Y,Expected) ->
    case chunk(C,W,X,Y,"FOR UPDATE OF c") of
        #{revision:=Expected,snapshot:=Snapshot} ->
            Edits = maps:from_list([{I,Bin} || {I,_Rev,Bin} <- overlays(C,W,X,Y)]),
            Packed = iolist_to_binary([maps:get(I,Edits,binary:part(Snapshot,I*5,5))
                || I <- lists:seq(0,byte_size(Snapshot) div 5-1)]),
            {ok,1} = epgsql:equery(C,"UPDATE yonder_chunks SET snapshot=$4,snapshot_revision=revision"
                " WHERE world_id=$1 AND x=$2 AND y=$3",[W,X,Y,Packed]),
            {ok,_} = epgsql:equery(C,"DELETE FROM yonder_corner_overlays WHERE world_id=$1 AND chunk_x=$2"
                " AND chunk_y=$3 AND revision<=$4",[W,X,Y,Expected]), {ok,Expected};
        not_found -> throw(chunk_not_found);
        _ -> throw(revision_conflict)
    end.
chunk(C,W,X,Y,Lock) ->
    {ok,_,Rows} = epgsql:equery(C,"SELECT c.revision,c.snapshot_revision,c.snapshot,w.width,w.height"
        " FROM yonder_chunks c JOIN yonder_worlds w ON w.id=c.world_id"
        " WHERE c.world_id=$1 AND c.x=$2 AND c.y=$3 "++Lock,[W,X,Y]),
    case Rows of
        [] -> not_found;
        [{Revision,SnapshotRevision,Snapshot,Width,Height}] ->
            {Cw,Ch} = yonder_ymap_stream:extent(Width,Height,{X,Y}),
            case byte_size(Snapshot) =:= Cw*Ch*5 of true -> ok; false -> throw(invalid_snapshot) end,
            #{width=>Cw,height=>Ch,revision=>Revision,snapshot_revision=>SnapshotRevision,snapshot=>Snapshot}
    end.
overlays(C,W,X,Y) ->
    {ok,_,Rows} = epgsql:equery(C,"SELECT corner_index,revision,value FROM yonder_corner_overlays"
        " WHERE world_id=$1 AND chunk_x=$2 AND chunk_y=$3 ORDER BY corner_index LIMIT 1089",[W,X,Y]), Rows.

-module(yonder_pg_objects).
-export([touch/4,page/9,container_page/7,world_page/5,validate_density/3]).

%% Caller has already locked the bounded entity footprint. Include old roots
%% (removal, pickup, nested contents) and new roots (drop, birth, relocation).
%% Chunk locks always follow entity locks and are acquired in coordinate order.
touch(_,_,[],[]) -> ok;
touch(C,W,Ids,Changes) ->
    {ok,_,Old} = epgsql:equery(C,"SELECT chunk_x,chunk_y FROM yonder_entities"
        " WHERE world_id=$1 AND id=ANY($2::bigint[]) AND container_id IS NULL AND kind<>1 AND NOT deleted",[W,Ids]),
    New = [{maps:get(chunk_x,R),maps:get(chunk_y,R)} || {put,#{kind:=K}=R}<-Changes,
        K=/=player,maps:get(container_id,R,null)=:=null],
    lists:foreach(fun({X,Y}) ->
        ensure(C,W,X,Y),
        {ok,1} = epgsql:equery(C,"UPDATE yonder_object_chunks SET revision=revision+1 WHERE world_id=$1 AND x=$2 AND y=$3",[W,X,Y])
    end,lists:usort(Old++New++old_footprints(C,W,Ids)++new_footprints(Changes))),ok.

%% Returns only a bounded prefix of IDs. It measures payload sizes before
%% fetching bodies, so a dense page cannot allocate Limit * 64 KiB of payload.
%% The shared chunk lock keeps both stages at the same object revision.
page(C,W,X,Y,Location,Expected,After,Limit,Bytes) ->
    {ok,_,[{Width,Height}]} = epgsql:equery(C,"SELECT width,height FROM yonder_worlds WHERE id=$1",[W]),
    true = X<(Width+31) div 32 andalso Y<(Height+31) div 32,
    ensure(C,W,X,Y),
    {ok,_,[{Revision}]} = epgsql:equery(C,"SELECT revision FROM yonder_object_chunks WHERE world_id=$1 AND x=$2 AND y=$3 FOR SHARE",[W,X,Y]),
    case Expected=:=any orelse Expected=:=Revision of true->ok; false->throw(revision_conflict) end,
    Where = case Location of surface->" AND e.container_id IS NULL AND NOT e.buried"; buried->" AND e.buried" end,
    %% An OR with a footprint subquery makes ORDER BY/LIMIT walk the world's
    %% entity IDs, filtering millions of unrelated trees for each chunk page.
    %% Read two indexed, bounded prefixes instead. UNION removes roots also
    %% listed in this chunk's footprints before applying the final page limit.
    Fields = "SELECT e.id,octet_length(e.payload)+coalesce(octet_length(e.spatial_key),0)+512 AS cost",
    {ok,_,Candidates} = epgsql:equery(C,
        "("++Fields++" FROM yonder_entities e WHERE e.world_id=$1 AND e.chunk_x=$2 AND e.chunk_y=$3"
        " AND e.id>$4 AND NOT e.deleted AND e.kind<>1"++Where++" ORDER BY e.id LIMIT $5) UNION ("++Fields++
        " FROM yonder_object_footprints f JOIN yonder_entities e ON e.world_id=f.world_id AND e.id=f.entity_id"
        " WHERE f.world_id=$1 AND f.x=$2 AND f.y=$3 AND f.entity_id>$4"
        " AND NOT e.deleted AND e.kind<>1"++Where++" ORDER BY e.id LIMIT $5) ORDER BY id LIMIT $5",
        [W,X,Y,After,Limit+1]),
    {Ids,More} = prefix(Candidates,Limit,Bytes-256,[]),
    Next = case Ids of []->After; _->lists:last(Ids) end,
    #{ids=>Ids,revision=>Revision,next=>Next,more=>More}.
container_page(C,W,Parent,Expected,After,Limit,Bytes) ->
    {ok,_,Parents} = epgsql:equery(C,"SELECT revision FROM yonder_entities WHERE world_id=$1 AND id=$2 AND NOT deleted FOR SHARE",[W,Parent]),
    Revision = case Parents of [{R}]->R; []->throw(container_not_found) end,
    case Expected=:=any orelse Expected=:=Revision of true->ok; false->throw(revision_conflict) end,
    {ok,_,Candidates} = epgsql:equery(C,"SELECT id,octet_length(payload)+coalesce(octet_length(spatial_key),0)+512 FROM yonder_entities"
        " WHERE world_id=$1 AND container_id=$2 AND id>$3 AND NOT deleted ORDER BY id LIMIT $4",[W,Parent,After,Limit+1]),
    {Ids,More} = prefix(Candidates,Limit,Bytes-256,[]),
    #{ids=>Ids,revision=>Revision,next=>case Ids of []->After; _->lists:last(Ids) end,more=>More}.

ensure(C,W,X,Y) ->
    {ok,_} = epgsql:equery(C,"INSERT INTO yonder_object_chunks(world_id,x,y) VALUES($1,$2,$3) ON CONFLICT DO NOTHING",[W,X,Y]),ok.
prefix([],_,_,Acc) -> {lists:reverse(Acc),false};
prefix(_,0,_,Acc) -> {lists:reverse(Acc),true};
prefix([{Id,Cost}|Rest],N,Bytes,Acc) when Cost=<Bytes -> prefix(Rest,N-1,Bytes-Cost,[Id|Acc]);
prefix(_,_,_,[]) -> throw(object_size_budget);
prefix(_,_,_,Acc) -> {lists:reverse(Acc),true}.

world_page(C,W,After,Limit,Bytes)->
    {ok,_,Candidates}=epgsql:equery(C,"SELECT id,octet_length(payload)+coalesce(octet_length(spatial_key),0)+512 FROM yonder_entities"
        " WHERE world_id=$1 AND id>$2 AND container_id IS NULL AND NOT deleted AND kind<>1 ORDER BY id LIMIT $3 FOR SHARE",[W,After,Limit+1]),
    {Ids,More}=prefix(Candidates,Limit,Bytes-256,[]),
    #{ids=>Ids,next=>case Ids of []->After; _->lists:last(Ids) end,more=>More}.

%% Growth cannot create a chunk that the bounded activation reader cannot load.
%% Called after changes, while touch/4 still holds the chunk revision locks.
validate_density(C,W,Changes)->
    Keys=lists:usort([{maps:get(chunk_x,R),maps:get(chunk_y,R)} || {put,R}<-Changes,
        maps:get(kind,R)=/=player,maps:get(container_id,R,null)=:=null]),
    lists:foreach(fun({X,Y})->
        {ok,_,[{Count,Cost}]}=epgsql:equery(C,"WITH RECURSIVE members AS ("
            " SELECT id,octet_length(payload)*2+1024 cost,1 depth FROM yonder_entities WHERE world_id=$1"
            " AND chunk_x=$2 AND chunk_y=$3 AND kind<>1 AND container_id IS NULL AND NOT deleted"
            " UNION ALL SELECT e.id,octet_length(e.payload)*2+1024,m.depth+1 FROM yonder_entities e"
            " JOIN members m ON e.container_id=m.id WHERE e.world_id=$1 AND NOT e.deleted AND m.depth<64)"
            " SELECT count(*),coalesce(sum(cost),0)::bigint FROM (SELECT cost FROM members LIMIT 4097) bounded",[W,X,Y]),
        case Count=<4096 andalso Cost=<4194304 of true->ok; false->throw(object_density_budget) end
    end,Keys),ok.

old_footprints(C,W,Ids) ->
    {ok,_,Rows}=epgsql:equery(C,"SELECT DISTINCT x,y FROM yonder_object_footprints WHERE world_id=$1 AND entity_id=ANY($2::bigint[])",[W,Ids]),Rows.
new_footprints(Changes) -> lists:append([case yonder_expansion_storage:decode(maps:get(payload,R)) of
    #{item:=I}->yonder_expansion_storage:chunks(I);_->[] end || {put,#{kind:=item}=R}<-Changes,maps:get(container_id,R,null)=:=null]).

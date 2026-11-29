-module(yonder_pg_cooldown).
-export([change/1,get/5,apply/3,expire/4,expire_keys/4]).
change({cooldown,_,_,_,_,_}) -> true;
change(_) -> false.
get(C,W,Kind,X,Y) ->
    {ok,_,Rows} = epgsql:equery(C,"SELECT revision,until_ms FROM yonder_tile_cooldowns WHERE world_id=$1 AND kind=$2 AND x=$3 AND y=$4",
        [W,atom_to_binary(Kind),X,Y]),
    case Rows of [] -> not_found; [{R,U}] -> {ok,#{revision=>R,until_ms=>U}} end.
apply(C,W,Changes) ->
    Keys = [{K,X,Y} || {cooldown,K,X,Y,_,_}<-Changes],
    true = length(Keys) =:= length(lists:usort(Keys)),
    lists:foreach(fun({cooldown,Kind,X,Y,Expected,Until}) ->
        true = Kind =:= forage andalso is_integer(X) andalso X >= 0 andalso is_integer(Y) andalso Y >= 0,
        true = is_integer(Expected) andalso Expected >= 0 andalso is_integer(Until) andalso Until > 0,
        {ok,_,[{Width,Height}]} = epgsql:equery(C,"SELECT width,height FROM yonder_worlds WHERE id=$1",[W]),
        true = X < Width andalso Y < Height,
        {ok,_} = epgsql:equery(C,"INSERT INTO yonder_tile_cooldowns(world_id,kind,x,y,revision,until_ms)"
            " VALUES($1,$2,$3,$4,0,0) ON CONFLICT DO NOTHING",[W,atom_to_binary(Kind),X,Y]),
        {ok,_,[{Revision}]} = epgsql:equery(C,"SELECT revision FROM yonder_tile_cooldowns"
            " WHERE world_id=$1 AND kind=$2 AND x=$3 AND y=$4 FOR UPDATE",[W,atom_to_binary(Kind),X,Y]),
        case Revision =:= Expected of true -> ok; false ->
            yonder_metrics:add(db_cooldown_revision_conflicts),
            logger:warning("forage cooldown revision conflict: tile=~p expected=~p actual=~p",[{X,Y},Expected,Revision]),
            throw(revision_conflict) end,
        {ok,1} = epgsql:equery(C,"UPDATE yonder_tile_cooldowns SET revision=nextval('yonder_cooldown_revision'),until_ms=$5"
            " WHERE world_id=$1 AND kind=$2 AND x=$3 AND y=$4",[W,atom_to_binary(Kind),X,Y,Until])
    end,lists:sort(Changes)), ok.
expire(C,W,Now,Limit) ->
    {ok,N} = epgsql:equery(C,"WITH due AS (SELECT world_id,kind,x,y FROM yonder_tile_cooldowns"
        " WHERE world_id=$1 AND until_ms<=$2 ORDER BY until_ms,kind,x,y LIMIT $3 FOR UPDATE SKIP LOCKED)"
        " DELETE FROM yonder_tile_cooldowns c USING due d WHERE (c.world_id,c.kind,c.x,c.y)=(d.world_id,d.kind,d.x,d.y)",
        [W,Now,Limit]), {ok,N}.

%% Runtime expiry removes precisely the owner's selected versions. A renewed
%% cooldown must not be deleted by a delayed maintenance request.
expire_keys(C,W,Now,Keys) ->
    {Xs,Ys,Revisions,Untils} = lists:foldr(fun({X,Y,R,U},{Ax,Ay,Ar,Au}) ->
        {[X|Ax],[Y|Ay],[R|Ar],[U|Au]}
    end,{[],[],[],[]},Keys),
    {ok,N} = epgsql:equery(C,"DELETE FROM yonder_tile_cooldowns c USING"
        " unnest($2::integer[],$3::integer[],$4::bigint[],$5::bigint[]) AS d(x,y,revision,until_ms)"
        " WHERE c.world_id=$1 AND c.kind='forage' AND c.x=d.x AND c.y=d.y"
        " AND c.revision=d.revision AND c.until_ms=d.until_ms AND c.until_ms<=$6",
        [W,Xs,Ys,Revisions,Untils,Now]),
    case N =:= length(Keys) of true -> {ok,N}; false -> throw(revision_conflict) end.

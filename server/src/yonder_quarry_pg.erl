-module(yonder_quarry_pg).
-export([valid/1,changes/1,prepare/4,keys/1,guard/3,structure/3]).
-export([planting/3]).

%% Take physical locks before object/ecology locks, as quarrying does. A plant
%% action must not succeed against soil that a concurrent excavation removed.
planting(C,W,Changes)->
    Tiles=[{X*32+I rem 32,Y*32+I div 32}||{ecology,X,Y,{plant,I,_},[],_,_}<-Changes],
    case Tiles of []->ok;_->
        {Width,Height}=dimensions(C,W),
        Points=lists:usort(lists:append([yonder_map:tile_corners(X,Y)||{X,Y}<-Tiles])),
        Keys=lists:usort([{X,Y}||{X,Y,_}<-[yonder_ymap_stream:owner(Width,Height,A,B)||{A,B}<-Points]]),
        [begin {ok,_,[_]}=epgsql:equery(C,"SELECT revision FROM yonder_chunks WHERE world_id=$1 AND x=$2 AND y=$3 FOR SHARE",[W,X,Y]) end||{X,Y}<-Keys],
        Values=corners(C,W,Points,Width,Height),
        case lists:any(fun(<<H:32/little-signed,_M,R:32/little-signed>>)->H=<R end,Values) of
            true->throw(habitat_exposed_rock);false->ok end
    end.

valid({quarry,X,Y,Before,After}) when is_integer(X),X>=0,X=<65535,is_integer(Y),Y>=0,Y=<65535 ->
    yonder_quarry:lower(Before)=:={ok,After};
valid(_)->false.
changes(#{quarry:=#{corner:={X,Y},before:=Before,after_corner:=After}})->[{quarry,X,Y,Before,After}];
changes(_)->[].

%% Physical chunk locks are already held. Verify the precondition and exact
%% resulting corner; a guard cannot be attached to an unrelated terrain edit.
prepare(_,_,[],_)->[];
prepare(C,W,[{quarry,X,Y,Before,After}=Q],Terrain)->
    true=valid(Q),{Width,Height}=dimensions(C,W),
    {Cx,Cy,I}=yonder_ymap_stream:owner(Width,Height,X,Y),
    [BeforeBin]=corners(C,W,[{X,Y}],Width,Height),
    case BeforeBin=:=pack(Before) of true->ok;false->throw(terrain_revision_conflict) end,
    [Edits]=[Es||{terrain,Ax,Ay,_,Es}<-Terrain,Ax=:=Cx,Ay=:=Cy],
    true=lists:keyfind(I,1,Edits)=:={I,pack(After)},
    [#{tiles=>yonder_quarry:footprint({X,Y},Width,Height),rock=>element(3,After)}].
keys(Guards)->lists:usort([{X div 32,Y div 32}||#{tiles:=Tiles}<-Guards,{X,Y}<-Tiles]).
guard(_,_,[])->ok;
guard(C,W,[#{tiles:=Tiles,rock:=Rock}])->
    Slots=[iolist_to_binary(io_lib:format("building:~B:~B",[X,Y]))||{X,Y}<-Tiles],
    {ok,_,Buildings}=epgsql:equery(C,"SELECT 1 FROM yonder_construction_claims WHERE world_id=$1 AND slot=ANY($2::text[]) LIMIT 1",[W,Slots]),
    case Buildings of []->ok;_->throw(quarry_building_protected) end,
    %% Four indexed columns, bounded identities/payloads; never load an entire
    %% neighbouring object collection. Too many candidates reject safely.
    {ok,_,Rows}=epgsql:equery(C,"SELECT DISTINCT e.id,CASE WHEN octet_length(e.payload)<=4096 THEN e.payload ELSE NULL END"
        " FROM yonder_construction_claims c JOIN unnest($2::text[],$3::text[]) t(x,y)"
        " ON split_part(c.slot,':',2)=t.x AND split_part(c.slot,':',3)=t.y"
        " JOIN yonder_entities e ON e.world_id=c.world_id AND e.id=c.entity_id"
        " WHERE c.world_id=$1 AND c.slot LIKE 'mine:%' AND NOT e.deleted LIMIT 65",
        [W,[integer_to_binary(X)||{X,_}<-Tiles],[integer_to_binary(Y)||{_,Y}<-Tiles]]),
    case length(Rows)=<64 of true->ok;false->throw(quarry_occupancy_budget) end,
    lists:foreach(fun
        ({_,null})->throw(quarry_occupancy_budget);
        ({_,Payload})->#{item:=Mine}=yonder_expansion_storage:decode(Payload),
            try yonder_quarry:protect(Mine,Tiles,Rock)
            catch throw:{quarry,_}->throw(quarry_mine_protected) end
    end,Rows),ok.

%% Construction already holds its object footprint locks. Quarrying takes
%% those same locks before checking occupancy and changing terrain. Read the
%% latest committed corners without taking inverse-order terrain locks: either
%% construction commits first and blocks the quarry, or it checks the quarry's
%% committed result. This also covers a previously empty construction tile.
structure(C,W,#{tiles:=Tiles}=I) when length(Tiles)>0,length(Tiles)=<256 ->
    Slots=[iolist_to_binary(io_lib:format("building:~B:~B",[X,Y]))||{X,Y}<-Tiles],
    {ok,_,[{Claimed}]}=epgsql:equery(C,"SELECT count(*) FROM yonder_construction_claims"
        " WHERE world_id=$1 AND entity_id=$2 AND slot=ANY($3::text[])",[W,maps:get(id,I,0),Slots]),
    case Claimed=:=length(Tiles) of
        %% Existing footprints already exclude quarrying. Repair/contribution
        %% must retain its prior behaviour if ordinary soil digging has changed
        %% a corner under a legacy building. Revalidate only new footprint land.
        true->ok;
        false->
            {Width,Height}=dimensions(C,W),
            Points=lists:usort(lists:append([yonder_map:tile_corners(X,Y)||{X,Y}<-Tiles])),
            Values=corners(C,W,Points,Width,Height),
            Heights=lists:usort([H||<<H:32/little-signed,_:40>><-Values]),
            case Heights of [H] when H>=0->ok;_->throw(construction_ground_changed) end
    end;
structure(C,W,#{type:=mine_section,tile_x:=X,tile_y:=Y,mining:=M})->
    case maps:get(entrance,M,false) of true->ok;false->
        {Width,Height}=dimensions(C,W),
        Values=corners(C,W,yonder_map:tile_corners(X,Y),Width,Height),
        Minimum=lists:min([R||<<_:40,R:32/little-signed>><-Values]),
        case yonder_map:height_to_m(Minimum)>=maps:get(floor,M)+max(0,maps:get(rise,M,0))+4 of
            true->ok;false->throw(quarry_mine_protected) end
    end;
structure(_,_,_)->ok.

dimensions(C,W)->{ok,_,[{Width,Height}]}=epgsql:equery(C,"SELECT width,height FROM yonder_worlds WHERE id=$1",[W]),{Width,Height}.
corners(C,W,Points,Width,Height)->
    Locations=[yonder_ymap_stream:owner(Width,Height,X,Y)||{X,Y}<-Points],
    {ok,_,Rows}=epgsql:equery(C,"SELECT coalesce(o.value,substring(c.snapshot FROM p.i*9+1 FOR 9))"
        " FROM unnest($2::integer[],$3::integer[],$4::integer[]) WITH ORDINALITY p(x,y,i,n)"
        " JOIN yonder_chunks c ON c.world_id=$1 AND c.x=p.x AND c.y=p.y"
        " LEFT JOIN yonder_corner_overlays o ON o.world_id=c.world_id AND o.chunk_x=p.x AND o.chunk_y=p.y AND o.corner_index=p.i"
        " ORDER BY p.n",[W,[X||{X,_,_}<-Locations],[Y||{_,Y,_}<-Locations],[I||{_,_,I}<-Locations]]),
    true=length(Rows)=:=length(Points),[B||{B}<-Rows].
pack({H,M,R})-><<H:32/little-signed,(yonder:material_id(M)),R:32/little-signed>>.

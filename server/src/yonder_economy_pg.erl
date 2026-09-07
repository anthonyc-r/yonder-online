-module(yonder_economy_pg).
-export([request/7]).

%% Projection for inventory crafting/combining and local terrain edits. All
%% rows/chunks are supplied by the owner cache; this function never reads IO.
%% Container spill/lifecycle projection is deliberately rejected until its
%% independently stored descendants can be included in the bounded footprint.
request(World,Generation,Operation,Hash,Plan,Rows,View) ->
    try
        case {maps:get(ground,Plan),maps:get(buried,Plan),maps:get(expected_ground,Plan)} of
            {[],[],[]} -> ok;
            _ -> throw(lifecycle_projection_required)
        end,
        Before = maps:get(before,Plan), After = maps:get(player,Plan),
        Actor = maps:get(entity_id,Before), PR = row(Actor,Rows),
        true = maps:get(kind,PR) =:= player,
        true = maps:get(container_id,PR,null) =:= null,
        true = maps:get(payload,PR) =:= yonder_transfer_pg:player_payload(Before),
        Old = inventory(Before), New = inventory(After),
        Ids = lists:usort(maps:keys(Old)++maps:keys(New)),
        Changed = [Id || Id<-Ids,maps:get(Id,Old,absent) =/= maps:get(Id,New,absent)],
        case length(Changed) =< 63 of true -> ok; false -> throw(operation_budget) end,
        {Expected,Changes} = lists:foldl(fun(Id,{Locks,Writes}) ->
            Prev = maps:get(Id,Old,absent), Next = maps:get(Id,New,absent),
            {Lock,Write} = item_change(Id,Prev,Next,Actor,PR,Rows),
            {[Lock|Locks],[Write|Writes]}
        end,{[lock(PR)],[{put,PR#{payload=>yonder_transfer_pg:player_payload(After)}}]},Changed),
        Terrain = terrain(maps:get(terrain,Plan),View),
        Receipt = term_to_binary(#{version=>1,action=>economy,player=>Actor,
            player_revision=>maps:get(revision,PR)+1,items=>Changed,
            chunks=>[{X,Y,R+1} || {terrain,X,Y,R,_}<-Terrain]},[deterministic]),
        Request = {mutate,World,Actor,Operation,Generation,Hash,lists:sort(Expected),
            lists:reverse(Changes)++Terrain,Receipt},
        case yonder_pg:valid_request(Request) andalso erlang:external_size(Request) =< 131072 of
            true -> {ok,Request}; false -> {error,operation_budget}
        end
    catch
        throw:Reason -> {error,Reason};
        error:_ -> {error,invalid_economy_state}
    end.

inventory(P) ->
    Items = maps:get(inventory,P), Map = maps:from_list([{maps:get(id,I),I} || I<-Items]),
    true = map_size(Map) =:= length(Items), Map.
row(Id,Rows) ->
    case maps:find(Id,Rows) of
        {ok,#{payload_version:=1,deleted:=false}=R} -> R;
        error -> throw({cache_miss,Id});
        _ -> throw(invalid_entity)
    end.
lock(#{id:=Id,revision:=R,owner_epoch:=E}) -> {Id,R,E}.
item_change(Id,absent,Next,Actor,PR,Rows) ->
    %% Explicit absence must come from allocation/cache, not a missing read.
    case maps:find(Id,Rows) of
        {ok,absent} -> ok;
        error -> throw({cache_miss,Id});
        _ -> throw(identity_conflict)
    end,
    true = yonder_identity:kind(Id) =:= item,
    [] = yonder_item:contents(Next),
    R = (maps:with([region_x,region_y,chunk_x,chunk_y],PR))#{
        id=>Id,kind=>item,container_id=>Actor,owner_epoch=>1,payload_version=>1,
        payload=>yonder_transfer_pg:item_payload(Next)},
    {{Id,0,0},{put,R}};
item_change(Id,Prev,Next,Actor,_,Rows) ->
    R = row(Id,Rows),
    true = maps:get(kind,R) =:= item,
    true = maps:get(container_id,R) =:= Actor,
    true = maps:get(payload,R) =:= yonder_transfer_pg:item_payload(Prev),
    Write = case Next of
        absent -> [] = yonder_item:contents(Prev), {delete,Id};
        _ ->
            true = yonder_item:contents(Prev) =:= yonder_item:contents(Next),
            {put,R#{payload=>yonder_transfer_pg:item_payload(Next)}}
    end,
    {lock(R),Write}.

terrain([],_) -> [];
terrain(Edits,#{width:=W,height:=H,chunks:=Chunks}) ->
    true = length(Edits) =< 128,
    Keys = [XY || {XY,_,_}<-Edits], true = length(Keys) =:= length(lists:usort(Keys)),
    Groups = lists:foldl(fun({{X,Y},Old,New},Acc) ->
        {Cx,Cy,Index} = yonder_ymap_stream:owner(W,H,X,Y),
        Key = {Cx,Cy},
        Chunk = case maps:find(Key,Chunks) of
            {ok,V} -> V; error -> throw({chunk_cache_miss,Key})
        end,
        {CW,CH} = yonder_ymap_stream:extent(W,H,Key),
        #{width:=CW,height:=CH,snapshot:=Snapshot,overlays:=Overlays} = Chunk,
        true = byte_size(Snapshot) =:= CW*CH*5,
        Actual = case lists:keyfind(Index,1,Overlays) of
            false -> binary:part(Snapshot,Index*5,5);
            {Index,_,Value} -> Value
        end,
        case Actual =:= corner(Old) of true -> ok; false -> throw(terrain_cache_conflict) end,
        Acc#{Key=>[{Index,corner(New)}|maps:get(Key,Acc,[])]}
    end,#{},Edits),
    [{terrain,X,Y,maps:get(revision,maps:get({X,Y},Chunks)),lists:sort(Values)}
        || {{X,Y},Values}<-lists:sort(maps:to_list(Groups))].
corner(Value) ->
    H = yonder_map:corner_height(Value), R = yonder_map:corner_rock(Value),
    M = yonder:material_id(yonder_map:corner_material(Value)),
    %% Validate before packing, rather than silently truncating a bad integer.
    true = is_integer(H) andalso H >= -32768 andalso H =< 32767,
    true = is_integer(R) andalso R >= -32768 andalso R =< 32767,
    Bin = <<H:16/little-signed,M:8,R:16/little-signed>>,
    true = yonder_ymap_stream:validate_snapshot(Bin), Bin.

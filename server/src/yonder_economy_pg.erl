-module(yonder_economy_pg).
-export([request/7,terrain/2]).

%% Projection for inventory crafting/combining and local terrain edits. All
%% rows/chunks are supplied by the owner cache; this function never reads IO.
%% Container spill/lifecycle projection is deliberately rejected until its
%% independently stored descendants can be included in the bounded footprint.
%% PvP updates the two independently owned characters in one bounded mutation.
request(W,G,O,H,#{ecology:=Ecology}=Plan,Rows,View) when is_list(Ecology),length(Ecology)=<1 ->
    case request(W,G,O,H,maps:remove(ecology,Plan),Rows,View) of
        {ok,{mutate,W,Actor,O,G,H,Locks,Changes,Receipt}}->
            Edits=[{ecology,X,Y,R,Cells,Now,Due}||{X,Y,R,Cells,Now,Due}<-Ecology],
            Q={mutate,W,Actor,O,G,H,Locks,Changes++Edits,Receipt},
            case length(Edits)=:=length(Ecology) andalso yonder_pg:valid_request(Q)
                andalso erlang:external_size(Q)=<131072 of true->{ok,Q};false->{error,operation_budget} end;
        Error->Error end;
request(W,G,O,H,#{trade_exchange:=_}=Plan,Rows,View)->yonder_trade_pg:request(W,G,O,H,Plan,Rows,View);
request(W,G,O,H,#{vessel_handoff:=_}=Plan,Rows,_View)->
    yonder_vessel_handoff_pg:request(W,G,O,H,Plan,Rows);
request(W,G,O,H,#{pvp_attacker:=Attack}=Plan,Rows,View) ->
    case {request(W,G,O,H,maps:without([pvp_attacker,pvp_rows],Plan),Rows,View),
          request(W,G,O,H,Attack,Rows,View)} of
        {{ok,{mutate,W,Actor,O,G,H,L1,C1,R}},{ok,{mutate,W,_,O,G,H,L2,C2,_}}}->
            Locks=lists:sort(L1++L2),Q={mutate,W,Actor,O,G,H,Locks,C1++C2,R},
            case length(Locks)=:=length(lists:usort([Id||{Id,_,_}<-Locks])) andalso
                yonder_pg:valid_request(Q) andalso erlang:external_size(Q)=<131072 of
                true->{ok,Q};false->{error,operation_budget} end;
        {{error,E},_}->{error,E};{_,{error,E}}->{error,E}
    end;
request(W,G,O,H,#{expansion:=true}=Plan,Rows,View) ->
    yonder_expansion_pg:request(W,G,O,H,Plan,Rows,View);
request(World,Generation,Operation,Hash,#{lifecycle:={death,_}}=Plan,Rows,_View) ->
    yonder_death_pg:request(World,Generation,Operation,Hash,Plan,Rows);
request(World,Generation,Operation,Hash,#{bury:=[_|_]}=Plan,Rows,View) ->
    yonder_burial_pg:request(World,Generation,Operation,Hash,Plan,Rows,View);
request(World,Generation,Operation,Hash,#{buried:=[_|_]}=Plan,Rows,View) ->
    yonder_burial_pg:request(World,Generation,Operation,Hash,Plan,Rows,View);
request(World,Generation,Operation,Hash,Plan,Rows,View) ->
    try
        Cooldowns = cooldowns(maps:get(cooldowns,Plan,[]),View),
        case {maps:get(buried,Plan),maps:get(bury,Plan,[])} of
            {[],[]} -> ok;
            _ -> throw(lifecycle_projection_required)
        end,
        Before = maps:get(before,Plan), After = maps:get(player,Plan),
        Actor = maps:get(entity_id,Before), PR = row(Actor,Rows),
        true = maps:get(kind,PR) =:= player,
        true = maps:get(container_id,PR,null) =:= null,
        true = yonder_transfer_pg:player_matches(maps:get(payload,PR),Before),
        Old = inventory(Before), New = inventory(After),
        Ids = lists:usort(maps:keys(Old)++maps:keys(New)),
        Changed = [Id || Id<-Ids,maps:get(Id,Old,absent) =/= maps:get(Id,New,absent)],
        case length(Changed) =< 63 of true -> ok; false -> throw(operation_budget) end,
        {Expected,Changes} = lists:foldl(fun(Id,{Locks,Writes}) ->
            Prev = maps:get(Id,Old,absent), Next = maps:get(Id,New,absent),
            {Lock,Write} = item_change(Id,Prev,Next,Actor,PR,Rows),
            descendants(Prev,Next,Id,PR,Rows,[Lock|Locks],[Write|Writes],64)
        end,{[lock(PR)],[{put,PR#{payload=>yonder_transfer_pg:player_snapshot_payload(After)}}]},Changed),
        Terrain = terrain(maps:get(terrain,Plan),View),
        {WallLocks,WallWrites} = walls(maps:get(walls,Plan,[]),Rows,View),
        {TreeLocks,TreeWrites} = trees(maps:get(trees,Plan,[]),Rows),
        {GroundLocks,GroundWrites} = ground(Plan,Rows,PR),
        AllLocks = lists:sort(Expected++WallLocks++TreeLocks++GroundLocks),
        true = length(AllLocks) =:= length(lists:usort([I || {I,_,_}<-AllLocks])),
        Receipt = term_to_binary(#{version=>1,action=>economy,player=>Actor,
            player_revision=>maps:get(revision,PR)+1,items=>Changed,
            chunks=>[{X,Y,R+1} || {terrain,X,Y,R,_}<-Terrain],
            walls=>[maps:with([id,spatial_key],R) || {put,R}<-WallWrites],
            trees=>[I || {I,_,_}<-TreeLocks],ground=>[I || {I,_,_}<-GroundLocks],
            cooldowns=>[{K,X,Y,U} || {cooldown,K,X,Y,_,U}<-Cooldowns]},[deterministic]),
        Request = {mutate,World,Actor,Operation,Generation,Hash,AllLocks,
            lists:reverse(Changes)++Terrain++WallWrites++TreeWrites++GroundWrites++Cooldowns++yonder_quarry_pg:changes(Plan),Receipt},
        case yonder_pg:valid_request(Request) andalso erlang:external_size(Request) =< 131072 of
            true -> {ok,Request}; false -> {error,operation_budget}
        end
    catch
        throw:Reason -> {error,Reason};
        error:_ -> {error,invalid_economy_state}
    end.

cooldowns([],_) -> [];
cooldowns(Changes,#{cooldowns:=Cached}) ->
    case length(Changes) =< 64 of true -> ok; false -> throw(operation_budget) end,
    [begin
        Revision = case maps:find(XY,Cached) of
            {ok,absent} when Old =:= none -> 0;
            {ok,#{revision:=R,until_ms:=Old}} -> R;
            error -> throw({cooldown_cache_miss,XY});
            _ -> throw(cooldown_cache_conflict)
        end,
        {cooldown,forage,X,Y,Revision,New}
    end || {{X,Y}=XY,Old,New}<-Changes].

inventory(P) ->
    Items = maps:get(inventory,P), Map = maps:from_list([{maps:get(id,I),I} || I<-Items]),
    true = map_size(Map) =:= length(Items), Map.

trees(Changes,Rows) ->
    case length(Changes) =< 64 of true -> ok; false -> throw(operation_budget) end,
    lists:unzip([begin
        Id = maps:get(id,Old), R = row(Id,Rows),
        true = maps:get(kind,R) =:= tree,
        true = maps:get(container_id,R,null) =:= null,
        true = maps:get(payload,R) =:= term_to_binary(Old,[deterministic]),
        Write = case New of
            gone -> {delete,Id};
            _ ->
                true = maps:get(id,New) =:= Id,
                true = maps:with([tile_x,tile_y],Old) =:= maps:with([tile_x,tile_y],New),
                {put,R#{payload=>term_to_binary(New,[deterministic])}}
        end,
        {lock(R),Write}
    end || {Old,New}<-Changes]).

ground(#{expected_ground:=Expected,ground:=Changes},Rows,PR) ->
    case length(Changes) =< 64 andalso length(Expected) =< 64 of true -> ok; false -> throw(operation_budget) end,
    Before = maps:from_list(Expected),
    Ids = [case C of {put,I} -> maps:get(id,I); {delete,I} -> I end || C<-Changes],
    true = length(Ids) =:= length(lists:usort(Ids)),
    true = lists:sort(Ids) =:= lists:sort(maps:keys(Before)),
    true = length(Expected) =:= map_size(Before),
    lists:unzip([begin
        {Id,Next} = case Change of {put,I} -> {maps:get(id,I),I}; {delete,I} -> {I,absent} end,
        Prev = maps:get(Id,Before),
        leaf(Prev), leaf(Next),
        {Lock,Write} = item_change(Id,Prev,Next,null,PR,Rows),
        Located = case Write of
            {delete,_} -> Write;
            {put,R} ->
                X = maps:get(tile_x,Next), Y = maps:get(tile_y,Next),
                true = is_integer(X) andalso X >= 0 andalso is_integer(Y) andalso Y >= 0,
                Epoch = case Prev of
                    absent -> 1;
                    _ -> maps:get(owner_epoch,R) + case {maps:get(region_x,R),maps:get(region_y,R)} =:= {X div 256,Y div 256} of
                        true -> 0; false -> 1 end
                end,
                {put,R#{chunk_x=>X div 32,chunk_y=>Y div 32,region_x=>X div 256,region_y=>Y div 256,owner_epoch=>Epoch}}
        end,
        {Lock,Located}
    end || Change<-Changes]).
leaf(absent) -> ok;
leaf(Item) ->
    case yonder_lock:has_children(Item) of
        true -> throw(lifecycle_projection_required);
        false -> ok
    end.

walls([],_,_) -> {[],[]};
walls(Walls,Rows,#{width:=W,height:=H,wall_ids:=Ids}) ->
    case length(Walls) =< 64 of true -> ok; false -> throw(operation_budget) end,
    Keys = [Edge || {Edge,_,_}<-Walls], true = length(Keys) =:= length(lists:usort(Keys)),
    lists:unzip([begin
        true = yonder_map:edge_valid(Edge,W,H),
        Id = case maps:find(Edge,Ids) of {ok,I} -> I; error -> throw({wall_identity_missing,Edge}) end,
        true = yonder_identity:kind(Id) =:= wall,
        case maps:find(Id,Rows) of
            {ok,absent} -> ok;
            error -> throw({cache_miss,Id});
            _ -> throw(identity_conflict)
        end,
        {Axis,X,Y} = Edge,
        Key = iolist_to_binary(io_lib:format("wall:~s:~B:~B",[Axis,X,Y])),
        %% A boundary wall has one owner; neighbouring chunk references are
        %% supplied separately by the object-streaming layer during cutover.
        Tx = min(X,W-1), Ty = min(Y,H-1),
        Row = #{id=>Id,kind=>wall,owner_epoch=>1,container_id=>null,spatial_key=>Key,
            region_x=>Tx div 256,region_y=>Ty div 256,chunk_x=>Tx div 32,chunk_y=>Ty div 32,
            payload_version=>1,payload=>term_to_binary(#{version=>1,edge=>Edge,type=>Type,quality=>Q},[deterministic])},
        {{Id,0,0},{put,Row}}
    end || {Edge,Type,Q}<-Walls]).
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
    R = (maps:with([region_x,region_y,chunk_x,chunk_y],PR))#{
        id=>Id,kind=>item,container_id=>Actor,owner_epoch=>1,payload_version=>1,
        payload=>yonder_transfer_pg:item_payload(Next)},
    {{Id,0,0},{put,R}};
item_change(Id,Prev,Next,Actor,_,Rows) ->
    R = row(Id,Rows),
    true = maps:get(kind,R) =:= item,
    true = maps:get(container_id,R) =:= Actor,
    true = yonder_transfer_pg:item_matches(maps:get(payload,R),Prev),
    Write = case Next of
        absent -> {delete,Id};
        _ ->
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
        true = byte_size(Snapshot) =:= CW*CH*9,
        Actual = case lists:keyfind(Index,1,Overlays) of
            false -> binary:part(Snapshot,Index*9,9);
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
    true = is_integer(H) andalso H >= yonder_map:min_height() andalso H =< yonder_map:max_height(),
    true = is_integer(R) andalso R >= yonder_map:min_height() andalso R =< yonder_map:max_height(),
    Bin = <<H:32/little-signed,M:8,R:32/little-signed>>,
    true = yonder_ymap_stream:validate_snapshot(Bin), Bin.

%% Only changed container branches enter the transaction footprint. Equal
%% contents remain cold even when their root moves or its condition changes.
descendants(_,_,_,_,_,_,_,0) -> throw(container_depth_budget);
descendants(Prev,Next,Parent,PR,Rows,Locks,Writes,Depth) ->
    Old = contents(Prev), New = contents(Next),
    case Old =:= New of
        true -> {Locks,Writes};
        false ->
            %% Only changed children consume transaction rows. A full container
            %% may still need a one-item update; unchanged siblings stay cold.
            Before=maps:from_list([{maps:get(id,I),I} || I<-Old]),
            After=maps:from_list([{maps:get(id,I),I} || I<-New]),
            true = map_size(Before)=:=length(Old) andalso map_size(After)=:=length(New),
            Ids=lists:usort(maps:keys(Before)++maps:keys(After)),
            lists:foldl(fun(Id,{Ls,Ws}) ->
                A=maps:get(Id,Before,absent), B=maps:get(Id,After,absent),
                case A=:=B of
                    true -> {Ls,Ws};
                    false ->
                        case length(Ls)<64 of true->ok; false->throw(operation_budget) end,
                        {L,Write}=item_change(Id,A,B,Parent,PR,Rows),
                        descendants(A,B,Id,PR,Rows,[L|Ls],[Write|Ws],Depth-1)
                end
            end,{Locks,Writes},Ids)
    end.
contents(absent) -> [];
contents(Item) -> yonder_lock:children(Item).

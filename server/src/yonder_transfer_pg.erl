-module(yonder_transfer_pg).
-export([request/6, player_payload/1, player_snapshot_payload/1, player_matches/2, item_payload/1,item_matches/2,ordered_contents/2]).

%% Projects pure transfer plans onto independently stored entities. Rows are
%% already loaded, authorized working data; a missing ancestor is a cache miss,
%% not an invitation to query synchronously or traverse the whole inventory.
request(World,Generation,Operation,Hash,#{before:=Before,player:=After,move:={move,Id,Source,Target}}=Plan,Rows) ->
    try
        Actor = maps:get(entity_id,Before),
        PlayerRow = row(Actor,player,Rows), ItemRow = row(Id,item,Rows),
        true = not maps:get(buried,ItemRow,false),
        true = player_matches(maps:get(payload,PlayerRow),Before),
        true = maps:get(container_id,PlayerRow,null) =:= null,
        true = item_matches(maps:get(payload,ItemRow),source_item(Plan,Id,Source,Actor,Rows)),
        SourceParent = case Source of player -> Actor; ground -> null; {container,Cid} -> Cid end,
        true = maps:get(container_id,ItemRow,null) =:= SourceParent,
        Body = moved_item(Plan,Id,Target),
        TargetParent = case Target of player -> Actor; ground -> null end,
        %% Include both parent chains. Storage validates all revisions and epochs.
        Ancestors = ancestors(SourceParent,Rows,#{},64),
        Footprint = ancestors(Actor,Rows,Ancestors#{Id=>ItemRow},64),
        Expected = lists:sort([{I,maps:get(revision,R),maps:get(owner_epoch,R)} || {I,R} <- maps:to_list(Footprint)]),
        PlayerAfter = PlayerRow#{payload=>player_snapshot_payload(After)},
        ItemAfter = locate(ItemRow#{container_id=>TargetParent,payload=>item_payload(Body)},Target,Body,PlayerRow),
        Result = term_to_binary(#{version=>1,action=>transfer,item=>Id,
            player=>Actor,player_revision=>maps:get(revision,PlayerRow)+1,
            item_revision=>maps:get(revision,ItemRow)+1},[deterministic]),
        ContainerWrites = case Source of
            {container,ContainerId} ->
                ContainerAfter = case yonder_player:item_by_id(After,ContainerId) of
                    {ok,CarriedAfter} -> CarriedAfter;
                    none -> moved_item(Plan,ContainerId,ground)
                end,
                CR = row(ContainerId,item,Rows),
                [{put,CR#{payload=>item_payload(ContainerAfter)}}];
            _ -> []
        end,
        Request = {mutate,World,Actor,Operation,Generation,Hash,Expected,[{put,PlayerAfter},{put,ItemAfter}|ContainerWrites],Result},
        case yonder_pg:valid_request(Request) andalso erlang:external_size(Request) =< 131072 of
            true -> {ok,Request}; false -> {error,operation_budget}
        end
    catch
        throw:Reason -> {error,Reason};
        error:_ -> {error,invalid_transfer_state}
    end.

player_payload(Player) ->
    Inventory = maps:get(inventory,Player),
    Ids = [maps:get(id,I) || I <- Inventory],
    true = length(Ids) =:= length(lists:usort(Ids)),
    Selected = case yonder_player:activated_item(Player) of none -> none; {ok,I} -> maps:get(id,I) end,
    Body = #{version=>1,username=>maps:get(username,Player),
        equipment=>yonder_combat:equipment(Player),skills=>maps:get(skills,Player),inventory_order=>Ids,selected=>Selected,
        selected_water=>maps:get(selected_water,Player,none)},
    term_to_binary(maps:merge(Body,maps:with([life_state|yonder_strength:fields()],Player)),[deterministic]).
player_snapshot_payload(Player) ->
    Life = binary_to_term(yonder_checkpoints:payload(Player),[safe]),
    player_payload(Player#{life_state=>Life}).
player_matches(Payload,Player) ->
    %% Runtime pose/condition advances independently of the last durable
    %% snapshot. Economic contents still have to match the cached row exactly.
    try
        Body = binary_to_term(Payload,[safe]),
        Expected = binary_to_term(player_payload(Player),[safe]),
        normalize_player_payload(Body) =:= normalize_player_payload(Expected)
    catch error:_ -> false end.

normalize_player_payload(Body) ->
    %% Recovery supplies defaults for skills introduced after the original four.
    %% Use the catalogue here too, so an additive skill cannot invalidate the
    %% recovered character's first economic settlement against its stored row.
    AddedSkills=yonder_catalogue:skills()--[foraging,carpentry,digging,woodcutting],
    Skills=maps:merge(maps:from_list([{S,1.0}||S<-AddedSkills]),maps:get(skills,Body,#{})),
    (maps:merge(#{strength_trained_at=>0,strength_decay_at=>0},maps:remove(life_state,Body)))#{skills=>Skills,equipment=>maps:merge(yonder_equipment:empty(),maps:get(equipment,Body,#{})),selected_water=>maps:get(selected_water,Body,none)}.

item_payload(#{type:=flattened_dirt}=Item) -> item_payload(yonder_item:canonical_surface(Item));
item_payload(#{id:=Id,type:=Type,quality:=Quality}=Item) when is_integer(Id),is_atom(Type),is_number(Quality) ->
    _ = yonder:item_type_id(Type),
    Base = #{version=>1,item=>maps:without([id,contents,death_spawn],yonder_lock:payload(Item))},
    Body = case yonder_lock:has_children(Item) of
        true ->
            Order = [maps:get(id,I) || I<-yonder_lock:children(Item)],
            true = length(Order)=:=length(lists:usort(Order)),
            Base#{contents_order=>Order};
        false -> Base
    end,
    term_to_binary(Body,case Type of building_plan->[compressed,deterministic];_->[deterministic] end).

item_matches(Payload,Item) ->
    try
        Saved0 = binary_to_term(Payload,[safe]),
        Saved = case Saved0 of #{item:=OldItem}->Saved0#{item=>yonder_item:canonical_surface(OldItem)};_->Saved0 end,
        Current = binary_to_term(item_payload(Item),[safe]),
        case maps:is_key(contents_order,Saved) of
            true -> Saved =:= Current;
            false -> Saved =:= maps:remove(contents_order,Current)
        end
    catch error:_ -> false end.

ordered_contents(Payload,Children) ->
    case binary_to_term(Payload,[safe]) of
        #{contents_order:=Order} ->
            Index = maps:from_list([{maps:get(id,I),I} || I<-Children]),
            true = lists:sort(Order)=:=lists:sort(maps:keys(Index)),
            true = map_size(Index)=:=length(Children),
            [maps:get(Id,Index) || Id<-Order];
        _ -> Children
    end.

moved_item(#{player:=Player},Id,player) ->
    {ok,Item} = yonder_player:item_by_id(Player,Id), Item;
moved_item(#{ground:=Changes},Id,ground) ->
    [Item] = [I || {put,#{id:=Iid}=I} <- Changes,Iid =:= Id], Item.
source_item(#{before:=Player},Id,player,_,_) ->
    {ok,Item} = yonder_player:item_by_id(Player,Id), Item;
source_item(#{expected_ground:=Ground},Id,ground,_,_) ->
    {Id,Item} = lists:keyfind(Id,1,Ground), Item;
source_item(#{before:=Player,expected_ground:=Ground},Id,{container,Cid},Actor,Rows) ->
    CRow = row(Cid,item,Rows),
    true = not maps:get(buried,CRow,false),
    C = case yonder_player:item_by_id(Player,Cid) of
        {ok,Carried} -> true = maps:get(container_id,CRow) =:= Actor, Carried;
        none -> true = maps:get(container_id,CRow) =:= null,
            {Cid,Stored} = lists:keyfind(Cid,1,Ground), Stored
    end,
    true = item_matches(maps:get(payload,CRow),C),
    {ok,Item} = yonder_item:content_by_id(C,Id), Item.
row(Id,Kind,Rows) ->
    case maps:find(Id,Rows) of
        {ok,#{kind:=Kind,payload_version:=1,deleted:=false}=Row} -> Row;
        error -> throw({cache_miss,Id});
        _ -> throw(invalid_entity)
    end.
ancestors(null,_,Acc,_) -> Acc;
ancestors(_,_,_,0) -> throw(container_depth_budget);
ancestors(Id,Rows,Acc,Budget) ->
    case maps:is_key(Id,Acc) of
        true -> Acc;
        false ->
            R = case maps:find(Id,Rows) of {ok,V} -> V; error -> throw({cache_miss,Id}) end,
            ancestors(maps:get(container_id,R,null),Rows,Acc#{Id=>R},Budget-1)
    end.
locate(Row,ground,#{tile_x:=X,tile_y:=Y},_) ->
    region(Row,X div 256,Y div 256,X div 32,Y div 32);
locate(Row,player,_,Player) ->
    region(Row,maps:get(region_x,Player),maps:get(region_y,Player),maps:get(chunk_x,Player),maps:get(chunk_y,Player)).
region(Row,Rx,Ry,Cx,Cy) ->
    Epoch = maps:get(owner_epoch,Row),
    Next = case {Rx,Ry} =:= {maps:get(region_x,Row),maps:get(region_y,Row)} of true -> Epoch; false -> Epoch+1 end,
    Row#{region_x=>Rx,region_y=>Ry,chunk_x=>Cx,chunk_y=>Cy,owner_epoch=>Next}.

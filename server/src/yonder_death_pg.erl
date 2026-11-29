-module(yonder_death_pg).
-export([request/6]).

%% Reparent only the player's immediate inventory roots. Nested descendants
%% stay stored and need neither loading nor rewriting for their owner's death.
request(World,Generation,Operation,Hash,#{lifecycle:={death,CorpseId},before:=Before,player:=After}=Plan,Rows) ->
    try
        Actor = maps:get(entity_id,Before), PR = row(Actor,player,Rows),
        true = yonder_transfer_pg:player_matches(maps:get(payload,PR),Before),
        null = maps:get(container_id,PR),
        [] = maps:get(inventory,After), none = maps:get(selected,After),
        [Corpse]=[I||{put,I}<-maps:get(ground,Plan),maps:get(id,I)=:=CorpseId],
        corpse = maps:get(type,Corpse),
        true = yonder_identity:kind(CorpseId) =:= item,
        case maps:find(CorpseId,Rows) of
            {ok,absent} -> ok; error -> throw({cache_miss,CorpseId}); _ -> throw(identity_conflict)
        end,
        Items = maps:get(inventory,Before),
        case length(Items) =< 254 of true -> ok; false -> throw(operation_budget) end,
        true = [maps:get(id,I) || I<-Items] =:= [maps:get(id,I) || I<-yonder_item:contents(Corpse)],
        true = maps:is_key(life_state,After),
        Epoch = maps:get(owner_epoch,PR)+1,
        PNext = locate(PR#{owner_epoch=>Epoch,payload=>yonder_transfer_pg:player_snapshot_payload(After)},
            trunc(maps:get(x,After)),trunc(maps:get(y,After))),
        X = maps:get(tile_x,Corpse), Y = maps:get(tile_y,Corpse),
        CR = locate(#{id=>CorpseId,kind=>item,owner_epoch=>1,container_id=>case maps:get(ship_id,Corpse,0) of 0->null;Sid->Sid end,payload_version=>1,
            payload=>yonder_transfer_pg:item_payload(Corpse)},X,Y),
        {ChildLocks,ChildWrites} = lists:unzip([begin
            Id = maps:get(id,I), R = row(Id,item,Rows), Actor = maps:get(container_id,R),
            true = yonder_transfer_pg:item_matches(maps:get(payload,R),I),
            NextEpoch = maps:get(owner_epoch,R) + case {maps:get(region_x,R),maps:get(region_y,R)} =:= {X div 256,Y div 256} of
                true -> 0; false -> 1 end,
            {lock(R),{put,locate(R#{container_id=>CorpseId,owner_epoch=>NextEpoch},X,Y)}}
        end || I<-Items]),
        {ShipLocks,ShipWrites}=case maps:get(vessel_death,Plan,none) of
            none->{[],[]};
            {Old,New}->SR=row(maps:get(id,Old),item,Rows),
                true=yonder_transfer_pg:item_matches(maps:get(payload,SR),Old),
                {[lock(SR)],[{put,SR#{payload=>yonder_transfer_pg:item_payload(New)}}]} end,
        Locks = lists:sort([lock(PR),{CorpseId,0,0}|ChildLocks]++ShipLocks),
        true = length(Locks) =:= length(lists:usort([I || {I,_,_}<-Locks])),
        Result = term_to_binary(#{version=>1,action=>death,player=>Actor,corpse=>CorpseId,
            vessel=>maps:get(ship_id,Corpse,0),
            player_revision=>maps:get(revision,PR)+1,owner_epoch=>Epoch},[deterministic]),
        Request = {mutate,World,Actor,Operation,Generation,Hash,Locks,[{put,PNext},{put,CR}|ChildWrites]++ShipWrites,Result},
        case yonder_pg:valid_request(Request) andalso erlang:external_size(Request) =< 131072 of
            true -> {ok,Request}; false -> {error,operation_budget}
        end
    catch
        throw:Reason -> {error,Reason};
        error:_ -> {error,invalid_death_state}
    end.
row(Id,Kind,Rows) ->
    case maps:find(Id,Rows) of
        {ok,#{kind:=Kind,payload_version:=1,deleted:=false}=R} -> R;
        error -> throw({cache_miss,Id});
        _ -> throw(invalid_entity)
    end.
lock(#{id:=I,revision:=R,owner_epoch:=E}) -> {I,R,E}.
locate(R,X,Y) ->
    true = is_integer(X) andalso X >= 0 andalso is_integer(Y) andalso Y >= 0,
    R#{chunk_x=>X div 32,chunk_y=>Y div 32,region_x=>X div 256,region_y=>Y div 256}.

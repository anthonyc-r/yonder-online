-module(yonder_expansion_pg).
-export([request/7]).
%% Flatten both sides before projecting writes. Moving into, out of, or spilling
%% a container updates each durable identity exactly once in one transaction.
request(W,G,Op,Hash,Plan,Rows,View) ->
 try
  P=maps:get(before,Plan),After=maps:get(player,Plan),Actor=maps:get(entity_id,P),PR=row(Actor,Rows),
  true=yonder_transfer_pg:player_matches(maps:get(payload,PR),P),
  Old=forest(maps:get(inventory,P),Actor,PR,forest([I||{_,I}<-maps:get(expected_ground,Plan),is_map(I)],null,PR,#{})),
  New=forest(maps:get(inventory,After),Actor,PR,forest([I||{put,I}<-maps:get(ground,Plan)],null,PR,#{})),
  Ids=lists:usort(maps:keys(Old)++maps:keys(New)),
  Changed=[I||I<-Ids,maps:get(I,Old,absent)=/=maps:get(I,New,absent)],
  {Locks,Writes}=lists:foldl(fun(Id,{Ls,Ws})->
   Prev=maps:get(Id,Old,absent),Next=maps:get(Id,New,absent),
   R=case Prev of absent->case maps:find(Id,Rows) of {ok,absent}->(maps:with([region_x,region_y,chunk_x,chunk_y],PR))#{id=>Id,kind=>yonder_identity:kind(Id),owner_epoch=>1,payload_version=>1};_->throw(identity_conflict) end;
    {I,Parent,_}->Saved=row(Id,Rows),true=lists:member(maps:get(kind,Saved),[item,animal]),true=maps:get(container_id,Saved,null)=:=Parent,
       true=yonder_transfer_pg:item_matches(maps:get(payload,Saved),I),Saved end,
   L=case Prev of absent->{Id,0,0};_->lock(R) end,
   Write=case Next of absent->{delete,Id};{Item,Parent1,Location}->
    Located=maps:merge(R,Location),
    Key=null,
    {put,Located#{container_id=>Parent1,spatial_key=>Key,payload=>yonder_transfer_pg:item_payload(Item)}} end,
   {[L|Ls],[Write|Ws]}
  end,{[lock(PR)],[{put,PR#{payload=>yonder_transfer_pg:player_snapshot_payload(After)}}]},Changed),
  ReadLocks=[begin R=row(Id,Rows),true=yonder_transfer_pg:item_matches(maps:get(payload,R),I),lock(R) end||{Id,I}<-maps:get(read_ground,Plan,[]),not lists:member(Id,Changed)],
  Legacy=[begin
      [R]=[R0 || #{kind:=wall,payload:=Payload}=R0<-maps:values(Rows),
          maps:get(edge,binary_to_term(Payload,[safe]),none)=:=E],
      #{type:=Type,quality:=Q}=binary_to_term(maps:get(payload,R),[safe]),R
    end || {E,{Type,Q}}<-maps:get(legacy_remove,Plan,[])],
  All=lists:usort(Locks++ReadLocks++[lock(R)||R<-Legacy]),true=length(All)=:=length(lists:usort([Id||{Id,_,_}<-All])),
  Action=case maps:get(document_action,Plan,false) of true->document_binding;false->expansion end,
  Receipt=term_to_binary(#{version=>1,action=>Action,player=>Actor,player_revision=>maps:get(revision,PR)+1},[deterministic]),
  Terrain=yonder_economy_pg:terrain(maps:get(terrain,Plan,[]),View),
  Request={mutate,W,Actor,Op,G,Hash,All,[{delete,maps:get(id,R)}||R<-Legacy]++Writes++Terrain,Receipt},
  case yonder_pg:valid_request(Request) andalso erlang:external_size(Request)=<131072 of true->{ok,Request};false->{error,operation_budget} end
 catch throw:E->{error,E};error:_->{error,invalid_expansion_state} end.
row(Id,Rows) -> case maps:find(Id,Rows) of {ok,#{deleted:=false}=R}->R;_->throw({cache_miss,Id}) end.
lock(#{id:=Id,revision:=R,owner_epoch:=E}) -> {Id,R,E}.
forest(Is,Parent,Location,Acc) -> forest(Is,Parent,Location,Acc,false).
forest(Is,Parent,Location,Acc,ShipOwned) -> lists:foldl(fun(I,A)->
 Id=maps:get(id,I),case maps:is_key(Id,A) of true->throw(duplicate_identity);false->ok end,
 Pos=case {Parent,ShipOwned} of
    {null,_}->X=maps:get(tile_x,I),Y=maps:get(tile_y,I),#{chunk_x=>X div 32,chunk_y=>Y div 32,region_x=>X div 256,region_y=>Y div 256};
    {_,true}->#{};
    _->maps:with([chunk_x,chunk_y,region_x,region_y],Location)
 end,
 forest(yonder_lock:children(I),Id,Pos,A#{Id=>{I,Parent,Pos}},ShipOwned orelse maps:is_key(vessel,I))
 end,Acc,Is).

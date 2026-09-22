-module(yonder_trade_pg).
-export([request/7]).
request(W,G,Op,Hash,Plan,Rows,_)->
    try
        A=maps:get(before,Plan),AN=maps:get(player,Plan),BP=maps:get(trade_exchange,Plan),B=maps:get(before,BP),BN=maps:get(player,BP),
        Aid=maps:get(id,A),Bid=maps:get(id,B),AR=maps:get(Aid,Rows),BR=maps:get(Bid,Rows),
        true=yonder_transfer_pg:player_matches(maps:get(payload,AR),A),true=yonder_transfer_pg:player_matches(maps:get(payload,BR),B),
        Old=forest(A,AR,forest(B,BR,#{})),New=forest(AN,AR,forest(BN,BR,#{})),
        Ids=[Id||Id<-lists:usort(maps:keys(Old)++maps:keys(New)),maps:get(Id,Old,none)=/=maps:get(Id,New,none)],
        true=length(Ids)+2=<256,
        {Locks,Writes}=lists:foldl(fun(Id,{Ls,Ws})->
            Prev=maps:get(Id,Old,none),{I,Parent,Location}=maps:get(Id,New),
            R=case Prev of
                none->absent=maps:get(Id,Rows,absent),Location#{id=>Id,kind=>item,payload_version=>1,owner_epoch=>1};
                {OI,OP,_}->Saved=maps:get(Id,Rows),true=yonder_transfer_pg:item_matches(maps:get(payload,Saved),OI),true=maps:get(container_id,Saved)=:=OP,Saved end,
            Lock=case Prev of none->{Id,0,0};_->lock(R) end,
            N=(maps:merge(R,Location))#{container_id=>Parent,payload=>yonder_transfer_pg:item_payload(I)},
            {[Lock|Ls],[{put,N}|Ws]}
        end,{[lock(AR),lock(BR)],[{put,AR#{payload=>yonder_transfer_pg:player_snapshot_payload(AN)}},{put,BR#{payload=>yonder_transfer_pg:player_snapshot_payload(BN)}}]},Ids),
        Result=term_to_binary(#{action=>player_trade,players=>[Aid,Bid],trade=>maps:get(trade_id,Plan)},[deterministic]),
        Q={mutate,W,Aid,Op,G,Hash,lists:sort(Locks),Writes,Result},
        true=yonder_pg:valid_request(Q),true=erlang:external_size(Q)=<131072,{ok,Q}
    catch _:_->{error,invalid_trade_or_budget} end.
forest(P,R,Acc)->items(maps:get(inventory,P),maps:get(id,P),maps:with([region_x,region_y,chunk_x,chunk_y],R),Acc).
items(Is,Parent,Location,Acc)->lists:foldl(fun(I,A)->Id=maps:get(id,I),false=maps:is_key(Id,A),
    items(yonder_item:contents(I),Id,Location,A#{Id=>{I,Parent,Location}}) end,Acc,Is).
lock(R)->{maps:get(id,R),maps:get(revision,R),maps:get(owner_epoch,R)}.

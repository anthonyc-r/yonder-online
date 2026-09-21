-module(yonder_vessel_handoff_pg).
-export([request/6]).

%% One root plus at most 24 online passenger snapshots. Cargo, animal and loose
%% object identities remain below the root, including offline reserved places.
request(W,G,Op,Hash,#{vessel_handoff:={Old,Next,Players}}=Plan,Rows)->
    try
        Id=maps:get(id,Old),R=maps:get(Id,Rows),
        true=yonder_transfer_pg:item_matches(maps:get(payload,R),Old),
        X=maps:get(tile_x,Next),Y=maps:get(tile_y,Next),
        Root=R#{chunk_x=>X div 32,chunk_y=>Y div 32,region_x=>X div 256,region_y=>Y div 256,
            owner_epoch=>maps:get(owner_epoch,R)+1,payload=>yonder_transfer_pg:item_payload(Next)},
        Ps=maps:get(passengers,maps:get(vessel,Next)),true=length(Players)=<24,
        {PL,PW}=lists:unzip([begin
            Pid=maps:get(entity_id,P),true=maps:is_key(Pid,Ps),PR=maps:get(Pid,Rows),
            true=yonder_transfer_pg:player_matches(maps:get(payload,PR),P),
            PX=floor(maps:get(x,P)),PY=floor(maps:get(y,P)),
            {lock(PR),{put,PR#{chunk_x=>PX div 32,chunk_y=>PY div 32,region_x=>PX div 256,region_y=>PY div 256,
                payload=>yonder_transfer_pg:player_snapshot_payload(P)}}}
        end||P<-Players]),
        Actor=maps:get(entity_id,maps:get(before,Plan)),
        Q={mutate,W,Actor,Op,G,Hash,lists:sort([lock(R)|PL]),[{put,Root}|PW],
            term_to_binary(#{version=>1,action=>vessel_handoff,vessel=>Id},[deterministic])},
        true=yonder_pg:valid_request(Q),true=erlang:external_size(Q)=<131072,{ok,Q}
    catch error:_->{error,invalid_vessel_handoff} end.
lock(#{id:=Id,revision:=R,owner_epoch:=E})->{Id,R,E}.

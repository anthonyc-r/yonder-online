-module(yonder_vessel_animal_pg).
-export([settle/6]).

%% Background animal lifecycle keeps the ship root and every changed identity
%% in the same revision-checked transaction, including births and carcasses.
settle(C,W,G,R,#{id:=Id,ship_id:=Sid}=Stored,Now)->
    {I,TackRows}=yonder_animal_pg:load_tack(C,W,Stored),
    {ok,#{deleted:=false}=SR}=yonder_pg:execute(C,{get_entity,W,Sid}),
    RootBody=binary_to_term(maps:get(payload,SR),[safe]),
    #{item:=RootItem,contents_order:=Order}=RootBody,V=maps:get(vessel,RootItem),
    {ok,_,[{Due}]}=epgsql:equery(C,"SELECT due_ms FROM yonder_animals WHERE world_id=$1 AND entity_id=$2",[W,Id]),
    At=max(maps:get(last_at,maps:get(animal,I)),min(Now,Due)),
    {Advanced,Children}=yonder_animal:advance(I,At),
    Pose=maps:get(Id,maps:get(animals,V)),
    MotherPose=case Children of []->Pose;_->Pose#{reserved=>[]} end,
    {Fed,FoodLocks,FoodWrites}=ration(C,W,V,Advanced,At),
    Next=Fed#{ship_local=>MotherPose},
    {AnimalWrites,Removed,Fresh,Members0}=case yonder_animal:alive(Next) of
        true->{[{put,R#{payload=>yonder_transfer_pg:item_payload(Next)}}],[],[],(maps:get(animals,V))#{Id=>MotherPose}};
        false->{ok,[Cid]}=yonder_pg:execute(C,{allocate,item,1}),
            Carcass=(yonder_animal:carcass(I,Cid,At))#{ship_id=>Sid,ship_local=>MotherPose#{reserved=>[]},animal_owner=>maps:get(owner,maps:get(animal,I))},
            {[{delete,Id}],[Id],[Carcass],(maps:remove(Id,maps:get(animals,V)))#{Cid=>MotherPose#{reserved=>[]}}}
    end,
    Reserved=maps:get(reserved,Pose,[]),
    Root=RootItem#{id=>Sid},
    Babies=[begin
        B=(yonder_vessel_animals:berth(Root,Slot,maps:get(id,Child)))#{reserved=>[]},
        Child#{ship_id=>Sid,ship_local=>B}
    end||{Child,Slot}<-lists:zip(Children,lists:sublist(Reserved,length(Children)))],
    true=length(Babies)=:=length(Children),
    NewItems=Fresh++Babies,
    %% A dead horse's fittings become recoverable loose deck items. Death
    %% slots, like a passenger's corpse, cannot be blocked by a full deck.
    Tack=case yonder_animal:alive(Next) of true->[];false->maps:values(maps:get(horse_tack,I,#{})) end,
    Loose=maps:get(loose,V,#{}),Used=[maps:get(slot,B)||B<-maps:values(Loose),maps:get(death,B,false)],
    Slots=lists:seq(0,length(Used)+length(Tack))--Used,
    Dropped=[(yonder_item:pause_decay(T,At))#{ship_id=>Sid,ship_local=>MotherPose#{slot=>Slot,death=>true}}
        ||{T,Slot}<-lists:zip(Tack,lists:sublist(Slots,length(Tack)))],
    Members=lists:foldl(fun(B,A)->A#{maps:get(id,B)=>maps:get(ship_local,B)} end,Members0,Babies),
    NewOrder=(Order--Removed)++[maps:get(id,B)||B<-NewItems++Dropped],
    UnbornLoss=case not yonder_animal:alive(Next) andalso Children=:=[] of
        true->case maps:get(pregnancy,maps:get(animal,I)) of none->0.0;#{child:=Baby}->yonder_item:weight(Baby) end;
        false->0.0 end,
    TackKg=lists:sum([yonder_item:weight(T)||T<-Tack]),
    V1=V#{animals=>Members,animal_kg=>max(0.0,maps:get(animal_kg,V,0.0)-UnbornLoss-TackKg),
          loose=>lists:foldl(fun(T,L)->L#{maps:get(id,T)=>maps:get(ship_local,T)} end,Loose,Dropped),
          cargo_kg=>max(0.0,maps:get(cargo_kg,V,0.0)-case FoodWrites of []->0.0;_->0.2 end+TackKg)},
    Updated=RootBody#{item=>RootItem#{vessel=>V1},contents_order=>NewOrder},
    Locks=lists:ukeysort(1,[yonder_animal_pg:lock(SR),yonder_animal_pg:lock(R)|FoodLocks]++[{maps:get(id,B),0,0}||B<-NewItems]++
        [yonder_animal_pg:lock(maps:get(maps:get(id,T),TackRows))||T<-Dropped]),
    Writes=AnimalWrites++[{put,(yonder_animal_pg:row(B))#{container_id=>Sid}}||B<-NewItems]++FoodWrites++
        [{put,(maps:get(maps:get(id,T),TackRows))#{container_id=>Sid,payload=>yonder_transfer_pg:item_payload(T)}}||T<-Dropped]++
        [{put,SR#{payload=>term_to_binary(Updated,[deterministic])}}],
    Resources=yonder_pg:animal_apply(C,W,G,Locks,Writes),
    case yonder_animal:alive(Next) of
        true->{ok,_}=epgsql:equery(C,"UPDATE yonder_animals SET wake_ms=NULL,due_ms=$3 WHERE world_id=$1 AND entity_id=$2",[W,Id,yonder_animal:next_due(Next)]);
        false->ok end,
    Resources.

ration(C,W,V,#{animal:=A}=I,At)->
    case yonder_animal:alive(I) andalso maps:get(fed_until,A)=<At andalso maps:get(feed,V,0)>0 of
        false->{I,[],[]};
        true->{ok,FR}=yonder_pg:execute(C,{get_entity,W,maps:get(feed,V)}),
            #{item:=F}=binary_to_term(maps:get(payload,FR),[safe]),
            yonder_animal_pg:ration_contents(C,W,I,At,FR,F#{id=>maps:get(id,FR)})
    end.

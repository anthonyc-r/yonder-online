-module(yonder_vessel_animals).
-export([candidate/3,load/4,unload/4,project/1,adapt/2,berth/3,refresh/1]).

candidate(W,P,A)->
    Candidates=[I||#{vessel:=V}=I<-maps:values(maps:get(items,W,#{})),
        maps:get(launched,V),yonder_lock:allowed(P,I),abs(maps:get(speed,V))<0.05,
        maps:get(animals,yonder_vessel:spec(maps:get(type,I)))>0,
        yonder_vessel_actions:in_reach(P,I),yonder_vessel_actions:in_reach(#{x=>maps:get(tile_x,A)+maps:get(ox,A),y=>maps:get(tile_y,A)+maps:get(oy,A)},I)],
    case lists:sort([{distance(P,I),maps:get(id,I),I}||I<-Candidates]) of [{_,_,I}|_]->I;_->none end.
distance(P,#{vessel:=V})->abs(maps:get(x,P)*4-maps:get(x,V))+abs(maps:get(y,P)*4-maps:get(y,V)).
load(W,P,A,Now)->
    owned(P,A),ensure(maps:get(ship_id,A,0)=:=0,<<"This animal is already aboard">>),
    ensure(maps:get(rider,maps:get(animal,A),0)=:=0,<<"Dismount before loading the horse">>),
    I=candidate(W,P,A),ensure(I=/=none,<<"Bring the animal beside a stopped transport ship">>),
    ensure(yonder_lock:allowed(P,I),<<"You need a matching key">>),
    ensure(yonder_vessel_actions:landing(W,I)=/=none,<<"A safe shore landing is required">>),
    ensure(yonder_animal:next_due(A)>Now,<<"Animal lifecycle is settling; try shortly">>),
    {Settled,[]}=yonder_animal:advance(A,Now),V=maps:get(vessel,I),Spec=yonder_vessel:spec(maps:get(type,I)),
    Members=maps:get(animals,V),Used=lists:append([[maps:get(slot,B)]++maps:get(reserved,B,[])||B<-maps:values(Members)]),
    Free=lists:seq(0,maps:get(animals,Spec)-1)--Used,
    Child=case maps:get(pregnancy,maps:get(animal,Settled)) of none->[];#{child:=Baby}->[Baby] end,
    ensure(length(Free)>=1+length(Child),<<"No animal berths available, including the unborn offspring">>),
    Weight=yonder_item:weight(Settled)+lists:sum([yonder_item:weight(Baby)||Baby<-Child]),
    ensure(yonder_vessel:cargo_weight(I)+Weight=<maps:get(kg,Spec),<<"Animal weight exceeds ship capacity">>),
    [Slot|Rest]=Free,Pose=(berth(I,Slot,maps:get(id,A)))#{reserved=>lists:sublist(Rest,length(Child))},
    SA=maps:without([leader,lead_rope,rider,handler_seen_at,route],maps:get(animal,Settled)),
    Until=case maps:get(grazing,SA,false) of
        true->max(maps:get(fed_until,SA),Now+round(yonder_animal:cfg(fullness_ms)*yonder_animal:food_multiplier(Settled)*yonder_grazing:supply(Settled)));
        false->maps:get(fed_until,SA) end,
    Attached=Settled#{ship_id=>maps:get(id,I),ship_local=>Pose,animal=>SA#{grazing=>false,feeder=>maps:get(feed,V,0),fed_until=>Until,command=>stay}},
    Next=refresh(I#{contents=>yonder_item:contents(I)++[Attached],vessel=>V#{animals=>Members#{maps:get(id,A)=>Pose}}}),
    After=case maps:get(animal,maps:get(animal_lead,P,#{}),0)=:=maps:get(id,A) of
        true->P#{animal_lead=>#{}};false->P end,
    Plan=yonder_vessel_cargo:plan(W,P,After,I,Next),
    Plan#{animal_handling=>true,expected_ground=>maps:get(expected_ground,Plan)++[{maps:get(id,A),A}],ground=>maps:get(ground,Plan)++[{delete,maps:get(id,A)}],events=>[{remove,A}|maps:get(events,Plan)]}.
unload(W,P,A,Now)->
    owned(P,A),Id=maps:get(ship_id,A,0),ensure(Id>0,<<"The animal is not aboard">>),
    I=maps:get(Id,maps:get(items,W)),V=maps:get(vessel,I),
    ensure(yonder_lock:allowed(P,I),<<"You need a matching key">>),
    ensure(yonder_vessel_actions:in_reach(P,I),<<"Too far from the ship">>),
    ensure(abs(maps:get(speed,V))<0.05,<<"Stop before unloading animals">>),
    Landing=yonder_vessel_actions:landing(W,I),ensure(Landing=/=none,<<"A safe shore landing is required">>),
    ensure(not maps:is_key(animal,A) orelse yonder_animal:next_due(A)>Now,<<"Animal lifecycle is settling; try shortly">>),
    {X,Y}=Landing,Aid=maps:get(id,A),
    Out=yonder_animal:locate(maps:without([ship_id,ship_local],A),{X/4,Y/4}),
    Next=refresh(I#{contents=>[C||C<-yonder_item:contents(I),maps:get(id,C)=/=Aid],vessel=>V#{animals=>maps:remove(Aid,maps:get(animals,V))}}),
    Plan=yonder_vessel_cargo:plan(W,P,P,I,Next),
    Plan#{ground=>maps:get(ground,Plan)++[{put,Out}],events=>maps:get(events,Plan)++[{spawn,Out}]}.
berth(#{type:=T},Slot,_Id)->
    Spec=yonder_vessel:spec(T),#{slot=>Slot,x=>case Slot rem 2 of 0->-maps:get(beam,Spec)*0.27;_->maps:get(beam,Spec)*0.27 end,
        y=>-1.0+(Slot div 2)*1.4,z=>maps:get(deck,Spec)}.
refresh(#{vessel:=V}=I)->
    Animals=[A||A<-yonder_item:contents(I),maps:is_key(maps:get(id,A),maps:get(animals,V))],
    Kg=lists:sum([yonder_item:weight(A)+case maps:get(pregnancy,maps:get(animal,A,#{}),none) of none->0;#{child:=C}->yonder_item:weight(C) end||A<-Animals]),
    I#{vessel=>V#{animal_kg=>Kg}}.
project(Items)->
    maps:fold(fun(_,I,Acc)->case I of
        #{vessel:=_}->lists:foldl(fun(A,A0)->case maps:get(ship_local,A,none) of
            #{x:=LX,y:=LY,z:=LZ}->{X,Y}=yonder_vessel:local_to_world(I,LX,LY),
                A0#{maps:get(id,A)=>A#{tile_x=>floor(X/4),tile_y=>floor(Y/4),ox=>X/4-floor(X/4),oy=>Y/4-floor(Y/4),floor_z=>yonder_vessel:base_z(I)+LZ}};
            _->A0 end end,Acc,yonder_item:contents(I));
        _->Acc end end,Items,Items).
%% Manual feeding/naming uses the normal animal rules, but persists beneath its root.
adapt(W,#{expected_ground:=[{Aid,#{ship_id:=Sid}}],ground:=[{put,New}]}=Plan) when Sid>0->
    I=maps:get(Sid,maps:get(items,W)),
    Next=refresh(I#{contents=>[case maps:get(id,C)=:=Aid of true->New;false->C end||C<-yonder_item:contents(I)]}),
    Base=yonder_vessel_cargo:plan(W,maps:get(before,Plan),maps:get(player,Plan),I,Next),
    Base#{messages=>maps:get(messages,Plan)};
adapt(_,Plan)->Plan.
owned(P,#{animal_owner:=Owner})->ensure(Owner=:=maps:get(entity_id,P),<<"Only the owner can unload the carcass">>);
owned(P,#{animal:=A})->ensure(maps:get(owner,A)=:=maps:get(entity_id,P),<<"Only the animal's owner can load or unload it">>);
owned(_,_) -> ensure(false,<<"No living animal there">>).
ensure(true,_)->ok;ensure(false,E)->throw({expansion,E}).

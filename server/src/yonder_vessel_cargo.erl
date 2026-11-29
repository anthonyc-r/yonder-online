-module(yonder_vessel_cargo).
-export([find/2,load/4,load/5,take/4,refresh/1,plan/5]).

find(W,Id)->
    Ships=[{I,H}||#{vessel:=_}=I<-maps:values(maps:get(items,W,#{})),
        H<-yonder_item:contents(I),yonder_item:is_container(H),maps:get(id,H)=:=Id],
    case Ships of [Pair]->{ok,Pair};_->none end.

load(W,P,I,H)->
    {ok,Selected}=case yonder_player:selected_item(P) of none->fail(<<"Select cargo first">>);X->X end,
    load(W,P,I,H,Selected).
load(W,P,I,H,Selected)->
    check(P,I),ensure(yonder_lock:allowed(P,H),<<"You need a matching container key">>),
    {ok,Fresh}=yonder_item:settle_at(H,erlang:system_time(millisecond),I),
    Current=replace(I,Fresh),
    ensure(not yonder_item:is_container(Selected),<<"Containers cannot be loaded into holds">>),
    ensure(length(yonder_item:contents(Fresh))<maps:get(hold_capacity,H),<<"This hold is full">>),
    ensure(yonder_vessel:cargo_weight(Current)+yonder_item:weight(Selected)=<maps:get(kg,yonder_vessel:spec(maps:get(type,I))),<<"The ship cannot carry that much weight">>),
    {ok,_,After}=yonder_player:take_id(P,maps:get(id,Selected)),
    Cargo=yonder_item:pause_decay(Selected,erlang:system_time(millisecond)),
    H1=Fresh#{contents=>yonder_item:contents(Fresh)++[yonder_item:strip_world(Cargo)]},
    plan(W,P,After,I,replace(I,H1)).
take(W,P,Hid,Id)->
    try
        {ok,{I,H}}=case find(W,Hid) of none->fail(<<"No such ship hold">>);Found->Found end,
        check(P,I),ensure(yonder_lock:allowed(P,H),<<"You need a matching container key">>),
        {ok,Fresh}=yonder_item:settle_at(H,erlang:system_time(millisecond),I),
        {ok,Taken,H1}=case yonder_item:take_content(Fresh,Id) of none->fail(<<"That cargo has decayed away">>);FoundItem->FoundItem end,
        ensure(not maps:get(fixed,Taken,false),<<"That fitting cannot be removed">>),
        ensure(maps:get(type,Taken)=/=water,<<"Water must stay in a container">>),
        After=yonder_player:add_item(P,yonder_item:strip_world(Taken)),
        {ok,plan(W,P,After,I,replace(I,H1))}
    catch throw:{expansion,E}->{error,E} end.
replace(I,H)->Id=maps:get(id,H),refresh(I#{contents=>[case maps:get(id,Q)=:=Id of true->H;false->Q end||Q<-yonder_item:contents(I)]}).
refresh(#{vessel:=V}=I)->
    Kg=lists:sum([yonder_item:weight(C)||H<-yonder_item:contents(I),lists:member(maps:get(type,H),[ship_hold,animal_feeder]),C<-yonder_item:contents(H)]),
    DeckKg=lists:sum([yonder_item:weight(C)||C<-yonder_item:contents(I),maps:is_key(maps:get(id,C),maps:get(loose,V,#{}))]),
    V1=case yonder_vessel_deck:heat_due(I) of 0->maps:remove(heat_due,V);Due->V#{heat_due=>Due} end,
    I#{vessel=>V1#{cargo_kg=>Kg+DeckKg}}.
plan(W,P,After,I,N)->
    Id=maps:get(id,I),Old=maps:get(Id,maps:get(stored_items,W,maps:get(items,W)),I),
    (yonder_economy:plan(P,After,[{inventory,After}]))#{expansion=>true,vessel_action=>true,
        expected_ground=>[{Id,Old}],ground=>[{put,N}],
        events=>[{spawn,N}]++[{container,maps:get(id,H),H}||H<-yonder_item:contents(N)]}.
check(P,#{vessel:=V}=I)->
    ensure(yonder_lock:allowed(P,I),<<"You need a matching key">>),
    ensure(maps:get(launched,V),<<"Finish the ship before using its holds">>),
    ensure(yonder_vessel_actions:in_reach(P,I),<<"Too far from the ship">>).
ensure(true,_)->ok;ensure(false,E)->fail(E).
fail(E)->throw({expansion,E}).

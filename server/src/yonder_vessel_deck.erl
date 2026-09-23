-module(yonder_vessel_deck).
-export([drop/3,take/4,death/3]).

drop(W,P,Item)->
    try
        I=maps:get(maps:get(ship_id,P),maps:get(items,W)),V=maps:get(vessel,I),
        ensure(yonder_lock:allowed(P,I),<<"You need a matching key">>),
        Loose=maps:get(loose,V,#{}),
        Used=[maps:get(slot,A)||A<-maps:values(Loose),not maps:get(death,A,false)],
        ensure(length(Used)<60,<<"The deck already has 60 loose objects">>),
        ensure(yonder_vessel:cargo_weight(I)+yonder_item:weight(Item)=<maps:get(kg,yonder_vessel:spec(maps:get(type,I))),<<"The ship cannot carry that much weight">>),
        Slot=hd(lists:seq(0,59)--Used),Pose=(maps:get(ship_local,P))#{slot=>Slot,death=>false},
        A=(yonder_item:strip_world(Item))#{ship_id=>maps:get(id,I),ship_local=>Pose},
        {ok,_,After}=yonder_player:take_id(P,maps:get(id,Item)),
        Next=yonder_vessel_cargo:refresh(I#{vessel=>V#{loose=>Loose#{maps:get(id,A)=>Pose}},contents=>yonder_item:contents(I)++[A]}),
        {ok,yonder_vessel_cargo:plan(W,P,After,I,Next)}
    catch throw:{expansion,E}->{error,E} end.
take(W,P,I,Id)->
    try
        ensure(yonder_lock:allowed(P,I),<<"You need a matching key">>),
        ensure(yonder_vessel_actions:in_reach(P,I),<<"Too far from the ship">>),
        V=maps:get(vessel,I),Loose=maps:get(loose,V,#{}),
        ensure(maps:is_key(Id,Loose),<<"Use Unload animal for an occupied animal berth">>),
        {ok,Item}=yonder_item:content_by_id(I,Id),
        ensure(maps:get(type,Item)=/=water,<<"Water must stay in a container">>),
        Taken=maps:without([ship_id,ship_local],yonder_item:strip_world(Item)),
        After=yonder_player:add_item(P,Taken),
        Next=yonder_vessel_cargo:refresh(I#{vessel=>V#{loose=>maps:remove(Id,Loose)},contents=>[C||C<-yonder_item:contents(I),maps:get(id,C)=/=Id]}),
        {ok,yonder_vessel_cargo:plan(W,P,After,I,Next)}
    catch throw:{expansion,E}->{error,E} end.
death(W,P,{Plan,After,Corpse})->
    case maps:get(ship_id,P,0) of
        0->{Plan,After,Corpse};
        Sid->I=maps:get(Sid,maps:get(items,W)),V=maps:get(vessel,I),Pid=maps:get(id,P),
            Loose=maps:get(loose,V,#{}),Used=[maps:get(slot,A)||A<-maps:values(Loose),maps:get(death,A,false)],
            %% Death has its own admission class, independent of voluntary drops.
            Slot=hd(lists:seq(0,length(Used))--Used),Pose=(maps:get(ship_local,P))#{slot=>Slot,death=>true},
            Attached=Corpse#{ship_id=>Sid,ship_local=>Pose},
            V0=V#{passengers=>maps:remove(Pid,maps:get(passengers,V)),loose=>Loose#{maps:get(id,Corpse)=>Pose}},
            V1=case maps:get(helm,V)=:=Pid of true->V0#{helm=>0,anchored=>true,speed=>0.0};false->V0 end,
            Next=yonder_vessel_cargo:refresh(I#{vessel=>V1,contents=>yonder_item:contents(I)++[Attached]}),
            Old=maps:get(Sid,maps:get(stored_items,W,maps:get(items,W)),I),
            {Plan#{vessel_death=>{Old,Next},ground=>[{put,Attached},{put,Next}],
                expected_ground=>maps:get(expected_ground,Plan)++[{Sid,Old}]},After,Attached}
    end.
ensure(true,_)->ok;ensure(false,E)->throw({expansion,E}).

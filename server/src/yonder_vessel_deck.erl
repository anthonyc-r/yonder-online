-module(yonder_vessel_deck).
-export([drop/3,place/3,take/4,death/3,resolve/3,actions/3,plan/7,examine/3,describe/4,render_entries/2,heat_due/1,heat_sources/1]).

drop(W,P,Item)->
    case place(W,P,Item) of
        {error,_}=Error->Error;
        {ok,I,Next}->{ok,_,After}=yonder_player:take_id(P,maps:get(id,Item)),
            {ok,yonder_vessel_cargo:plan(W,P,After,I,Next)}
    end.
%% Shared by ordinary drops and crafting a fire directly onto the deck.
place(W,P,Item)->
    try
        I=maps:get(maps:get(ship_id,P),maps:get(items,W)),V=maps:get(vessel,I),
        ensure(yonder_lock:allowed(P,I),<<"You need a matching key">>),
        Loose=maps:get(loose,V,#{}),
        Used=[maps:get(slot,A)||A<-maps:values(Loose),not maps:get(death,A,false)],
        ensure(length(Used)<60,<<"The deck already has 60 loose objects">>),
        ensure(yonder_vessel:cargo_weight(I)+yonder_item:weight(Item)=<maps:get(kg,yonder_vessel:spec(maps:get(type,I))),<<"The ship cannot carry that much weight">>),
        Slot=hd(lists:seq(0,59)--Used),Local=maps:get(ship_local,P),
        Angle=maps:get(yaw,P,0.0)-maps:get(yaw,V),
        {X,Y}=lists:foldl(fun(_,{LX,LY})->yonder_vessel:deck_move(I,LX,LY,
            LX+math:sin(Angle)*0.4,LY+math:cos(Angle)*0.4) end,
            {maps:get(x,Local),maps:get(y,Local)},lists:seq(1,3)),
        {ok,Z}=yonder_vessel:deck_height(I,X,Y),
        Pose=Local#{x=>X,y=>Y,z=>Z,slot=>Slot,death=>false},
        Fresh=yonder_item:pause_decay(Item,erlang:system_time(millisecond)),
        A=(yonder_item:strip_world(Fresh))#{ship_id=>maps:get(id,I),ship_local=>Pose},
        Next=yonder_vessel_cargo:refresh(I#{vessel=>V#{loose=>Loose#{maps:get(id,A)=>Pose}},contents=>yonder_item:contents(I)++[A]}),
        {ok,I,Next}
    catch throw:{expansion,E}->{error,E} end.

%% A visible child carries the parent and child identities. Resolve it afresh
%% on query and completion, so movement, pickup and locks remain authoritative.
resolve(W,P,{deck_item,Sid,Id})->
    try
        I=maps:get(Sid,maps:get(items,W,#{}),none),
        ensure(is_map(I) andalso maps:is_key(vessel,I),<<"That ship is no longer here">>),
        ensure(yonder_lock:allowed(P,I),<<"You need a matching key">>),
        ensure(yonder_vessel_actions:in_reach(P,I),<<"Too far from the ship">>),
        C=case [Q||Q<-yonder_item:contents(I),maps:get(id,Q)=:=Id,maps:is_key(ship_local,Q)] of
            [Found]->Found;_->throw({expansion,<<"That deck item has moved">>}) end,
        A=maps:get(ship_local,C),{X,Y}=yonder_vessel:local_to_world(I,maps:get(x,A),maps:get(y,A)),
        M=yonder_map:tile_metres(),
        Placed=C#{tile_x=>floor(X/M),tile_y=>floor(Y/M),ox=>X/M-floor(X/M),oy=>Y/M-floor(Y/M),
            mine_cell=>0,floor_z=>yonder_vessel:base_z(I)+maps:get(z,A)},
        ensure(yonder_context:item_in_reach(W,P,Placed),<<"Move closer to the deck item">>),
        {ok,I,Placed,W#{items=>(maps:get(items,W))#{Id=>Placed}}}
    catch throw:{expansion,E}->{error,E} end.
actions(W,P,T)->case resolve(W,P,T) of
    {ok,I,C,View}->Id=maps:get(id,C),
        Take=case maps:is_key(Id,maps:get(loose,maps:get(vessel,I),#{})) of true->[{5,<<"Take">>}];false->[] end,
        Open=case yonder_item:is_container(C) of true->[{6,<<"Open">>}];false->[] end,
        [{1,<<"Examine">>}]++Take++Open++
            [{A,L}||{A,L}<-yonder_expansion:actions(View,P,{item,Id}),lists:member(A,[402,403,1944])];
    _->[] end.
plan(W,P,A,T,Now,Alloc,Roll)->
    case resolve(W,P,T) of
        {error,_}=Error->Error;
        {ok,I,C,View}->
            Id=maps:get(id,C),
            case lists:keymember(A,1,actions(W,P,T)) andalso lists:member(A,[402,403,1944]) of
                false->{error,<<"That deck action is not available">>};
                true->case yonder_expansion:plan(View,P,A,{item,Id},Now,Alloc,Roll) of
                    {error,_}=Error->Error;
                    {ok,ChildPlan}->
                        [{put,Changed}]=maps:get(ground,ChildPlan),
                        Next=yonder_vessel_cargo:refresh(I#{contents=>[case maps:get(id,Q)=:=Id of
                            true->yonder_item:strip_world(Changed);false->Q end||Q<-yonder_item:contents(I)]}),
                        ParentPlan=yonder_vessel_cargo:plan(W,P,maps:get(player,ChildPlan),I,Next),
                        {ok,ParentPlan#{messages=>maps:get(messages,ChildPlan),read_ground=>[],now=>Now}}
                end
            end
    end.
examine(W,P,T)->case resolve(W,P,T) of
    {ok,_,C,View}->yonder_context:examine(View,P,{item,maps:get(id,C)});
    {error,E}->E end.
describe(W,P,T,Now)->case resolve(W,P,T) of
    {ok,_,C,View}->yonder_expansion:describe(View,P,{item,maps:get(id,C)},Now);
    _-><<>> end.
render_entries(#{vessel:=V}=I,Now)->
    [begin A=maps:get(ship_local,C),{X,Y}=yonder_vessel:local_to_world(I,maps:get(x,A),maps:get(y,A)),
        Part={maps:get(type,C),X-maps:get(x,V),maps:get(z,A),Y-maps:get(y,V),1.0,1.0,1.0,maps:get(yaw,V),1.0,1.0,1.0},
        {Part,maps:get(id,C),yonder_mining:light_ms(C,Now)}
    end||C<-yonder_item:contents(I),maps:is_key(ship_local,C)];
render_entries(_,_) -> [].

%% Only direct deck fires radiate into the world; closed cargo holds are not
%% recursively searched. Use the live ship transform supplied by the caller.
heat_sources(#{vessel:=_}=I)->
    M=yonder_map:tile_metres(),
    [begin A=maps:get(ship_local,C),{X,Y}=yonder_vessel:local_to_world(I,maps:get(x,A),maps:get(y,A)),
        C#{tile_x=>floor(X/M),tile_y=>floor(Y/M),ox=>X/M-floor(X/M),oy=>Y/M-floor(Y/M),mine_cell=>0}
    end||C<-yonder_item:contents(I),maps:is_key(ship_local,C),
        lists:member(maps:get(type,C),[campfire,furnace,brick_oven,stone_hearth])];
heat_sources(_)->[].

%% Ship payloads keep this deadline in the root so the normal lifecycle job
%% can find burning or cooling deck objects without loading every child row.
heat_due(I)->
    Due=[maps:get(thermal_tick,C,maps:get(heat_tick,C,yonder_item:last_decay_ms(C)))+30000
        ||C<-yonder_item:contents(I),maps:is_key(ship_local,C),
          maps:get(lit,C,false) orelse maps:get(temperature,C,20.0)>20.0],
    case Due of []->0;_->lists:min(Due) end.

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

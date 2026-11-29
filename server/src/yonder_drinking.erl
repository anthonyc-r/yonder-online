-module(yonder_drinking).
-export([actions/3,start/4,step/5,container_id/2]).

%% Ordinary vessels keep their existing ownership path. A running drink pins
%% the container location and exact water row, rather than the active item.
container_id(_, {inv,Id})->Id;
container_id(_, {item,Id})->Id;
container_id(P,{contained,_})->maps:get(open_container,P,none);
container_id(_,_) -> none.

actions(W,P,T)->try
    {_,_,_}=target(W,P,T),[{1946,<<"Drink">>}]
    catch throw:{drink,_}->[] end.

start(W,P,T,Now)->try
    {Where,Old,WaterId}=target(W,P,T),C=settled(Old,Now),Water=water(C,WaterId),
    case yonder_condition:consume_plan(maps:get(condition,P),water,yonder_item:weight(Water),yonder_craft:effective_ql(Water)) of
        {error,_}=Error->Error;
        {ok,Cons,Ms}->{ok,water,Cons#{well_revision=>yonder_well:revision(C),vessel_source=>#{container=>maps:get(id,C),
            location=>location(Where,Old),type=>maps:get(type,C),water=>WaterId}},Ms}
    end
    catch throw:{drink,E}->{error,E} end.

step(W,P,#{vessel_source:=#{container:=Cid,location:=Location,type:=Type,water:=WaterId}}=Cons,Dt,Now)->try
    {Where,Old}=source(W,P,Cid),
    ensure(location(Where,Old)=:=Location andalso maps:get(type,Old)=:=Type,<<"That vessel has moved or changed">>),
    C=settled(Old,Now),ensure(maps:get(type,C)=:=Type,<<"That vessel has decayed">>),Water=water(C,WaterId),
    %% Natural refill may add water between sips. Other users' withdrawals or
    %% pours still invalidate a drink, including one that empties the source.
    ensure(case Type of
        well->yonder_well:revision(C)=:=maps:get(well_revision,Cons,0);
        _->yonder_consumption:same_mass(Water,Cons)
    end,<<"That water has changed">>),
    {Condition,NextCons}=yonder_consumption:portion(maps:get(condition,P),Water,Cons,Dt),
    Next=yonder_consumption:replace_water(C,WaterId,maps:get(mass_left,NextCons)),
    Base=(yonder_economy:plan(P,P#{condition=>Condition},[]))#{expansion=>true,now=>Now},
    Plan0=yonder_water:update_source(W,Base,Where,Old,Next),
    %% The live replica may already be aged; storage compares its original row.
    Plan=case Where of
        ground->Expected=maps:get(Cid,maps:get(stored_items,W,#{}),Old),
            Plan0#{expected_ground=>[{Cid,Expected}],read_ground=>[{Cid,Expected}]};
        carried->Plan0 end,
    {ok,Plan,NextCons#{well_revision=>yonder_well:revision(C)+1}}
    catch throw:{drink,E}->{error,E} end.

target(W,P,T)->
    Cid=container_id(P,T),{Where,C}=source(W,P,Cid),
    ensure(case T of {inv,_}->Where=:=carried;{item,_}->Where=:=ground;{contained,_}->true;_->false end,
        <<"That vessel has moved or changed">>),
    ensure(drinkable(C),<<"There is no water to drink">>),
    Id=case T of
        {contained,WaterId}->_=water(C,WaterId),WaterId;
        _->case [maps:get(id,I)||#{type:=water}=I<-yonder_item:contents(C),yonder_item:weight(I)>0] of
            [First|_]->First;_->fail(<<"There is no water to drink">>) end end,
    {Where,C,Id}.
source(W,P,Cid)->case yonder_water:source(W,P,Cid) of
    {ok,Where,C} when Where=:=carried;Where=:=ground->
        ensure(maps:get(ship_id,C,0)=:=0,<<"Use a carried vessel or one placed on the ground">>),
        ensure(not yonder_trap:armed(yonder_trap:storage(C),erlang:system_time(millisecond)),<<"Open the container first">>),
        {Where,C};
    _->fail(<<"Choose a reachable, unlocked water vessel">>) end.
drinkable(C)->yonder_item:damage(C)<100 andalso yonder_fluids:capacity(C)>0 andalso yonder_fluids:type(C)=:=water.
water(C,Id)->ensure(drinkable(C),<<"There is no water to drink">>),
    case yonder_item:content_by_id(C,Id) of
        {ok,#{type:=water}=Water}->ensure(yonder_item:damage(Water)<100,<<"That water has decayed">>),Water;
        _->fail(<<"That water has changed">>) end.
settled(C,Now)->case yonder_item:advance(C,Now) of
    {ok,Next}->Next;_->fail(<<"That vessel has decayed">>) end.
location(carried,_)->carried;
location(ground,C)->{ground,maps:with([tile_x,tile_y,ox,oy,mine_cell,floor_z,ship_id],C)}.
ensure(true,_)->ok;ensure(false,E)->fail(E).
fail(E)->throw({drink,E}).

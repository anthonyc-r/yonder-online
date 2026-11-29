-module(yonder_serving).
-export([actions/3,plan/5,draw_actions/3,draw_start/3,draw_plan/6,draw/5]).

%% A carried vessel, or one activated water row inside it, fills only the
%% available space in a reachable vessel. Surface props use the parent adapter.
actions(W,P,T)->pour_actions(W,P,T)++draw_actions(W,P,T).
pour_actions(W,P,T)->try
    current(W,P,T,erlang:system_time(millisecond)),[{1947,<<"Pour water">>}]
    catch throw:{expansion,_}->[] end.

draw_actions(W,P,T)->case draw_start(W,P,T) of
    {ok,_}->[{1948,<<"Draw water">>}];{error,_}->[] end.

%% A draw pins the source's physical identity and the activated receiver,
%% while rereading finite water and available room when the timer completes.
draw_start(W,P,T)->try
    {Root,_,From,_,To}=draw_current(W,P,T,erlang:system_time(millisecond)),
    {ok,draw_signature(T,Root,From,To)}
    catch throw:{expansion,E}->{error,E} end.
draw_plan(W,P,T,Signature,Now,Alloc)->try
    {Root,_,From,_,To}=draw_current(W,P,T,Now),
    ensure(draw_signature(T,Root,From,To)=:=Signature,
        <<"The source or activated vessel moved or changed">>),
    %% Surface delegation rewrites the virtual child's mutation under the
    %% authoritative parent, preserving its latest siblings and decay spills.
    yonder_expansion:plan(W,P,1948,T,Now,Alloc,success)
    catch throw:{expansion,E}->{error,E} end.
draw_signature(T,Root,From,To)->{T,maps:get(id,Root),maps:get(type,Root),
    maps:with([tile_x,tile_y,ox,oy,mine_cell,floor_z,ship_id],Root),maps:get(yaw,Root,0.0),
    maps:get(id,From),maps:get(type,From),yonder_furniture:yaw(From),
    maps:get(id,To),maps:get(type,To)}.

draw(W,P,{item,_}=T,Now,Alloc)->try
    {_,OldFrom,From,OldTo,To}=draw_current(W,P,T,Now),
    {NextFrom,NextTo,_}=yonder_fluids:pour(From,To,water,Alloc,Now),
    Text= <<"You draw water into the activated vessel.">>,
    Base=(yonder_economy:plan(P,P,[]))#{expansion=>true,now=>Now,text=>Text},
    Receiver=yonder_water:update_source(W,Base,carried,OldTo,NextTo),
    Plan=yonder_water:update_source(W,Receiver,ground,OldFrom,NextFrom),
    Id=maps:get(id,OldFrom),Expected=maps:get(Id,maps:get(stored_items,W,#{}),OldFrom),
    {ok,Plan#{expected_ground=>[{Id,Expected}],read_ground=>[{Id,Expected}],
        messages=>[{inventory,maps:get(player,Plan)},{log,Text}]}}
    catch throw:{expansion,E}->{error,E};throw:E when is_binary(E)->{error,E} end;
draw(_,_,_,_,_)->{error,<<"Choose a placed water vessel">>}.

draw_current(W,P,{surface_item,Parent,Slot,Expected}=T,Now)->
    ensure(yonder_surface:can_examine(W,P,T),<<"That surface vessel changed or is out of reach">>),
    OldRoot=maps:get(Parent,maps:get(items,W)),Root=settled(OldRoot,Now),
    ensure(not yonder_trap:armed(yonder_trap:storage(Root),Now),<<"Open the container first">>),
    C=maps:get(Slot,maps:get(surface_items,Root,#{}),none),
    ensure(is_map(C) andalso maps:get(id,C,none)=:=Expected,<<"That surface vessel has changed">>),
    Virtual=maps:merge(yonder_item:strip_world(C),maps:with([tile_x,tile_y,ox,oy,mine_cell,floor_z],Root)),
    {_,OldFrom,From,OldTo,To}=draw_current(W#{items=>(maps:get(items,W))#{Expected=>Virtual}},P,{item,Expected},Now),
    {OldRoot,OldFrom,From,OldTo,To};
draw_current(W,P,{item,Id},Now)->
    ensure(not is_tuple(yonder_water:selection(P)),<<"Activate a carried water vessel">>),
    Receiver=case yonder_player:selected_item(P) of
        {ok,Selected}->maps:get(id,Selected);_->fail(<<"Activate a carried water vessel">>) end,
    ensure(Receiver=/=Id,<<"Choose another water vessel">>),
    OldTo=case yonder_water:source(W,P,Receiver) of
        {ok,carried,Carried}->Carried;_->fail(<<"Activate a carried water vessel">>) end,
    OldFrom=maps:get(Id,maps:get(items,W,#{}),none),
    ensure(is_map(OldFrom),<<"That vessel is no longer there">>),
    ensure(maps:get(ship_id,OldFrom,0)=:=0,<<"Take the vessel from the deck first">>),
    ensure(yonder_context:item_in_reach(W,P,OldFrom),<<"Move closer on the same floor">>),
    ensure(yonder_lock:source_allowed(W,P,OldFrom),<<"You need a matching key">>),
    [ensure(not yonder_trap:armed(yonder_trap:storage(C),Now),<<"Open the container first">>)||C<-[OldFrom,OldTo]],
    From=settled(OldFrom,Now),To=settled(OldTo,Now),
    ensure(yonder_water:capacity(To)>0,<<"Activate a carried water vessel">>),
    ensure(yonder_fluids:type(To)=:=none orelse yonder_fluids:type(To)=:=water,
        <<"Different fluids cannot be mixed">>),
    ensure(lists:all(fun(C)->maps:get(type,C)=:=water end,yonder_item:contents(To)),
        <<"Empty the activated vessel first">>),
    ensure(yonder_fluids:volume(To)<yonder_fluids:capacity(To),<<"The activated vessel is full">>),
    ensure(yonder_water:capacity(From)>0 andalso yonder_fluids:type(From)=:=water,
        <<"There is no water to draw">>),
    ensure(lists:all(fun(C)->maps:get(type,C)=:=water end,yonder_item:contents(From)),
        <<"The source contains other items">>),
    {OldFrom,OldFrom,From,OldTo,To};
draw_current(_,_,_,_)->fail(<<"Choose a placed water vessel">>).

plan(W,P,T,Now,Alloc)->try
    {OldFrom,From,Mode,OldTo,To}=current(W,P,T,Now),
    {NextFrom,NextTo}=pour(From,Mode,To,Alloc,Now),
    Text= <<"You pour water into the vessel.">>,
    Base=(yonder_economy:plan(P,P,[]))#{expansion=>true,now=>Now,text=>Text},
    Source=yonder_water:update_source(W,Base,carried,OldFrom,NextFrom),
    Plan0=yonder_water:update_source(W,Source,ground,OldTo,NextTo),
    Id=maps:get(id,OldTo),Expected=maps:get(Id,maps:get(stored_items,W,#{}),OldTo),
    {ok,Plan0#{expected_ground=>[{Id,Expected}],read_ground=>[{Id,Expected}],
        messages=>[{inventory,maps:get(player,Plan0)},{log,Text}]}}
    catch throw:{expansion,E}->{error,E};throw:E when is_binary(E)->{error,E} end.

current(W,P,{item,Id},Now)->
    {Cid,Mode}=selection(P),
    ensure(Cid=/=Id,<<"Choose another water vessel">>),
    OldFrom=case yonder_water:source(W,P,Cid) of
        {ok,carried,SourceItem}->SourceItem;_->fail(<<"Activate a carried water vessel or its water">>) end,
    OldTo=maps:get(Id,maps:get(items,W,#{}),none),
    ensure(is_map(OldTo),<<"That vessel is no longer there">>),
    ensure(maps:get(ship_id,OldTo,0)=:=0,<<"Take the vessel from the deck first">>),
    ensure(yonder_context:item_in_reach(W,P,OldTo),<<"Move closer on the same floor">>),
    ensure(yonder_lock:source_allowed(W,P,OldTo),<<"You need a matching key">>),
    [ensure(not yonder_trap:armed(yonder_trap:storage(C),Now),<<"Open the container first">>)||C<-[OldFrom,OldTo]],
    From=settled(OldFrom,Now),To=settled(OldTo,Now),
    ensure(yonder_fluids:capacity(From)>0 andalso yonder_fluids:type(From)=:=water,
        <<"Activate a carried vessel containing water">>),
    ensure(lists:all(fun(C)->maps:get(type,C)=:=water end,yonder_item:contents(From)),
        <<"The source contains other items">>),
    case Mode of
        {row,WaterId}->_=water(From,WaterId);
        vessel->ok
    end,
    ensure(yonder_fluids:capacity(To)>0,<<"Choose a water vessel">>),
    ensure(yonder_fluids:type(To)=:=none orelse yonder_fluids:type(To)=:=water,
        <<"Different fluids cannot be mixed">>),
    ensure(lists:all(fun(C)->maps:get(type,C)=:=water end,yonder_item:contents(To)),
        <<"Empty the destination container first">>),
    ensure(yonder_fluids:volume(To)<yonder_fluids:capacity(To),<<"That vessel is full">>),
    {OldFrom,From,Mode,OldTo,To};
current(_,_,_,_)->fail(<<"Choose a placed water vessel">>).

selection(P)->case yonder_water:selection(P) of
    {water,{Cid,WaterId}}->{Cid,{row,WaterId}};
    _->case yonder_player:selected_item(P) of
        {ok,C}->{maps:get(id,C),vessel};_->fail(<<"Activate a carried water vessel or its water">>) end
    end.
water(C,Id)->case yonder_item:content_by_id(C,Id) of
    {ok,#{type:=water}=Water}->ensure(yonder_fluids:volume(Water)>0,<<"That water has run out">>),Water;
    _->fail(<<"That water has changed">>) end.
pour(From,vessel,To,Alloc,Now)->
    {Next,Out,_}=yonder_fluids:pour(From,To,water,Alloc,Now),{Next,Out};
pour(From,{row,Id},To,Alloc,Now)->
    {Left,Out,_}=yonder_fluids:pour(water(From,Id),To,water,Alloc,Now),
    Kg=case Left of none->0.0;_->yonder_item:weight(Left) end,
    {yonder_consumption:replace_water(From,Id,Kg),Out}.
settled(I,Now)->case yonder_item:advance(I,Now) of
    {ok,N}->ensure(maps:get(type,N)=:=maps:get(type,I) andalso yonder_item:damage(N)<100,
        <<"That vessel has decayed">>),N;
    _->fail(<<"That vessel has decayed">>) end.
ensure(true,_)->ok;ensure(false,E)->fail(E).
fail(E)->throw({expansion,E}).

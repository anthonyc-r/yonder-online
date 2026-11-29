-module(yonder_bell).
-export([actions/3,start/3,plan/5,describe/1]).

%% One persisted stamp per bell bounds repeated use without an idle timer.
%% The announcement is a transient effect of this exact successful commit.
actions(W,P,T)->case start(W,P,T) of {ok,_}->[{1952,<<"Ring bell">>}];_->[] end.
start(W,P,T)->try
    Current=current(W,P,T,erlang:system_time(millisecond)),
    {ok,signature(T,Current)}
    catch throw:{bell,E}->{error,E} end.
plan(W,P,T,Sig,Now)->try
    Current={Where,Old,Root,Slot,Bell}=current(W,P,T,Now),
    ensure(signature(T,Current)=:=Sig,<<"The bell moved or was rung by someone else">>),
    Rung=Bell#{bell_rung_at=>Now},
    Name=bounded_name(maps:get(username,P)),Text= <<Name/binary," rings a bell.">>,
    Base=case Where of
        carried->{ok,After}=yonder_player:replace_id(P,maps:get(id,Bell),Rung),
            (yonder_economy:plan(P,After,[]))#{expansion=>true,now=>Now};
        _->Next=case Slot of none->Rung;_->Root#{surface_items=>(maps:get(surface_items,Root))#{Slot=>Rung}} end,
            Id=maps:get(id,Old),Expected=maps:get(Id,maps:get(stored_items,W,#{}),Old),
            Spilled=[at(I,Old)||I<-yonder_lock:released(Old,Next,Now,yonder_decay:claims(Old))],
            (yonder_economy:plan(P,P,[]))#{expansion=>true,now=>Now,
                expected_ground=>[{Id,Expected}],read_ground=>[{Id,Expected}],
                ground=>[{put,Next}]++[{put,I}||I<-Spilled],events=>[{spawn,Next}]++[{spawn,I}||I<-Spilled]}
    end,
    Event=#{actor=>maps:get(id,P),text=>Text,origin=>origin(W,P)},
    {ok,Base#{bell_event=>Event,text=>Text,messages=>[{inventory,maps:get(player,Base)},{log,Text},trap_alarm]}}
    catch throw:{bell,E}->{error,E} end.

signature(T,{Where,Old,_,_,Bell})->{T,Where,maps:get(type,Old),
    maps:with([tile_x,tile_y,ox,oy,mine_cell,floor_z,ship_id,yaw],Old),
    maps:get(type,Bell),yonder_furniture:yaw(Bell),maps:get(bell_rung_at,Bell,none)}.
current(W,P,T,Now)->
    ensure(not maps:get(pending_death,P,false) andalso not maps:get(awaiting_respawn,P,false) andalso
        not yonder_condition:is_dead(maps:get(condition,P,yonder_condition:new())),<<"You cannot ring the bell now">>),
    {Where,Old,Root,Slot,Bell}=resolve(W,P,T,Now),
    ensure(maps:get(type,Bell,none)=:=metal_bell andalso yonder_item:damage(Bell)<100,<<"Choose an intact metal bell">>),
    access(W,P,Bell,Now),
    Last=case maps:get(bell_rung_at,Bell,0) of Stamp when is_integer(Stamp),Stamp>=0->Stamp;_->0 end,
    ensure(Last=:=0 orelse Now-Last>=5000,<<"The bell is still ringing; wait a moment">>),
    {Where,Old,Root,Slot,Bell}.
resolve(_W,P,{inv,Id},Now)->
    Old=case yonder_player:item_by_id(P,Id) of {ok,I}->I;_->fail(<<"That bell is no longer carried">>) end,
    ensure(maps:get(type,Old,none)=:=metal_bell,<<"Choose a metal bell">>),
    Bell=settled(Old,Now,carried),{carried,Old,Bell,none,Bell};
resolve(W,P,{item,Id},Now)->
    Old=maps:get(Id,maps:get(items,W,#{}),none),ensure(is_map(Old),<<"That bell is no longer there">>),
    ensure(maps:get(type,Old,none)=:=metal_bell,<<"Choose a metal bell">>),
    ensure(yonder_context:item_in_reach(W,P,Old),<<"Move closer on the same floor">>),access(W,P,Old,Now),
    Bell=settled(Old,Now,yonder_decay:claims(Old)),{ground,Old,Bell,none,Bell};
resolve(W,P,{surface_item,Parent,Slot,Expected}=T,Now)->
    ensure(yonder_surface:can_examine(W,P,T),<<"That surface bell changed or is out of reach">>),
    Old=maps:get(Parent,maps:get(items,W)),Raw=maps:get(Slot,maps:get(surface_items,Old,#{}),none),
    ensure(is_map(Raw) andalso maps:get(id,Raw,none)=:=Expected andalso maps:get(type,Raw,none)=:=metal_bell,<<"Choose a metal bell">>),
    access(W,P,Old,Now),
    Root=settled(Old,Now,yonder_decay:claims(Old)),Bell=maps:get(Slot,maps:get(surface_items,Root,#{}),none),
    ensure(is_map(Bell) andalso maps:get(id,Bell,none)=:=Expected,<<"That surface bell has changed">>),
    {surface,Old,Root,Slot,Bell};
resolve(_,_,_,_)->fail(<<"Choose a carried or placed metal bell">>).
access(W,P,I,Now)->
    ensure(maps:get(ship_id,I,0)=:=0,<<"Take the bell from the deck first">>),
    ensure(yonder_lock:source_allowed(W,P,I),<<"You need a matching key">>),
    ensure(not yonder_trap:armed(yonder_trap:storage(I),Now),<<"Open the container first">>).
settled(I,Now,Claims)->case yonder_item:advance(I,Now,Claims) of
    {ok,N}->ensure(maps:get(type,N)=:=maps:get(type,I),<<"The item has decayed">>),N;
    _->fail(<<"The item has decayed">>) end.
at(I,Root)->maps:merge(yonder_item:strip_world(I),maps:with([tile_x,tile_y,ox,oy,mine_cell,floor_z],Root)).
origin(W,P)->#{x=>maps:get(x,P),y=>maps:get(y,P),
    z=>yonder_player:z(P,maps:get(corners,W,#{}),maps:get(width,W),maps:get(height,W)),
    mine_cell=>maps:get(mine_cell,P,0),ship_id=>maps:get(ship_id,P,0)}.
describe(#{type:=metal_bell})->" Ring bell shares a chime with nearby players. Wait five seconds between rings of the same bell.";
describe(_)->[].
bounded_name(Name)->Clean= << <<C>> || <<C>><=Name,C>=32,C=<126 >>,
    binary:part(Clean,0,min(32,byte_size(Clean))).
ensure(true,_)->ok;ensure(false,E)->fail(E).
fail(E)->throw({bell,E}).

-module(yonder_surface_container).
-export([actions/3,open/4,source/3,parent_id/2,clear/1,store/5,take/5]).

%% This binding is owner-local UI state. The container remains an owned child
%% of the furniture; every transfer writes that complete authoritative root.
clear(P)->maps:without([open_surface,open_surface_pose],P).
parent_id(#{open_container:=Cid,open_surface:={Parent,_,Cid}},Cid)->Parent;
parent_id(_,_) -> none.
actions(W,P,T)->case open(W,P,T,erlang:system_time(millisecond)) of
    {ok,_,_}->[{6,<<"Open">>}];_->[] end.
open(W,P,{surface_item,Parent,Slot,Cid}=T,Now)->try
    {_,Root,C}=current(W,P,T,Now),
    {ok,P#{open_container=>Cid,open_surface=>{Parent,Slot,Cid},
        open_surface_pose=>pose(Root,C)},C}
    catch throw:{expansion,E}->{error,E} end;
open(_,_,_,_)->{error,<<"Choose a displayed serving basket or salt cellar">>}.
source(W,P,Cid)->try
    {T,Sig}=binding(P,Cid),{Root,C}=resolve(W,P,T),
    ensure(pose(Root,C)=:=Sig,<<"That displayed container moved or changed">>),
    {ok,Root,C}
    catch throw:{expansion,_}->none end.

store(W,P,Cid,Id,Now)->transfer(W,P,Cid,Id,Now,store).
take(W,P,Cid,Id,Now)->transfer(W,P,Cid,Id,Now,take).
transfer(W,P,Cid,Id,Now,Op)->try
    {T,Sig}=binding(P,Cid),{Old,Root,C}=current(W,P,T,Now),
    ensure(pose(Root,C)=:=Sig,<<"That displayed container moved or changed">>),
    {VW,VC}=virtual(W,Root,C),
    ChildPlan=case Op of
        store->{ok,I}=case yonder_player:item_by_id(P,Id) of none->fail(<<"No such inventory item">>);Found->Found end,
            ensure(yonder_lock:children(I)=:=[],<<"Only individual items can be stored here">>),
            ensure(yonder_surface:fits_budget(Root,I),<<"Clear some items from the furniture first">>),
            result(yonder_container:store(VW,P,Cid,Id,Now));
        take->result(yonder_transfer:take_stored(VW,P,VC,Id))
    end,
    [{put,Changed}]=maps:get(ground,ChildPlan),
    {surface_item,_,Slot,_}=T,
    Next=Root#{surface_items=>(maps:get(surface_items,Root))#{Slot=>yonder_item:strip_world(Changed)}},
    After=maps:get(player,ChildPlan),RootId=maps:get(id,Old),
    Expected=maps:get(RootId,maps:get(stored_items,W,#{}),Old),
    Spilled=[at(I,Old)||I<-yonder_lock:released(Old,Next,Now,yonder_decay:claims(Old)),
        yonder_player:item_by_id(After,maps:get(id,I))=:=none],
    {ok,(yonder_economy:plan(P,After,maps:get(messages,ChildPlan)))#{expansion=>true,now=>Now,
        expected_ground=>[{RootId,Expected}],read_ground=>[{RootId,Expected}],
        ground=>[{put,Next}]++[{put,I}||I<-Spilled],
        events=>[{spawn,Next}]++[{spawn,I}||I<-Spilled]}}
    catch throw:{expansion,E}->{error,E} end.
result({ok,Plan})->Plan;result({error,E})->fail(E).

binding(#{open_container:=Cid,open_surface:={Parent,Slot,Cid},open_surface_pose:=Sig},Cid)->
    {{surface_item,Parent,Slot,Cid},Sig};
binding(_,_) -> fail(<<"Open that displayed container first">>).
pose(Root,C)->{maps:get(type,Root),maps:with([tile_x,tile_y,ox,oy,mine_cell,floor_z,ship_id,yaw],Root),maps:get(type,C)}.
current(W,P,T,Now)->
    {Old,_}=resolve(W,P,T),
    Root=case yonder_item:advance(Old,Now) of
        {ok,N}->N;_->fail(<<"The furniture has decayed">>) end,
    {_,C}=resolve(W#{items=>(maps:get(items,W))#{maps:get(id,Root)=>Root}},P,T),
    {Old,Root,C}.
resolve(W,P,{surface_item,Parent,Slot,Cid}=T)->
    ensure(not maps:get(pending_death,P,false) andalso not maps:get(awaiting_respawn,P,false) andalso
        not yonder_condition:is_dead(maps:get(condition,P,yonder_condition:new())),<<"You cannot use that container now">>),
    ensure(yonder_surface:can_examine(W,P,T),<<"That surface container changed or is out of reach">>),
    Root=maps:get(Parent,maps:get(items,W)),C=maps:get(Slot,maps:get(surface_items,Root)),
    ensure(maps:get(id,C)=:=Cid andalso lists:member(maps:get(type,C),[reed_table_basket,clay_salt_cellar]),
        <<"Choose a displayed serving basket or salt cellar">>),
    lists:foreach(fun(I)->
        ensure(yonder_item:damage(I)<100,<<"The item has decayed">>),
        ensure(maps:get(ship_id,I,0)=:=0,<<"Take the container off the ship first">>),
        ensure(yonder_lock:source_allowed(W,P,I),<<"You need a matching key">>),
        ensure(not yonder_trap:armed(yonder_trap:storage(I),erlang:system_time(millisecond)),<<"Open the container first">>)
    end,[Root,C]),
    ensure(lists:all(fun(I)->yonder_lock:children(I)=:=[] end,yonder_item:contents(C)),
        <<"Remove nested items before opening this container">>),
    {Root,C};
resolve(_,_,_)->fail(<<"Choose a displayed serving basket or salt cellar">>).
virtual(W,Root,C)->V=at(C,Root),{W#{items=>(maps:get(items,W))#{maps:get(id,V)=>V}},V}.
at(I,Root)->maps:merge(yonder_item:strip_world(I),maps:with([tile_x,tile_y,ox,oy,mine_cell,floor_z],Root)).
ensure(true,_)->ok;ensure(false,E)->fail(E).
fail(E)->throw({expansion,E}).

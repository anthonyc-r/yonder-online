-module(yonder_vase).
-export([actions/3,start/4,plan/6,plan/5,displayable/1,render/2,describe/1]).

%% Flowers remain a single owned bouquet, not a colour copy or a new item.
actions(W,P,T)->[{A,yonder_expansion:label(A)}||A<-[1949,1950],
    case start(W,P,A,T) of {ok,_}->true;_->false end].
start(W,P,A,T)->try
    {_,Root,_,Vase,Flowers}=current(W,P,A,T,erlang:system_time(millisecond)),
    {ok,signature(T,Root,Vase,Flowers)}
    catch throw:{expansion,E}->{error,E} end.
plan(W,P,A,T,Signature,Now)->try
    Current={_,Root,_,Vase,Flowers}=current(W,P,A,T,Now),
    ensure(signature(T,Root,Vase,Flowers)=:=Signature,<<"The vase or bouquet moved or changed">>),
    {ok,change(W,P,A,Current,Now)}
    catch throw:{expansion,E}->{error,E} end.
plan(W,P,A,T,Now)->try {ok,change(W,P,A,current(W,P,A,T,Now),Now)}
    catch throw:{expansion,E}->{error,E} end.

signature(T,Root,Vase,Flowers)->{T,maps:get(id,Root),maps:get(type,Root),
    maps:with([tile_x,tile_y,ox,oy,mine_cell,floor_z,ship_id],Root),maps:get(yaw,Root,0.0),
    maps:get(id,Vase),maps:get(type,Vase),yonder_furniture:yaw(Vase),
    maps:get(id,Flowers),maps:get(type,Flowers)}.

current(W,P,A,T,Now)->
    {Old,Root,Slot,Vase}=resolve(W,P,T,Now),
    Flowers=case A of
        1949->ensure(maps:get(vase_flowers,Vase,none)=:=none,<<"The vase already holds flowers">>),
            ensure(not is_tuple(yonder_water:selection(P)),<<"Activate a bouquet">>),
            Selected=case yonder_player:selected_item(P) of {ok,I}->I;_->fail(<<"Activate a bouquet">>) end,
            Fresh=settled(Selected,Now,carried),ensure(bouquet(Fresh),<<"Activate a childless bouquet">>),
            ensure(yonder_surface:fits_budget(Root,Fresh),<<"Clear some items from the furniture first">>),Fresh;
        1950->Attached=maps:get(vase_flowers,Vase,none),
            ensure(bouquet(Attached),<<"There are no flowers in this vase">>),
            ensure(yonder_player:item_by_id(P,maps:get(id,Attached))=:=none,<<"Item identity conflict">>),Attached;
        _->fail(<<"That vase action is unavailable">>)
    end,
    {Old,Root,Slot,Vase,Flowers}.

resolve(W,P,{item,Id},Now)->
    Old=maps:get(Id,maps:get(items,W,#{}),none),ensure(is_map(Old),<<"That vase is no longer there">>),
    access(W,P,Old,Now),Vase=settled(Old,Now,yonder_decay:claims(Old)),
    check_vase(Vase),{Old,Vase,none,Vase};
resolve(W,P,{surface_item,Parent,Slot,Expected}=T,Now)->
    ensure(yonder_surface:can_examine(W,P,T),<<"That surface vase changed or is out of reach">>),
    Old=maps:get(Parent,maps:get(items,W)),access(W,P,Old,Now),Root=settled(Old,Now,yonder_decay:claims(Old)),
    Vase=maps:get(Slot,maps:get(surface_items,Root,#{}),none),
    ensure(is_map(Vase) andalso maps:get(id,Vase,none)=:=Expected,<<"That surface vase has changed">>),
    check_vase(Vase),ensure(yonder_lock:source_allowed(W,P,Vase),<<"You need a matching key">>),
    ensure(maps:get(ship_id,Vase,0)=:=0,<<"Take the vase from the deck first">>),
    ensure(not yonder_trap:armed(yonder_trap:storage(Vase),Now),<<"Open the container first">>),
    {Old,Root,Slot,Vase};
resolve(_,_,_,_)->fail(<<"Choose a placed ceramic vase">>).
access(W,P,I,Now)->
    ensure(maps:get(ship_id,I,0)=:=0,<<"Take the vase from the deck first">>),
    ensure(yonder_context:item_in_reach(W,P,I),<<"Move closer on the same floor">>),
    ensure(yonder_lock:source_allowed(W,P,I),<<"You need a matching key">>),
    ensure(not yonder_trap:armed(yonder_trap:storage(I),Now),<<"Open the container first">>).
check_vase(I)->ensure(maps:get(type,I,none)=:=ceramic_vase andalso yonder_item:contents(I)=:=[],
    <<"Choose a ceramic vase">>).
settled(I,Now,Claims)->case yonder_item:advance(I,Now,Claims) of
    {ok,N}->ensure(maps:get(type,N)=:=maps:get(type,I),<<"The item has decayed">>),N;
    _->fail(<<"The item has decayed">>) end.
bouquet(#{type:=bouquet}=I)->yonder_item:damage(I)<100 andalso yonder_lock:children(I)=:=[];
bouquet(_)->false.

change(W,P,A,{Old,Root,Slot,Vase,Flowers},Now)->
    {After,Changed,Text}=case A of
        1949->{ok,_,N}=yonder_player:take_id(P,maps:get(id,Flowers)),
            {N,Vase#{vase_flowers=>yonder_item:strip_world(Flowers)},<<"You place the bouquet in the vase.">>};
        1950->{yonder_player:add_item(P,yonder_item:strip_world(Flowers)),maps:remove(vase_flowers,Vase),
            <<"You remove the flowers from the vase.">>}
    end,
    Next=case Slot of none->Changed;_->Root#{surface_items=>(maps:get(surface_items,Root))#{Slot=>Changed}} end,
    Id=maps:get(id,Old),Expected=maps:get(Id,maps:get(stored_items,W,#{}),Old),
    %% Recovered flowers belong to the player; only natural releases spill.
    Spilled=[maps:merge(yonder_item:strip_world(C),maps:with([tile_x,tile_y,ox,oy,mine_cell,floor_z],Old))
        ||C<-yonder_lock:released(Old,Next,Now,yonder_decay:claims(Old)),
          yonder_player:item_by_id(After,maps:get(id,C))=:=none],
    (yonder_economy:plan(P,After,[{inventory,After},{log,Text}]))#{expansion=>true,now=>Now,text=>Text,
        expected_ground=>[{Id,Expected}],read_ground=>[{Id,Expected}],
        ground=>[{put,Next}]++[{put,C}||C<-Spilled],events=>[{spawn,Next}]++[{spawn,C}||C<-Spilled]}.

%% This is the only composite prop admitted onto furniture. It has no nested
%% storage or other fittings, and its two meshes fit the vase's existing area.
displayable(#{type:=ceramic_vase,vase_flowers:=Flowers}=I)->
    bouquet(Flowers) andalso yonder_item:contents(I)=:=[] andalso yonder_lock:attachments(I)=:=[Flowers];
displayable(_)->false.
render(I,_Now)->
    Base={ceramic_vase,0.0,0.0,0.0,1.0,1.0,1.0,0.0,1.0,1.0,1.0},
    case maps:get(vase_flowers,I,none) of
        #{type:=bouquet}=Flowers->case bouquet(Flowers) of
            true->{R,G,B}=maps:get(colour,maps:get(floral,Flowers,#{}),{1.0,1.0,1.0}),
                [Base,{bouquet,0.0,0.60,0.0,0.90,0.90,0.90,0.0,R,G,B}];
            false->[Base] end;
        _->[Base]
    end.
describe(#{type:=ceramic_vase}=I)->case maps:get(vase_flowers,I,none) of
    #{type:=bouquet}=Flowers->io_lib:format(" Holds ~s, QL ~.1f, damage ~B. Flowers keep their ordinary decay.",
        [yonder_item:display_name(Flowers),float(maps:get(quality,Flowers)),yonder_item:damage(Flowers)]);
    _->" An empty vase. Activate a bouquet to place it inside." end;
describe(_)->[].
ensure(true,_)->ok;ensure(false,E)->fail(E).
fail(E)->throw({expansion,E}).

-module(yonder_cart).
-export([id/1,can_pull/1,can_store/2,load/1,describe/1,pose/3,plan/3,follow/3,sim/3,normalize/1,speed/1]).

%% A dragging relation points at a world item. The cart and its cargo always
%% keep their ground identity; movement never transfers them into inventory.
id(P)->maps:get(cart_id,P,0).
can_pull(P)->case id(P) of 0->ok;_->{error,<<"Stop dragging your current cart first">>} end.
normalize(P)->case maps:get(leaving,P,false) orelse maps:get(pending_death,P,false) of
    true->P#{cart_id=>0};false->P end.
speed(P)->case id(P) of 0->1.0;_->0.9 end.
can_store(C,I)->
    not yonder_item:is_container(I) andalso not lists:member(maps:get(type,I),[water,ink]) andalso
    cargo(C)+yonder_item:weight(I)=<250.000001.
cargo(C)->lists:sum([yonder_item:weight(I)||I<-yonder_item:contents(C)]).
load(P)->lists:sum([yonder_item:weight(I)||I<-maps:get(inventory,P,[])]).
describe(#{type:=handcart}=C)->io_lib:format(
    " Cargo: ~.1f / 250.0 kg (60 stacks). Dry goods only. Pull cart to drag it behind you at 90% movement speed. Right-click the cart and Stop dragging to let go.",[float(cargo(C))]);
describe(_)->[].

plan(W,P,#{type:=handcart,id:=Id}=I)->try
    Owner=maps:get(entity_id,P,maps:get(id,P)),Now=erlang:system_time(millisecond),
    {After,Next,Text}=case id(P)=:=Id andalso maps:get(cart_puller,I,0)=:=Owner of
        true->{P#{cart_id=>0},release(follow(W,P,I)),<<"You stop dragging the handcart.">>};
        false->
            case can_pull(P) of ok->ok;{error,E}->fail(E) end,
            ensure(maps:get(cart_puller,I,0)=:=0,<<"Someone is already dragging this cart">>),
            ensure(yonder_context:item_in_reach(W,P,I),<<"Too far away">>),
            ensure(yonder_lock:allowed(P,I),<<"You need a matching key">>),
            {P#{cart_id=>Id},follow(W,P,(maps:remove(pile_key,I))#{cart_puller=>Owner,cart_seen_at=>Now}),
                <<"You take the handles of the handcart. Right-click it and Stop dragging to let go.">>}
    end,
    B=yonder_economy:plan(P,After,[{log,Text}]),
    {ok,B#{cart_action=>true,expansion=>true,expected_ground=>[{Id,I}],ground=>[{put,Next}],events=>[{spawn,Next}]}}
catch throw:{cart,E0}->{error,E0} end.

%% Centre is 1.7 m behind the puller. Terrain and obstacles never constrain the
%% player beyond their ordinary locomotion rules while a cart is attached.
pose(X,Y,Yaw)->{X-math:sin(Yaw)*0.425,Y-math:cos(Yaw)*0.425}.
follow(W,P,I)->
    {X0,Y0}=pose(maps:get(x,P),maps:get(y,P),maps:get(yaw,P,0.0)),
    {X,Y}=yonder_map:clamp_pos(X0,Y0,maps:get(width,W),maps:get(height,W)),
    yonder_mining:locate(I#{tile_x=>floor(X),tile_y=>floor(Y),ox=>X-floor(X),oy=>Y-floor(Y),
        yaw=>maps:get(yaw,P,0.0)-math:pi()},P).
release(I)->maps:without([cart_puller,cart_seen_at],I).
sim(W,I,Now)->
    Owner=maps:get(cart_puller,I,0),
    P=case Owner of 0->none;_->try yonder_router:public(Owner) catch error:badarg->none end end,
    Next=case P of
        #{owner:=Pid} when Pid=/=self()->I;
        #{cart_id:=Id} when Id=:=map_get(id,I)->
            case maps:get(leaving,P,false) orelse maps:get(pending_death,P,false) of
                true->release(I);
                false->N=follow(W,P,I),
                    case maps:without([cart_seen_at],N)=:=maps:without([cart_seen_at],I) andalso Now-maps:get(cart_seen_at,I,0)<2000 of
                        true->I;false->N#{cart_seen_at=>Now} end end;
        none->case Owner>0 andalso Now-maps:get(cart_seen_at,I,0)>=10000 of true->release(I);false->I end;
        _->release(I)
    end,
    case Next=:=I of true->none;false->{I,Next} end.
ensure(true,_)->ok;ensure(false,E)->fail(E).
fail(E)->throw({cart,E}).

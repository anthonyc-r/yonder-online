-module(yonder_water).
-export([capacity/1,volume/1,can_fill/1,fill/3,consume/4,can_store/2,describe/1,
         selection/1,selected/2,activate/3,source/3,update_source/5,drain/3]).

selection(P)->case maps:get(selected_water,P,none) of
 none->case yonder_player:selected_item(P) of {ok,I}->maps:get(id,I);_->none end;
 Water->{water,Water}
end.
source(W,P,Cid)->
 case source_unchecked(W,P,Cid) of
  {ok,{ship,Ship},C}=Found->case yonder_lock:allowed(P,Ship) andalso yonder_lock:allowed(P,C) of true->Found;false->none end;
  {ok,_,C}=Found->case yonder_lock:source_allowed(W,P,C) of true->Found;false->none end;
  none->none end.
source_unchecked(W,P,Cid)->
 case yonder_player:item_by_id(P,Cid) of
  {ok,C}->{ok,carried,C};
  none->case maps:find(Cid,maps:get(items,W,#{})) of
   {ok,C}->case yonder_context:item_in_reach(W,P,C) of true->{ok,ground,C};false->none end;
   error->case yonder_vessel_cargo:find(W,Cid) of
    {ok,{Ship,C}}->case yonder_vessel_actions:in_reach(P,Ship) of true->{ok,{ship,Ship},C};false->none end;
    none->none
   end
  end
 end.
selected(W,P)->case maps:get(selected_water,P,none) of
 {Cid,Id}->case source(W,P,Cid) of
  {ok,Where,C}->case yonder_item:content_by_id(C,Id) of
   {ok,#{type:=water}=Water}->{ok,Where,C,Water};_->none
  end;
  none->none
 end;
 _->none
end.
activate(W,P,Id)->
 Cid=maps:get(open_container,P,none),
 case selected(W,P#{selected_water=>{Cid,Id}}) of
  {ok,_,_,Water}->case yonder_item:settle(Water,erlang:system_time(millisecond)) of
   {ok,#{type:=water}}->Next=case maps:get(selected_water,P,none) of {Cid,Id}->none;_->{Cid,Id} end,
    {ok,P#{selected=>none,selected_water=>Next}};
   _->{error,<<"That water has decayed">>}
  end;
  none->{error,<<"Choose water in a reachable open container">>}
 end.

update_source(W,B,Where,Old,New)->
 P=maps:get(player,B),Cid=maps:get(id,Old),
 P0=case maps:get(selected_water,P,none) of
  {Cid,Id}->case yonder_item:content_by_id(New,Id) of none->P#{selected_water=>none};_->P end;
  _->P
 end,
 case Where of
  carried->{ok,P1}=yonder_player:replace_id(P0,Cid,New),
   B#{player=>P1,events=>maps:get(events,B)++[{container,Cid,New}]};
  ground->B#{player=>P0,expected_ground=>[{Cid,Old}|maps:get(expected_ground,B)],
   ground=>[{put,New}|maps:get(ground,B)],events=>maps:get(events,B)++[{spawn,New},{container,Cid,New}]};
  {ship,Ship}->Updated=yonder_vessel_cargo:refresh(Ship#{contents=>[case maps:get(id,H)=:=Cid of true->New;false->H end||H<-yonder_item:contents(Ship)]}),
   ShipPlan=yonder_vessel_cargo:plan(W,P,P0,Ship,Updated),
   B#{player=>P0,vessel_action=>true,expected_ground=>maps:get(expected_ground,B)++maps:get(expected_ground,ShipPlan),
      ground=>maps:get(ground,B)++maps:get(ground,ShipPlan),events=>maps:get(events,B)++maps:get(events,ShipPlan)}
 end.

drain(W,P,{contained,Id})->
 Cid=maps:get(open_container,P,none),
 case source(W,P,Cid) of
  {ok,Where,C}->case yonder_item:content_by_id(C,Id) of
   {ok,#{type:=water}}->{ok,_,Next}=yonder_item:take_content(C,Id),
    drained(update_source(W,(yonder_economy:plan(P,P,[]))#{expansion=>true},Where,C,Next));
   _->{error,<<"Only water can be drained">>}
  end;
  none->{error,<<"Choose a reachable container">>}
 end;
drain(_,P,{inv,Id})->case yonder_player:item_by_id(P,Id) of
 {ok,#{type:=water}}->{ok,_,Next}=yonder_player:take_id(P,Id),drained(yonder_economy:plan(P,Next,[]));
 _->{error,<<"Only water can be drained">>}
end.
drained(B)->P=maps:get(player,B),{ok,B#{messages=>[{inventory,P},{log,<<"The water drains into the ground.">>}]}}.

%% Litres of water have the same mass in kilograms for inventory purposes.
capacity(#{type:=T})->capacity(T);
capacity(watering_can)->1.0;
capacity(barrel)->100.0;
capacity(fountain_pen)->0.002;
capacity(ink_bottle)->0.1;
capacity(_)->0.0.

volume(I)->lists:sum([yonder_item:weight(W)||#{type:=water}=W<-yonder_item:contents(I)])+legacy_volume(I).
legacy_volume(#{type:=watering_can,water_uses:=Uses})->max(0,min(10,Uses))*0.1;
legacy_volume(_)->0.0.
only_water(I)->maps:get(ink_ul,I,0)=:=0 andalso lists:all(fun(W)->maps:get(type,W)=:=water end,yonder_item:contents(I)).
can_fill(I)->capacity(I)>0 andalso only_water(I) andalso volume(I)+0.000001<capacity(I).

fill(I,Alloc,Now)->
 case can_fill(I) of
  false->{error,<<"Use a water container with room for more water">>};
  true->
   Existing=yonder_item:contents(I),
   Water=case Existing of
    [W|_]->W#{weight=>capacity(I),damage=>0,last_decay_ms=>Now};
    []->new_water(capacity(I),Alloc,Now)
   end,
   {ok,(maps:remove(water_uses,I))#{contents=>[Water]}}
 end.

consume(I,Litres,Alloc,Now)->
 case volume(I)+0.000001>=Litres of
  false->{error,yonder_craft:material_error(water,Litres,volume(I))};
  true->
   %% Old cans retain their remaining water when first used after the upgrade.
   Legacy=legacy_volume(I),
   Contents=yonder_item:contents(I)++case Legacy>0 of true->[new_water(Legacy,Alloc,Now)];false->[] end,
   {Next,_}=lists:mapfoldl(fun(W,Need)->
    case maps:get(type,W)=:=water andalso Need>0 of
     true->Take=min(Need,yonder_item:weight(W)),
      {W#{weight=>round((yonder_item:weight(W)-Take)*1000000)/1000000},max(0.0,Need-Take)};
     false->{W,Need}
    end
   end,Litres,Contents),
   {ok,(maps:remove(water_uses,I))#{contents=>[W||W<-Next,maps:get(weight,W)>0]}}
 end.

new_water(Litres,Alloc,Now)->(yonder_item:new(Alloc(),water,100.0,Litres))#{last_decay_ms=>Now}.

can_store(Container,Item)->
 case {capacity(Container),maps:get(type,Item),maps:get(type,Container)} of
  {_,ink,_}->false; %% Ink is poured, never inserted as a solid item.
  {Cap,water,_} when Cap=<0->false;
  {Cap,_,_} when Cap=<0->true;
  {Cap,water,_}->only_water(Container) andalso volume(Container)+yonder_item:weight(Item)=<Cap+0.000001;
  {_,_,watering_can}->false;
  {_,_,fountain_pen}->false;
  {_,_,ink_bottle}->false;
  {_,_,_}->volume(Container)=<0 andalso maps:get(ink_ul,Container,0)=:=0
 end.

describe(I)->case yonder_fluids:capacity(I) of
 0->[];
 Cap->Name=case yonder_fluids:type(I) of ink->"Ink";water->"Water";_->"Fluid" end,
  io_lib:format(" ~s: ~.3f / ~.3f mL.",[Name,yonder_fluids:volume(I)/1000,Cap/1000])
end.

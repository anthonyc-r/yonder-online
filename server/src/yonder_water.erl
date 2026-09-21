-module(yonder_water).
-export([capacity/1,volume/1,can_fill/1,fill/3,consume/4,can_store/2,describe/1]).

%% Litres of water have the same mass in kilograms for inventory purposes.
capacity(#{type:=T})->capacity(T);
capacity(watering_can)->1.0;
capacity(barrel)->100.0;
capacity(_)->0.0.

volume(I)->lists:sum([yonder_item:weight(W)||#{type:=water}=W<-yonder_item:contents(I)])+legacy_volume(I).
legacy_volume(#{type:=watering_can,water_uses:=Uses})->max(0,min(10,Uses))*0.1;
legacy_volume(_)->0.0.
only_water(I)->lists:all(fun(W)->maps:get(type,W)=:=water end,yonder_item:contents(I)).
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
  false->{error,<<"Fill the watering can with water first">>};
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
  {Cap,_,_} when Cap=<0->true;
  {Cap,water,_}->only_water(Container) andalso volume(Container)+yonder_item:weight(Item)=<Cap+0.000001;
  {_,_,watering_can}->false;
  {_,_,_}->volume(Container)=<0
 end.

describe(I)->case capacity(I) of
 Cap when Cap=<0->[];
 Cap->io_lib:format(" Water: ~.1f / ~.1f L.",[volume(I),Cap])
end.

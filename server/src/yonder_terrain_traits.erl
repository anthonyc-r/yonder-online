-module(yonder_terrain_traits).
-export([movement/2,names/0,id/1,from_id/1,wildlife/1]).

%% Wire IDs 0--5 are permanent; appended materials share these traits with
%% client prediction. No ecology advancement or storage is allowed here.
names()->{grass,dirt,sand,peat,rock,clay,forest_floor,reed_beds,wildflower_meadow,
    heather_moor,gravel,mudflat,limestone_outcrop,slate_outcrop,salt_crust,
    spring_ground,scree,fertile_silt,mossy_ground,tundra,desert,rainforest}.
id(grass)->0;
id(dirt)->1;
id(sand)->2;
id(peat)->3;
id(rock)->4;
id(clay)->5;
id(forest_floor)->6;
id(reed_beds)->7;
id(wildflower_meadow)->8;
id(heather_moor)->9;
id(gravel)->10;
id(mudflat)->11;
id(limestone_outcrop)->12;
id(slate_outcrop)->13;
id(salt_crust)->14;
id(spring_ground)->15;
id(scree)->16;
id(fertile_silt)->17;
id(mossy_ground)->18;
id(tundra)->19;id(desert)->20;id(rainforest)->21.
from_id(Id) when is_integer(Id),Id>=0,Id<22->element(Id+1,names()).
%% Dry, reasonably level natural cover can support wildlife. Bare scree,
%% exposed stone and salt pans remain unsuitable for replenishment.
wildlife(Material)->lists:member(Material,[grass,dirt,peat,forest_floor,reed_beds,
    wildflower_meadow,heather_moor,spring_ground,fertile_silt,mossy_ground,tundra,desert,rainforest]).
movement(Surface,_) when Surface band 128=/=0,Surface band 31=:=1;Surface band 128=/=0,Surface band 31=:=4->1.0;
movement(Surface,_) when Surface band 128=/=0->
    case (Surface bsr 5) band 3 of 0->1.1;1->1.05;_->1.0 end;
movement(Surface,Grade)->
    case Surface band 31 of
        11->0.65;
        7 when Surface bsr 5>=2->0.85;
        16 when Grade>0->0.75;
        _->1.0
    end.

-module(yonder_table_crafts).
-export([types/0,food/1,storage_capacity/1,water_capacity/1,can_store/2,
         repair_spec/1,describe/1]).

types()->[wooden_spoon,reed_table_basket,clay_salt_cellar,ceramic_mug,
    folded_napkin,berry_bread,mushroom_bread,metal_tankard].

%% Per catalogue portion, bounded by the exact ready-to-eat ingredients.
%% Preparation carries ordinary age and quality through preserve_freshness.
food(berry_bread)->#{hunger_reduction=>41.0,hydration=>6.0,nutrition=>10.0};
food(mushroom_bread)->#{hunger_reduction=>40.0,hydration=>4.0,nutrition=>11.25};
food(_)->none.

storage_capacity(reed_table_basket)->3.0;
storage_capacity(clay_salt_cellar)->0.5;
storage_capacity(_)->0.0.
water_capacity(ceramic_mug)->0.35;
water_capacity(metal_tankard)->0.5;
water_capacity(_)->0.0.

can_store(#{type:=T}=Container,I)->
    Kind=maps:get(type,I),
    Allowed=case T of
        reed_table_basket->prepared_food(Kind);
        clay_salt_cellar->Kind=:=salt;
        _->false end,
    Allowed andalso not yonder_item:is_container(I) andalso
        lists:sum([yonder_item:weight(C)||C<-yonder_item:contents(Container)])+
        yonder_item:weight(I)=<storage_capacity(T)+0.000001.
prepared_food(T)->lists:member(T,[bread,cooked_meat,stew,cooked_fish,
    cooked_mushroom,cooked_shellfish,berry_nut_ration,date_nut_ration,
    mushroom_salad,vegetable_salad,herbed_fish,travel_ration,berry_bread,mushroom_bread]).

repair_spec(wooden_spoon)->{[crude_knife,crafting_knife],carpentry};
repair_spec(reed_table_basket)->{[crude_knife,crafting_knife],weaving};
repair_spec(folded_napkin)->{[sewing_needle],clothmaking};
repair_spec(metal_tankard)->{[metal_hammer],blacksmithing};
repair_spec(_)->none.

describe(#{type:=T}=I)->case storage_capacity(T) of
    Cap when Cap>0->Used=lists:sum([yonder_item:weight(C)||C<-yonder_item:contents(I)]),
        Kind=case T of reed_table_basket->"Prepared food only.";clay_salt_cellar->"Salt only." end,
        io_lib:format(" Storage: ~.2f / ~.2f kg. ~s Open it on furniture to store or take individual items.",
            [float(Used),Cap,Kind]);
    _->case food(T) of none->[];_->" Prepared food; ordinary freshness still applies." end end;
describe(_)->[].

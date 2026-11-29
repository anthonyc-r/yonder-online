-module(yonder_hearths).
-export([types/0,storage_capacity/1,water_capacity/1,can_store/2,
         light/1,fuel_capacity/1,crafted/2,repair_spec/1,describe/1]).

types()->[rushlight,clay_lamp,seed_pouch,reed_creel,wooden_plate,heather_bundle,
    tackle_box,terracotta_planter,pottery_amphora,metal_lantern,stone_hearth,
    embroidered_cushion,framed_tapestry,carved_game_board,clay_relief,stone_owl,carved_die].

storage_capacity(seed_pouch)->2.0;
storage_capacity(reed_creel)->20.0;
storage_capacity(tackle_box)->5.0;
storage_capacity(_)->0.0.
water_capacity(pottery_amphora)->25.0;
water_capacity(_)->0.0.
can_store(#{type:=T}=Container,I)->
    Kind=maps:get(type,I),
    Allowed=case T of
        seed_pouch->lists:member(Kind,[wheat_seed,barley_seed,flax_seed,hemp_seed,
            carrot_seed,onion_seed,potato_seed,flower_seed,garden_seed]);
        reed_creel->yonder_fishing:raw(Kind) orelse Kind=:=cooked_fish;
        tackle_box->lists:member(Kind,[metal_hook,worms,dough,raw_meat]);
        _->false end,
    Allowed andalso not yonder_item:is_container(I) andalso
        lists:sum([yonder_item:weight(C)||C<-yonder_item:contents(Container)])+
        yonder_item:weight(I)=<storage_capacity(T)+0.000001.

%% Wax fuel uses the established candle rate: .1 kg burns for one hour.
%% Only successful recipes initialize it; absent fuel never grants a free refill.
light(T)->lists:member(T,[rushlight,clay_lamp,metal_lantern]).
fuel_capacity(rushlight)->1440000;
fuel_capacity(clay_lamp)->3600000;
fuel_capacity(metal_lantern)->3600000;
fuel_capacity(_)->0.
crafted(#{type:=T}=I,Now)->case light(T) of
    true->I#{fuel_ms=>fuel_capacity(T),lit=>false,temperature=>20.0,heat_tick=>Now};
    false->I end.

repair_spec(T) when T=:=seed_pouch;T=:=reed_creel->{[crude_knife,crafting_knife],weaving};
repair_spec(T) when T=:=wooden_plate;T=:=carved_game_board;T=:=carved_die->
    {[crude_knife,crafting_knife],carpentry};
repair_spec(tackle_box)->{[mallet,metal_hammer],carpentry};
repair_spec(T) when T=:=embroidered_cushion;T=:=framed_tapestry->{[sewing_needle],clothmaking};
repair_spec(T) when T=:=stone_hearth;T=:=clay_relief;T=:=stone_owl->{[metal_chisel],masonry};
repair_spec(metal_lantern)->{[metal_hammer],blacksmithing};
repair_spec(_)->none.

describe(#{type:=T}=I)->case storage_capacity(T) of
    Cap when Cap>0->Used=lists:sum([yonder_item:weight(C)||C<-yonder_item:contents(I)]),
        Kind=case T of seed_pouch->"Seeds only.";reed_creel->"Raw or cooked fish only.";
            tackle_box->"Hooks and bait only. Take bait out before fishing." end,
        io_lib:format(" Storage: ~.1f / ~.1f kg. ~s",[float(Used),Cap,Kind]);
    _->case T of
        rushlight->" Refill with wax. Provides light.";
        clay_lamp->" Refill with wax. Provides light.";
        metal_lantern->" Refill with wax. Provides light.";
        carved_die->yonder_dice:describe(I);
        carved_game_board->" A decorative game board with carved pieces.";
        _->[] end end;
describe(_)->[].

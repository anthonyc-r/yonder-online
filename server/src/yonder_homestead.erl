-module(yonder_homestead).
-export([types/0,storage_capacity/1,water_capacity/1,can_store/2,describe/1]).

%% Static furnishings use ordinary inventory, placement and lazy decay. No jobs.
types()->[sleeping_mat,foraging_tray,hide_bedroll,wooden_bowl,wooden_cup,
    camp_rack,woven_screen,trail_marker,storage_crate,grain_sack,clay_jar,
    clay_pitcher,serving_tray,trestle_table,woven_rug,log_rack,town_bench,
    carved_chest,ceramic_vase,stone_basin,stone_plinth,carved_waypost,
    market_canopy,guild_standard].

storage_capacity(foraging_tray)->8.0;
storage_capacity(storage_crate)->80.0;
storage_capacity(grain_sack)->30.0;
storage_capacity(log_rack)->160.0;
storage_capacity(carved_chest)->120.0;
storage_capacity(_)->0.0.

water_capacity(wooden_bowl)->0.75;
water_capacity(wooden_cup)->0.25;
water_capacity(clay_jar)->8.0;
water_capacity(clay_pitcher)->2.0;
water_capacity(stone_basin)->20.0;
water_capacity(_)->0.0.

can_store(#{type:=T}=Container,Item)->
    Kind=maps:get(type,Item),
    Allowed=case T of
        grain_sack->lists:member(Kind,[wheat,barley,wheat_seed,barley_seed,
            flax_seed,hemp_seed,carrot_seed,onion_seed,potato_seed,flower_seed,garden_seed]);
        log_rack->lists:member(Kind,[log,stick,plank]);
        _->not lists:member(Kind,[water,ink])
    end,
    Allowed andalso not yonder_item:is_container(Item) andalso
        lists:sum([yonder_item:weight(I)||I<-yonder_item:contents(Container)])+
        yonder_item:weight(Item)=<storage_capacity(T)+0.000001.

describe(#{type:=T}=I)->
    case storage_capacity(T) of
        Empty when Empty=<0->[];
        Cap->Contents=lists:sum([yonder_item:weight(C)||C<-yonder_item:contents(I)]),
            Kind=case T of grain_sack->" Grain and seeds only.";log_rack->" Logs, sticks and planks only.";_->" Dry items only." end,
            io_lib:format(" Storage: ~.1f / ~.1f kg.~s",[float(Contents),Cap,Kind])
    end;
describe(_)->[].
